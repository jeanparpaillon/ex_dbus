defmodule DBus.RemoteSignalsTest do
  use DBus.BusCase

  import ExUnit.CaptureLog

  alias DBus.Connection
  alias DBus.Interfaces
  alias DBus.Message
  alias DBus.RemoteObject
  alias DBus.Server

  require Message

  @timeout 5_000
  @path "/org/example/exdbus/Radio"
  @radio "org.example.exdbus.Radio"
  @bus "org.freedesktop.DBus"
  @bus_path "/org/freedesktop/DBus"

  defmodule Radio.Interface do
    use DBus.Interface, name: "org.example.exdbus.Radio"

    signal "Tuned" do
      arg "station", "s"
      arg "frequency", "u"
    end

    signal "Silent"

    property "Volume", "u", :readwrite
    property "Station", "s", :readwrite, emits_changed: :invalidates
    property "Uptime", "u", :read, emits_changed: false
    property "Presets", "a{sv}", :read
  end

  # On the same object.
  defmodule Clock.Interface do
    use DBus.Interface, name: "org.example.exdbus.Clock"
    property "Volume", "u", :read
  end

  # What a client may believe of the same interface.
  defmodule Radio.Other do
    use DBus.Interface, name: "org.example.exdbus.Radio"

    signal "Tuned" do
      arg "station", "s"
    end

    signal "Silent"

    property "Volume", "s", :readwrite
    property "Uptime", "u", :read
  end

  defmodule Radio do
    use DBus.Server, interfaces: [Radio.Interface, Clock.Interface]

    @impl true
    def init(_args), do: {:ok, 5}

    @impl true
    def handle_method(_member, _args, _call, state), do: {:reply, [], state}

    @impl true
    def handle_get("Volume", _call, volume), do: {:reply, volume, volume}
    def handle_get(_name, _call, _volume), do: raise("not asked for")

    # The volume has a limit.
    @impl true
    def handle_set("Volume", volume, _call, _volume), do: {:ok, min(volume, 11)}
    def handle_set(_name, _value, _call, volume), do: {:ok, volume}

    @impl true
    def handle_info({:changed, interface, values}, state) do
      :ok = Server.properties_changed(interface, values)
      {:noreply, state}
    end

    def handle_info({:emit, name, args}, state) do
      :ok = Server.emit(Radio.Interface, name, args)
      {:noreply, state}
    end
  end

  # Subscribes when it starts, and passes what it receives to the test.
  defmodule Listener do
    use GenServer

    def start_link({object, signal, test}),
      do: GenServer.start_link(__MODULE__, {object, signal, test})

    @impl true
    def init({object, signal, test}) do
      {:ok, ref} = RemoteObject.subscribe(object, Radio.Interface, signal)
      send(test, {:listens, self(), ref})
      {:ok, test}
    end

    @impl true
    def handle_info({:DOWN, _ref, :process, _pid, _reason}, test), do: {:stop, :normal, test}

    def handle_info(message, test) do
      send(test, {self(), message})
      {:noreply, test}
    end
  end

  # The service is on a connection of its own. `client` is a third program.
  setup do
    address = System.fetch_env!("DBUS_SESSION_BUS_ADDRESS")
    start_supervised!(Supervisor.child_spec({DBus, [address]}, id: :service_bus))
    name = "org.example.exdbus.p#{System.pid()}.Radio"
    {:ok, :primary_owner} = DBus.Bus.request_name(DBus.get_proxy(address), name)

    radio =
      start_supervised!(%{
        id: :radio,
        start: {Server, :start_link, [Radio, nil, [conn: DBus.get_conn(address), path: @path]]}
      })

    {:ok,
     name: name, service: address, radio: radio, object: RemoteObject.new(:session, name, @path)}
  end

  describe "subscribe/3" do
    test "gives the signals of the service, with their arguments", context do
      {:ok, ref} = RemoteObject.subscribe(context.object, Radio.Interface, "Tuned")
      {:ok, silent} = RemoteObject.subscribe(context.object, Radio.Interface, "Silent")
      assert is_reference(ref)

      emit(context, "Tuned", ["é", 98])
      emit(context, "Silent", [])
      emit(context, "Tuned", ["b", 99])

      assert next() == {:dbus_signal, ref, "Tuned", ["é", 98]}
      assert next() == {:dbus_signal, silent, "Silent", []}
      assert next() == {:dbus_signal, ref, "Tuned", ["b", 99]}
    end

    test "works with the unique name of the service, with no rule for its owner", context do
      unique = DBus.Bus.unique_name(DBus.get_proxy(context.service))
      object = %{context.object | destination: unique}
      {:ok, ref} = RemoteObject.subscribe(object, Radio.Interface, "Silent")

      emit(context, "Silent", [])
      assert next() == {:dbus_signal, ref, "Silent", []}
      assert rule?(rule(unique, "Silent"))
      refute rule?(owner_rule(unique))
    end

    test "works for a service of the same connection, given by its pid" do
      conn = DBus.get_conn(:session)
      {:ok, server} = Server.start_link(Radio, nil, conn: conn, path: @path)
      object = RemoteObject.new(conn, own_name(), @path)
      {:ok, ref} = RemoteObject.subscribe(object, Radio.Interface, "Silent")

      send(server, {:emit, "Silent", []})
      assert next() == {:dbus_signal, ref, "Silent", []}
    end

    test "gives the signals of the bus, whose name has no owner", context do
      bus = RemoteObject.bus(:session)
      {:ok, ref} = RemoteObject.subscribe(bus, Interfaces.Bus, "NameOwnerChanged")
      {:ok, :released} = DBus.Bus.release_name(DBus.get_proxy(context.service), context.name)

      unique = DBus.Bus.unique_name(DBus.get_proxy(context.service))
      assert next() == {:dbus_signal, ref, "NameOwnerChanged", [context.name, unique, ""]}
    end

    test "gives two processes their own signals only", context do
      tuned = start_listener(context.object, "Tuned", :tuned)
      silent = start_listener(context.object, "Silent", :silent)

      emit(context, "Silent", [])
      emit(context, "Tuned", ["a", 1])

      # What each of them receives first is what it asked for.
      assert next_of(tuned) == {"Tuned", ["a", 1]}
      assert next_of(silent) == {"Silent", []}

      emit(context, "Tuned", ["b", 2])
      emit(context, "Silent", [])
      assert next_of(tuned) == {"Tuned", ["b", 2]}
      assert next_of(silent) == {"Silent", []}
    end

    test "gives one signal to all that ask for it, also once one of them has left", context do
      first = start_listener(context.object, "Tuned", :first)
      second = start_listener(context.object, "Tuned", :second)

      emit(context, "Tuned", ["a", 1])
      assert next_of(first) == {"Tuned", ["a", 1]}
      assert next_of(second) == {"Tuned", ["a", 1]}

      stop_supervised!(:first)
      emit(context, "Tuned", ["b", 2])
      assert next_of(second) == {"Tuned", ["b", 2]}
      assert rule?(rule(context.name, "Tuned"))

      stop_supervised!(:second)
      await_signals_process()
      refute rule?(rule(context.name, "Tuned"))
      refute rule?(owner_rule(context.name))
    end

    test "gives a process two messages for two subscriptions", context do
      {:ok, one} = RemoteObject.subscribe(context.object, Radio.Interface, "Silent")
      {:ok, two} = RemoteObject.subscribe(context.object, Radio.Interface, "Silent")

      emit(context, "Silent", [])
      assert {:dbus_signal, first, "Silent", []} = next()
      assert {:dbus_signal, second, "Silent", []} = next()
      assert Enum.sort([first, second]) == Enum.sort([one, two])
    end

    test "leaves out what another program sends in the place of the service",
         %{client: client} = context do
      {:ok, ref} = RemoteObject.subscribe(context.object, Radio.Interface, "Tuned")
      # A rule of the application lets the broadcast in.
      :ok = DBus.Bus.add_match(DBus.get_proxy(:session), type: :signal, interface: @radio)
      me = DBus.Bus.unique_name(DBus.get_proxy(:session))
      forger = DBus.Bus.unique_name(client.bus)

      forge(client, @path, @radio, "Tuned", "su", ["broadcast", 1])
      forge(client, @path, @radio, "Tuned", "su", ["alone", 1], destination: me)

      # It would make the forger the owner.
      forge(client, @bus_path, @bus, "NameOwnerChanged", "sss", [context.name, "", forger],
        destination: me
      )

      forge(client, @path, @radio, "Tuned", "su", ["owner", 1], destination: me)
      settle(client)

      emit(context, "Tuned", ["real", 2])
      assert next() == {:dbus_signal, ref, "Tuned", ["real", 2]}
    end

    test "leaves out the signals of another path, interface or name", context do
      {:ok, ref} = RemoteObject.subscribe(context.object, Radio.Interface, "Tuned")
      # A rule of the application lets them in.
      :ok = DBus.Bus.add_match(DBus.get_proxy(:session), type: :signal, sender: context.name)
      service = %{conn: DBus.get_conn(context.service)}

      forge(service, @path <> "/Other", @radio, "Tuned", "su", ["path", 1])
      forge(service, @path, @radio <> "2", "Tuned", "su", ["interface", 1])
      forge(service, @path, @radio, "Tuned2", "su", ["name", 1])
      forge(service, @path, @radio, "Tuned", "su", ["right", 1])

      assert next() == {:dbus_signal, ref, "Tuned", ["right", 1]}
    end

    test "gives a signal that the service sends to this connection alone", context do
      {:ok, ref} = RemoteObject.subscribe(context.object, Radio.Interface, "Tuned")
      emit(context, "Tuned", ["alone", 1], destination: own_name())
      assert next() == {:dbus_signal, ref, "Tuned", ["alone", 1]}
    end

    test "can be done before the service is there, and goes on with the next owner",
         %{client: client, service: service} = context do
      name = context.name <> "2"
      object = %{context.object | destination: name}
      {:ok, ref} = RemoteObject.subscribe(object, Radio.Interface, "Tuned")

      # Nobody has the name. It is sent before the name is asked for, by the same connection.
      forge(%{conn: DBus.get_conn(service)}, @path, @radio, "Tuned", "su", ["nobody", 1],
        destination: own_name()
      )

      {:ok, :primary_owner} = DBus.Bus.request_name(DBus.get_proxy(service), name)
      emit(context, "Tuned", ["first", 1])
      assert next() == {:dbus_signal, ref, "Tuned", ["first", 1]}

      {:ok, :released} = DBus.Bus.release_name(DBus.get_proxy(service), name)
      {:ok, :primary_owner} = DBus.Bus.request_name(client.bus, name)
      emit(context, "Tuned", ["no longer", 1], destination: own_name())
      settle(%{conn: DBus.get_conn(service)})

      forge(client, @path, @radio, "Tuned", "su", ["second", 2])
      assert next() == {:dbus_signal, ref, "Tuned", ["second", 2]}
    end

    test "leaves out a signal of other types than the contract, with a warning", context do
      {:ok, _other} = RemoteObject.subscribe(context.object, Radio.Other, "Tuned")
      {:ok, silent} = RemoteObject.subscribe(context.object, Radio.Other, "Silent")

      log =
        capture_log(fn ->
          emit(context, "Tuned", ["secret", 1])
          emit(context, "Silent", [])
          assert next() == {:dbus_signal, silent, "Silent", []}
        end)

      assert log =~ ~s(has the types "su", and the contract "s")
      refute log =~ "secret"
    end

    test "closes the file descriptors that come with a signal", context do
      {:ok, ref} = RemoteObject.subscribe(context.object, Radio.Interface, "Silent")
      signal = Message.signal(@path, @radio, "Silent")
      other_end = send_with_socket(%{conn: DBus.get_conn(context.service)}, signal)

      assert next() == {:dbus_signal, ref, "Silent", []}
      assert :socket.recv(other_end, 1, @timeout) == {:error, :closed}
    end

    test "says why there is no subscription, and leaves no rule", context do
      %{object: object, name: name} = context

      assert RemoteObject.subscribe(object, Radio.Interface, "Missing") ==
               {:error, {:unknown_signal, "Missing"}}

      assert RemoteObject.subscribe(%{object | destination: "none"}, Radio.Interface, "Silent") ==
               {:error, {:invalid_destination, "none"}}

      assert {:error, %DBus.Error{name: "org.freedesktop.DBus.Error.MatchRuleInvalid"}} =
               RemoteObject.subscribe(%{object | path: "none"}, Radio.Interface, "Silent")

      assert {:error, {:marshal, _reason}} =
               RemoteObject.subscribe(%{object | path: nil}, Radio.Interface, "Silent")

      refute rule?(owner_rule(name))

      assert RemoteObject.subscribe(
               %{object | bus: context.client.conn},
               Radio.Interface,
               "Silent"
             ) ==
               {:error, :no_supervisor}

      assert RemoteObject.subscribe(%{object | bus: "unix:path=/none"}, Radio.Interface, "Silent") ==
               {:error, {:connection_down, :noproc}}

      assert Process.info(self(), :monitors) == {:monitors, []}

      # It works as before.
      {:ok, ref} = RemoteObject.subscribe(object, Radio.Interface, "Silent")
      emit(context, "Silent", [])
      assert next() == {:dbus_signal, ref, "Silent", []}
    end
  end

  describe "watch/2" do
    test "gives the new values, after a Set and after a change of the application", context do
      {:ok, ref} = RemoteObject.watch(context.object, Radio.Interface)

      # The value is that of the service, and not the one that was set.
      :ok = Radio.Interface.set_volume(context.object, 20)
      assert next() == {:dbus_properties, ref, %{"Volume" => 11}, []}

      presets = %{"a" => 1, "b" => "two"}
      send(context.radio, {:changed, Radio.Interface, %{"Volume" => 3, "Presets" => presets}})
      assert next() == {:dbus_properties, ref, %{"Volume" => 3, "Presets" => presets}, []}
    end

    test "gives the name alone when the service does", context do
      {:ok, ref} = RemoteObject.watch(context.object, Radio.Interface)
      :ok = Radio.Interface.set_station(context.object, "a")
      assert next() == {:dbus_properties, ref, %{}, ["Station"]}
    end

    test "leaves out the other interfaces of the object", context do
      {:ok, radio} = RemoteObject.watch(context.object, Radio.Interface)
      send(context.radio, {:changed, Clock.Interface, %{"Volume" => 1}})
      send(context.radio, {:changed, Radio.Interface, %{"Volume" => 2}})
      assert next() == {:dbus_properties, radio, %{"Volume" => 2}, []}

      # Both rules are there now, and each signal still has one subscriber.
      {:ok, clock} = RemoteObject.watch(context.object, Clock.Interface)
      send(context.radio, {:changed, Clock.Interface, %{"Volume" => 3}})
      send(context.radio, {:changed, Radio.Interface, %{"Volume" => 4}})
      assert next() == {:dbus_properties, clock, %{"Volume" => 3}, []}
      assert next() == {:dbus_properties, radio, %{"Volume" => 4}, []}
    end

    test "checks the properties against the contract", context do
      {:ok, ref} = RemoteObject.watch(context.object, Radio.Other)

      # It has neither of these, and nothing is left to say.
      send(context.radio, {:changed, Radio.Interface, %{"Station" => "a", "Presets" => %{}}})

      # The volume is of another type.
      changed = %{"Volume" => 1, "Presets" => %{}, "Station" => "a"}
      send(context.radio, {:changed, Radio.Interface, changed})
      assert next() == {:dbus_properties, ref, %{}, ["Volume"]}

      assert RemoteObject.get(context.object, Radio.Other, "Volume") ==
               {:error, {:bad_reply, "u"}}
    end

    test "gives a name once, that the service has twice", context do
      {:ok, ref} = RemoteObject.watch(context.object, Radio.Other)
      uptime = Message.dbus_variant(type: :uint32, value: 7)
      args = [@radio, %{"Volume" => 1, "Uptime" => uptime}, ["Volume", "Missing"]]

      %{conn: DBus.get_conn(context.service)}
      |> forge(@path, "org.freedesktop.DBus.Properties", "PropertiesChanged", "sa{sv}as", args)

      assert next() == {:dbus_properties, ref, %{"Uptime" => 7}, ["Volume"]}
    end

    test "goes with a subscription to the signal itself", context do
      {:ok, ref} = RemoteObject.watch(context.object, Radio.Interface)

      {:ok, signal} =
        RemoteObject.subscribe(context.object, Interfaces.Properties, "PropertiesChanged")

      :ok = Radio.Interface.set_volume(context.object, 2)
      messages = Enum.sort_by([next(), next()], &elem(&1, 0))

      assert messages == [
               {:dbus_properties, ref, %{"Volume" => 2}, []},
               {:dbus_signal, signal, "PropertiesChanged", [@radio, %{"Volume" => 2}, []]}
             ]
    end

    test "is ended by unsubscribe/2, with its rule and its messages", context do
      rule =
        "type='signal',sender='#{context.name}',path='#{@path}'," <>
          "interface='org.freedesktop.DBus.Properties',member='PropertiesChanged',arg0='#{@radio}'"

      {:ok, ref} = RemoteObject.watch(context.object, Radio.Interface)
      {:ok, silent} = RemoteObject.subscribe(context.object, Radio.Interface, "Silent")
      assert rule?(rule)

      :ok = Radio.Interface.set_volume(context.object, 1)
      emit(context, "Silent", [])
      assert_receive {:dbus_signal, ^silent, "Silent", []}, @timeout

      assert RemoteObject.unsubscribe(context.object, ref) == :ok
      assert Process.info(self(), :messages) == {:messages, []}
      refute rule?(rule)

      :ok = Radio.Interface.set_volume(context.object, 2)
      emit(context, "Silent", [])
      assert next() == {:dbus_signal, silent, "Silent", []}
    end

    test "says why there is no subscription", context do
      assert RemoteObject.watch(%{context.object | destination: "none"}, Radio.Interface) ==
               {:error, {:invalid_destination, "none"}}

      assert RemoteObject.watch(%{context.object | bus: context.client.conn}, Radio.Interface) ==
               {:error, :no_supervisor}
    end
  end

  describe "unsubscribe/2" do
    test "removes the rule from the bus, and nothing more arrives", context do
      {:ok, ref} = RemoteObject.subscribe(context.object, Radio.Interface, "Tuned")
      {:ok, silent} = RemoteObject.subscribe(context.object, Radio.Interface, "Silent")
      assert rule?(rule(context.name, "Tuned"))

      # This one is in the mailbox, or on its way.
      emit(context, "Tuned", ["a", 1])
      assert RemoteObject.unsubscribe(context.object, ref) == :ok
      refute_received {:dbus_signal, ^ref, _name, _args}
      refute rule?(rule(context.name, "Tuned"))
      assert rule?(owner_rule(context.name))

      emit(context, "Tuned", ["b", 2])
      emit(context, "Silent", [])
      assert next() == {:dbus_signal, silent, "Silent", []}

      assert RemoteObject.unsubscribe(context.object, silent) == :ok
      refute rule?(owner_rule(context.name))
      assert RemoteObject.unsubscribe(context.object, silent) == :ok
      assert Process.info(self(), :monitors) == {:monitors, []}
    end

    test "takes out of the mailbox what is there already", context do
      {:ok, ref} = RemoteObject.subscribe(context.object, Radio.Interface, "Tuned")
      {:ok, silent} = RemoteObject.subscribe(context.object, Radio.Interface, "Silent")
      emit(context, "Tuned", ["a", 1])
      emit(context, "Silent", [])
      # The first came before it.
      assert_receive {:dbus_signal, ^silent, "Silent", []}, @timeout

      assert RemoteObject.unsubscribe(context.object, ref) == :ok
      assert Process.info(self(), :messages) == {:messages, []}
    end

    test "is not for the subscription of another process", context do
      listener = start_listener(context.object, "Silent", :listener)
      assert_received {:listens, ^listener, ref}

      assert RemoteObject.unsubscribe(context.object, ref) == {:error, :not_subscriber}
      emit(context, "Silent", [])
      assert next_of(listener) == {"Silent", []}
    end
  end

  # The last subscription to a name ends, and another begins at once. A change of owner that
  # is in the mailbox by then is older than what the bus says to the second, and the one after
  # it may have come while no rule was there.
  test "an old change of owner is not taken for a new one", %{service: service} = context do
    signals = signals_process()
    stale = owner_changed_to_client(context)
    object = context.object
    test = self()

    first =
      start_supervised!(
        {Task,
         fn ->
           {:ok, ref} = RemoteObject.subscribe(object, Radio.Interface, "Silent")
           send(test, :subscribed)
           receive do: (:go -> :ok = RemoteObject.unsubscribe(object, ref))
         end}
      )

    assert_receive :subscribed, @timeout
    :ok = :sys.suspend(signals)
    send(first, :go)
    await_queue(signals, 1)

    second =
      Task.async(fn ->
        {:ok, ref} = RemoteObject.subscribe(object, Radio.Interface, "Tuned")
        send(test, :subscribed)
        assert_receive {:dbus_signal, ^ref, "Tuned", args}, @timeout
        args
      end)

    await_queue(signals, 2)
    send(signals, {:dbus, DBus.get_conn(:session), :signal, 1, stale})
    :ok = :sys.resume(signals)

    assert_receive :subscribed, @timeout
    forge(%{conn: DBus.get_conn(service)}, @path, @radio, "Tuned", "su", ["real", 1])
    assert Task.await(second) == ["real", 1]
  end

  describe "a connection that is lost" do
    test "ends the subscription, and the process can subscribe again at once", context do
      {:ok, ref} = RemoteObject.subscribe(context.object, Radio.Interface, "Silent")
      Process.exit(DBus.get_conn(:session), :kill)
      assert_receive {:DOWN, ^ref, :process, _pid, _reason}, @timeout

      {:ok, again} = RemoteObject.subscribe(context.object, Radio.Interface, "Silent")
      # The one of before is gone, and says so.
      assert RemoteObject.unsubscribe(context.object, ref) == :ok

      emit(context, "Silent", [])
      assert next() == {:dbus_signal, again, "Silent", []}
    end

    test "leaves nothing to unsubscribe from", context do
      {:ok, ref} = RemoteObject.subscribe(context.object, Radio.Interface, "Silent")
      :ok = stop_supervised(DBus)

      assert RemoteObject.unsubscribe(context.object, ref) == :ok
      assert Process.info(self(), :messages) == {:messages, []}
    end
  end

  test "a connection has no subscriber more as long as nobody asks for a signal", context do
    listeners = fn -> length(elem(Process.info(DBus.get_conn(:session), :monitors), 1)) end
    before = listeners.()
    {:ok, _ref} = RemoteObject.subscribe(context.object, Radio.Interface, "Silent")
    {:ok, _ref} = RemoteObject.subscribe(context.object, Radio.Interface, "Tuned")
    assert listeners.() == before + 1
  end

  defp emit(context, name, args, opts \\ [])
  defp emit(context, name, args, []), do: send(context.radio, {:emit, name, args})

  defp emit(context, name, args, opts) do
    forge(%{conn: DBus.get_conn(context.service)}, @path, @radio, name, "su", args, opts)
  end

  defp forge(client, path, interface, name, signature, args, opts \\ []) do
    signal = Message.signal(path, interface, name, [signature: signature, args: args] ++ opts)
    {:ok, _serial} = Connection.send(client.conn, signal)
  end

  # The bus has handled what this connection sent before.
  defp settle(client), do: {:ok, _id} = Interfaces.Bus.get_id(RemoteObject.bus(client.conn))

  defp own_name, do: DBus.Bus.unique_name(DBus.get_proxy(:session))

  defp next do
    assert_receive message when elem(message, 0) in [:dbus_signal, :dbus_properties, :DOWN],
                   @timeout

    message
  end

  defp next_of(listener) do
    assert_receive {^listener, {:dbus_signal, _ref, name, args}}, @timeout
    {name, args}
  end

  defp start_listener(object, signal, id) do
    start_supervised!(%{id: id, start: {Listener, :start_link, [{object, signal, self()}]}})
  end

  defp signals_process do
    {:registered_name, conn} = Process.info(DBus.get_conn(:session), :registered_name)
    :"#{String.replace_suffix(to_string(conn), "_conn", "_subs")}" |> Process.whereis()
  end

  defp await_queue(pid, length) do
    case Process.info(pid, :message_queue_len) do
      {:message_queue_len, ^length} -> :ok
      _other -> await_queue(pid, length)
    end
  end

  # The signal of the bus that says that `client` took the name, which it gives back.
  defp owner_changed_to_client(%{client: client, service: service, name: name}) do
    bus = DBus.get_proxy(:session)
    conn = DBus.get_conn(:session)
    :ok = Connection.subscribe(conn)
    :ok = DBus.Bus.add_match(bus, owner_rule(name))

    {:ok, :released} = DBus.Bus.release_name(DBus.get_proxy(service), name)
    {:ok, :primary_owner} = DBus.Bus.request_name(client.bus, name)
    {:ok, :released} = DBus.Bus.release_name(client.bus, name)
    {:ok, :primary_owner} = DBus.Bus.request_name(DBus.get_proxy(service), name)

    :ok = DBus.Bus.remove_match(bus, owner_rule(name))
    unique = DBus.Bus.unique_name(client.bus)

    [changed] =
      for {:dbus, ^conn, :signal, _serial, message} <- elem(Process.info(self(), :messages), 1),
          [^name, "", ^unique] <- [Message.args(message)],
          do: message

    changed
  end

  # It has handled the end of a process that ended before.
  defp await_signals_process, do: :sys.get_state(signals_process())

  defp rule(name, member) do
    "type='signal',sender='#{name}',path='#{@path}',interface='#{@radio}',member='#{member}'"
  end

  defp owner_rule(name) do
    "type='signal',sender='#{@bus}',path='#{@bus_path}',interface='#{@bus}'," <>
      "member='NameOwnerChanged',arg0='#{name}'"
  end

  # The bus says whether it had a rule when it is asked to remove it.
  defp rule?(rule) do
    bus = RemoteObject.bus(:session)

    case Interfaces.Bus.remove_match(bus, rule) do
      :ok ->
        :ok = Interfaces.Bus.add_match(bus, rule)
        true

      {:error, %DBus.Error{name: "org.freedesktop.DBus.Error.MatchRuleNotFound"}} ->
        false
    end
  end
end
