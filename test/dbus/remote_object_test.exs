defmodule DBus.RemoteObjectTest do
  use DBus.BusCase

  import ExUnit.CaptureLog

  alias DBus.Connection
  alias DBus.Interfaces
  alias DBus.Message
  alias DBus.RemoteObject

  require Message

  @timeout 5_000

  defmodule Probe.Interface do
    use DBus.Interface, name: "org.example.exdbus.Probe"

    method "Count" do
      arg "count", "u", :out
    end

    method "Split" do
      arg "pair", "(su)", :in
      arg "text", "s", :out
      arg "number", "u", :out
    end

    method "Configure" do
      arg "options", "a{sv}", :in
    end

    method "Fail" do
      arg "how", "s", :in
    end

    method "Hold" do
      arg "answer", "s", :out
    end

    method "Quiet" do
      annotation "org.freedesktop.DBus.Method.NoReply", "true"
    end

    # The annotation and the argument contradict each other.
    method "Loud" do
      annotation "org.freedesktop.DBus.Method.NoReply", "true"
      arg "answer", "s", :out
    end

    method "Take" do
      arg "from", "h", :in
    end

    method "Give" do
      arg "to", "a(sh)", :out
    end

    method "GiveLate" do
      arg "to", "h", :out
    end
  end

  # What a client may believe of the same interface.
  defmodule Probe.Other do
    use DBus.Interface, name: "org.example.exdbus.Probe"

    method "Count" do
      arg "count", "s", :out
    end

    method "Split" do
      arg "pair", "(su)", :in
      arg "both", "(su)", :out
    end

    method "Give" do
      arg "to", "h", :out
    end

    method "Missing"
  end

  # It counts the calls, whatever they are.
  defmodule Probe do
    use DBus.Server, interfaces: [Probe.Interface]

    @impl true
    def init(test), do: {:ok, %{test: test, count: 0}}

    @impl true
    def handle_method(method, args, call, state) do
      state = %{state | count: state.count + 1}
      handle(method, args, call, state)
    end

    defp handle("Count", [], _call, state), do: {:reply, [state.count], state}
    defp handle("Split", [{text, number}], _call, state), do: {:reply, [text, number], state}
    defp handle("Loud", [], _call, state), do: {:reply, ["loud"], state}

    defp handle("Configure", [_options], call, state) do
      send(state.test, {:configured, DBus.Message.typed_args(call.message)})
      {:reply, [], state}
    end

    defp handle("Fail", ["return"], _call, state) do
      {:error, "org.example.exdbus.Error.Returned", "returned", state}
    end

    defp handle("Fail", ["raise"], _call, _state) do
      raise DBus.Error, name: "org.example.exdbus.Error.Raised", message: "raised"
    end

    defp handle("Take", [fd], _call, state) do
      :ok = DBus.BusCase.write(fd, "from the server")
      {:reply, [], state}
    end

    # The other end is the test's.
    defp handle("Give", [], _call, state) do
      {fd, other_end} = DBus.BusCase.open_fd()
      :ok = :socket.setopt(other_end, {:otp, :controlling_process}, state.test)
      send(state.test, {:gave, other_end})
      {:reply, [[{"a", fd}]], state}
    end

    # `Hold`, `Quiet` and `GiveLate`.
    defp handle(_method, [], call, state) do
      send(state.test, {:held, call})
      {:noreply, state}
    end
  end

  defmodule Lamp.Interface do
    use DBus.Interface, name: "org.example.exdbus.Lamp"

    property "Level", "u", :readwrite
    property "Colors", "a(ys)", :readwrite
    property "Extra", "v", :readwrite
    property "Model", "s", :read
    property "Key", "s", :write
  end

  defmodule Lamp.Other do
    use DBus.Interface, name: "org.example.exdbus.Lamp"

    property "Level", "i", :readwrite
    property "Colors", "a(ys)", :readwrite
    property "Missing", "s", :read
  end

  defmodule Lamp do
    use DBus.Server, interfaces: [Lamp.Interface]

    require DBus.Message

    @impl true
    def init(_args) do
      extra = DBus.Message.dbus_variant(type: :int16, value: -3)
      {:ok, %{"Level" => 1, "Colors" => [{7, "red"}], "Extra" => extra, "Model" => "L-1"}}
    end

    @impl true
    def handle_method(_member, _args, _call, state), do: {:reply, [], state}

    @impl true
    def handle_get(name, _call, state), do: {:reply, Map.fetch!(state, name), state}

    @impl true
    def handle_set("Level", level, _call, state) when level > 9 do
      {:error, "org.example.exdbus.Error.TooBright", "9 at most", state}
    end

    # The bare value of a variant has lost the type that the client gave it.
    def handle_set("Extra", _value, call, state) do
      [_interface, _name, typed] = DBus.Message.typed_args(call.message)
      {:ok, %{state | "Extra" => DBus.Message.dbus_variant(typed, :value)}}
    end

    def handle_set(name, value, _call, state), do: {:ok, Map.put(state, name, value)}
  end

  defmodule Gauge.Interface do
    use DBus.Interface, name: "org.example.exdbus.Gauge"

    property "Level", "d", :readwrite

    method "Echo" do
      arg "given", "d", :in
      arg "returned", "d", :out
    end
  end

  # It tells the test what its handlers are given.
  defmodule Gauge do
    use DBus.Server, interfaces: [Gauge.Interface]

    @impl true
    def init(test), do: {:ok, %{test: test, level: 0.0}}

    @impl true
    def handle_method("Echo", [value], _call, state) do
      send(state.test, {:given, "Echo", value})
      {:reply, [value], state}
    end

    @impl true
    def handle_get("Level", _call, state), do: {:reply, state.level, state}

    @impl true
    def handle_set("Level", value, _call, state) do
      send(state.test, {:given, "Level", value})
      {:ok, %{state | level: value}}
    end
  end

  defmodule Guard.Interface do
    use DBus.Interface, name: "org.example.exdbus.Guard"

    method "Unlock"
    property "Code", "s", :readwrite
  end

  # It tells the test whether each call allows it to ask the user, and refuses to unlock
  # without asking.
  defmodule Guard do
    use DBus.Server, interfaces: [Guard.Interface]

    alias DBus.Message

    @impl true
    def init(test), do: {:ok, %{test: test, code: "0000"}}

    @impl true
    def handle_method("Unlock", [], call, state) do
      send(
        state.test,
        {:allowed, "Unlock", Message.allow_interactive_authorization?(call.message)}
      )

      if Message.allow_interactive_authorization?(call.message) do
        {:reply, [], state}
      else
        raise DBus.Error.InteractiveAuthorizationRequired, message: "Ask the user"
      end
    end

    @impl true
    def handle_get("Code", call, state) do
      send(state.test, {:allowed, "Get", Message.allow_interactive_authorization?(call.message)})
      {:reply, state.code, state}
    end

    @impl true
    def handle_set("Code", code, call, state) do
      send(state.test, {:allowed, "Set", Message.allow_interactive_authorization?(call.message)})
      {:ok, %{state | code: code}}
    end
  end

  # The service is the connection under test, by its unique name, and the caller is
  # another program, unless a test says otherwise.
  setup %{client: client} do
    start_server("/hello", Hello.Server, greeting: "Hi")
    start_server("/probe", Probe, self())
    start_server("/lamp", Lamp, [])
    start_server("/guard", Guard, self())

    service = DBus.Bus.unique_name(DBus.get_proxy(:session))

    {:ok,
     hello: RemoteObject.new(client.conn, service, "/hello"),
     probe: RemoteObject.new(client.conn, service, "/probe"),
     lamp: RemoteObject.new(client.conn, service, "/lamp"),
     guard: RemoteObject.new(client.conn, service, "/guard")}
  end

  test "a method is called with the contract that its server uses", %{hello: hello} do
    assert RemoteObject.call(hello, Hello.Interface, "SayHello", ["Ada"]) == {:ok, ["Hi Ada"]}
  end

  test "the values are a list, with one element for each argument", %{probe: probe} do
    assert RemoteObject.call(probe, Probe.Interface, "Split", [{"a", 2}]) == {:ok, ["a", 2]}
    assert RemoteObject.call(probe, DBus.Interfaces.Peer, "Ping", []) == {:ok, []}
  end

  test "the connection that serves an object can call it", %{hello: hello} do
    assert RemoteObject.call(%{hello | bus: :session}, Hello.Interface, "SayHello", ["Ada"]) ==
             {:ok, ["Hi Ada"]}
  end

  describe "the functions of a contract" do
    test "call the service that implements it", %{hello: hello} do
      assert Hello.Interface.say_hello(hello, "Ada") == {:ok, "Hi Ada"}
      assert Hello.Interface.greeting(hello) == {:ok, "Hi"}
      assert Hello.Interface.set_greeting(hello, "Hey") == :ok
      assert Hello.Interface.greeting(hello) == {:ok, "Hey"}
    end

    test "return a value for each shape of reply", %{client: client, hello: hello} do
      start_server("/panel", Panel.Server, [])
      panel = RemoteObject.new(client.conn, hello.destination, "/panel")

      assert Panel.Client.layout(panel) == {3, -1, ["label"]}
      assert Panel.Client.paint(panel) == {<<1, 2>>, <<1, 2>>}
      assert Panel.Client.brighten(panel) == {:ok, 1.0}
      assert Panel.Client.reset(panel) == :ok
      assert Panel.Interface.level(panel) == {:ok, 0.5}
    end

    test "return the errors of the remote object", %{probe: probe} do
      assert {:error, %DBus.Error{name: "org.example.exdbus.Error.Raised"}} =
               Probe.Interface.fail(probe, "raise")

      assert Probe.Other.count(probe) == {:error, {:bad_reply, "u"}}
      assert {:error, {:marshal, _reason}} = Probe.Interface.fail(probe, 1)
    end

    test "are there for the standard interfaces", %{hello: hello} do
      assert Interfaces.Peer.ping(hello) == :ok
      assert {:ok, "<!DOCTYPE" <> _} = Interfaces.Introspectable.introspect(hello)

      assert Interfaces.Properties.get_all(hello, "org.example.Hello") ==
               {:ok, %{"Greeting" => "Hi"}}
    end
  end

  describe "the bus" do
    test "is called through its contract", %{client: client} do
      bus = RemoteObject.bus(:session)
      unique = DBus.Bus.unique_name(client.bus)
      name = "org.example.exdbus.RemoteObject"

      assert Interfaces.Bus.name_has_owner(bus, name) == {:ok, false}
      assert {:ok, :primary_owner} = DBus.Bus.request_name(client.bus, name)
      assert Interfaces.Bus.name_has_owner(bus, name) == {:ok, true}
      assert Interfaces.Bus.get_name_owner(bus, name) == {:ok, unique}
      assert {:ok, names} = Interfaces.Bus.list_names(bus)
      assert name in names and unique in names

      # The two connections are of this process.
      assert {:ok, pid} = Interfaces.Bus.get_connection_unix_process_id(bus, unique)
      assert Integer.to_string(pid) == System.pid()

      assert {:ok, %{"UnixUserID" => user, "ProcessID" => ^pid}} =
               Interfaces.Bus.get_connection_credentials(bus, unique)

      assert Interfaces.Bus.get_connection_unix_user(bus, unique) == {:ok, user}

      assert {:ok, features} = Interfaces.Bus.features(bus)
      assert Enum.all?(features, &is_binary/1)
    end

    test "answers with its own errors", %{client: client} do
      bus = RemoteObject.bus(client.conn)

      assert {:error, %DBus.Error{name: "org.freedesktop.DBus.Error.NameHasNoOwner"}} =
               Interfaces.Bus.get_name_owner(bus, "org.example.exdbus.Nobody")

      assert {:error, %DBus.Error{name: "org.freedesktop.DBus.Error.Failed"}} =
               Interfaces.Bus.hello(bus)
    end

    # The names of the arguments are left out: the bus gives none.
    test "has each member of the contract, with its types", %{client: client} do
      {:ok, xml} = Interfaces.Introspectable.introspect(RemoteObject.bus(client.conn))
      members = fn xml -> xml |> interface("org.freedesktop.DBus") |> MapSet.new(&types/1) end

      contract = members.(DBus.Interface.to_xml(Interfaces.Bus))
      assert MapSet.size(contract) == 24

      # The signal came with dbus 1.15, and a bus may be older.
      recent = {"signal", "ActivatableServicesChanged", nil, nil, []}
      assert recent in contract
      assert contract |> MapSet.delete(recent) |> MapSet.subset?(members.(xml))
    end

    defp interface(xml, name) do
      {"node", _attributes, interfaces} = DBus.IntrospectionXml.parse(xml)
      [members] = for {"interface", [{"name", ^name}], members} <- interfaces, do: members
      members
    end

    defp types({kind, attributes, children}) do
      attributes = Map.new(attributes)

      args =
        for {"arg", arg, []} <- children, do: {Map.new(arg)["direction"], Map.new(arg)["type"]}

      {kind, attributes["name"], attributes["type"], attributes["access"], args}
    end
  end

  describe "an error" do
    test "that the handler returns or raises has its name and its text", %{probe: probe} do
      assert fail(probe, "return") ==
               {:error,
                %DBus.Error{name: "org.example.exdbus.Error.Returned", message: "returned"}}

      assert {:error, error} = fail(probe, "raise")
      assert error == %DBus.Error{name: "org.example.exdbus.Error.Raised", message: "raised"}
      assert_raise DBus.Error, "raised", fn -> raise error end
    end

    test "of the library or of the bus too", %{hello: hello, probe: probe} do
      assert {:error, %DBus.Error{name: "org.freedesktop.DBus.Error.UnknownMethod"}} =
               RemoteObject.call(probe, Probe.Other, "Missing", [])

      assert {:error, %DBus.Error{name: "org.freedesktop.DBus.Error.ServiceUnknown"}} =
               RemoteObject.call(
                 %{hello | destination: "org.example.exdbus.Nobody"},
                 Hello.Interface,
                 "SayHello",
                 ["Ada"]
               )
    end

    test "that has no text has its name for one", %{probe: probe} do
      # Other programs send such an error, and no builder makes it. `body_sig` and `body` are
      # internal to erlang-dbus: a release of it may break this test, and no application.
      no_text = fn call ->
        call
        |> Message.error("org.example.exdbus.Error.Mute", "")
        |> Message.dbus_message(body_sig: [], body: [])
      end

      assert {{:error, error}, _log} = answered(probe, no_text)

      assert error == %DBus.Error{
               name: "org.example.exdbus.Error.Mute",
               message: "org.example.exdbus.Error.Mute"
             }
    end
  end

  describe "a property" do
    test "is read and written with the contract that its server uses", %{hello: hello} do
      assert RemoteObject.get(hello, Hello.Interface, "Greeting") == {:ok, "Hi"}
      assert RemoteObject.set(hello, Hello.Interface, "Greeting", "Hey") == :ok
      assert RemoteObject.get(hello, Hello.Interface, "Greeting") == {:ok, "Hey"}
      assert RemoteObject.get_all(hello, Hello.Interface) == {:ok, %{"Greeting" => "Hey"}}
      assert RemoteObject.call(hello, Hello.Interface, "SayHello", ["Ada"]) == {:ok, ["Hey Ada"]}
    end

    test "has a value of any type, given and taken bare", %{lamp: lamp} do
      assert RemoteObject.set(lamp, Lamp.Interface, "Level", 5) == :ok
      assert RemoteObject.set(lamp, Lamp.Interface, "Colors", [{1, "a"}, {2, "b"}]) == :ok

      assert RemoteObject.get_all(lamp, Lamp.Interface) ==
               {:ok,
                %{
                  "Level" => 5,
                  "Colors" => [{1, "a"}, {2, "b"}],
                  "Extra" => -3,
                  "Model" => "L-1"
                }}
    end

    # The contract says that there is a variant, and the caller what it holds.
    test "that is a variant is written with the type of what it holds", %{lamp: lamp} do
      assert RemoteObject.get(lamp, Lamp.Interface, "Extra") == {:ok, -3}

      extra = Message.dbus_variant(type: :string, value: "dim")
      assert RemoteObject.set(lamp, Lamp.Interface, "Extra", extra) == :ok
      assert RemoteObject.get(lamp, Lamp.Interface, "Extra") == {:ok, "dim"}
    end

    test "of another type than the contract is an error, and is left out", %{lamp: lamp} do
      assert RemoteObject.get(lamp, Lamp.Other, "Level") == {:error, {:bad_reply, "u"}}

      # `Extra` and `Model` are those of a service that is newer than the contract.
      assert RemoteObject.get_all(lamp, Lamp.Other) == {:ok, %{"Colors" => [{7, "red"}]}}

      assert {:error, %DBus.Error{name: "org.freedesktop.DBus.Error.InvalidArgs"}} =
               RemoteObject.set(lamp, Lamp.Other, "Level", 2)

      assert RemoteObject.get(lamp, Lamp.Interface, "Level") == {:ok, 1}
    end

    test "that the service refuses is its error, with its name", %{lamp: lamp} do
      assert RemoteObject.set(lamp, Lamp.Interface, "Level", 10) ==
               {:error,
                %DBus.Error{name: "org.example.exdbus.Error.TooBright", message: "9 at most"}}

      for {name, request} <- [
            {"AccessDenied", &RemoteObject.get(&1, Lamp.Interface, "Key")},
            {"PropertyReadOnly", &RemoteObject.set(&1, Lamp.Interface, "Model", "L-2")},
            {"UnknownProperty", &RemoteObject.get(&1, Lamp.Other, "Missing")}
          ] do
        expected = "org.freedesktop.DBus.Error." <> name
        assert {:error, %DBus.Error{name: ^expected}} = request.(lamp)
      end
    end

    # The server would answer, and `:marshal` and `:unknown_property` say that it did not.
    test "that the contract does not have, or a value that does not fit, is not sent", context do
      lamp = context.lamp

      assert RemoteObject.get(lamp, Lamp.Interface, "Missing") ==
               {:error, {:unknown_property, "Missing"}}

      assert RemoteObject.set(lamp, Lamp.Interface, "Missing", 1) ==
               {:error, {:unknown_property, "Missing"}}

      for value <- [-1, "1", nil] do
        assert {:error, {:marshal, _reason}} =
                 RemoteObject.set(lamp, Lamp.Interface, "Level", value)
      end

      assert RemoteObject.get(lamp, Lamp.Interface, "Level") == {:ok, 1}
    end
  end

  # The next call is answered, so the connection was not closed, and is the first that
  # the server sees.
  # One that is not decoded ends the connection of who receives it, so the call that follows
  # each of them is the point too.
  describe "a double that is no number" do
    setup %{hello: hello} do
      start_server("/gauge", Gauge, self())
      {:ok, gauge: %{hello | path: "/gauge"}}
    end

    test "goes both ways, in a method and in a property", %{gauge: gauge} do
      conns = {gauge.bus, DBus.get_conn(:session)}

      for value <- [:nan, :infinity, :neg_infinity] do
        assert Gauge.Interface.echo(gauge, value) == {:ok, value}
        assert_receive {:given, "Echo", ^value}, @timeout

        assert Gauge.Interface.set_level(gauge, value) == :ok
        assert_receive {:given, "Level", ^value}, @timeout
        assert Gauge.Interface.level(gauge) == {:ok, value}
        assert RemoteObject.get_all(gauge, Gauge.Interface) == {:ok, %{"Level" => value}}

        assert Gauge.Interface.echo(gauge, 0.5) == {:ok, 0.5}
      end

      assert conns == {gauge.bus, DBus.get_conn(:session)}
      assert Process.alive?(gauge.bus)
    end

    # The client above is this library too, and would agree with its own mistake.
    @tag :dbus_send
    test "is that of another program", %{gauge: gauge} do
      args = ~w[--session --print-reply --reply-timeout=5000 --dest=#{gauge.destination} /gauge
                org.example.exdbus.Gauge.Echo]

      for {text, value} <- [{"nan", :nan}, {"inf", :infinity}, {"-inf", :neg_infinity}] do
        {output, status} =
          System.cmd("dbus-send", args ++ ["double:#{text}"], stderr_to_stdout: true)

        assert {status, output =~ ~r/^ *double #{text}$/m} == {0, true}, output
        assert_receive {:given, "Echo", ^value}, @timeout
      end

      assert Gauge.Interface.echo(gauge, 0.5) == {:ok, 0.5}
    end
  end

  test "what cannot be called is not sent", %{probe: probe} do
    contract = Probe.Interface
    too_long = "a." <> String.duplicate("b", 254)

    for {name, args} <- [{"Fail", [1]}, {"Fail", []}, {"Fail", ["a", "b"]}, {"Fail", [<<255>>]}] do
      assert {:error, {:marshal, _reason}} = RemoteObject.call(probe, contract, name, args)
    end

    assert {:error, {:marshal, _reason}} =
             RemoteObject.call(%{probe | path: "probe"}, contract, "Count", [])

    for name <- ["", "nodots", "two words.a", "a..b", "a.1b", ":", too_long, nil, :session] do
      assert RemoteObject.call(%{probe | destination: name}, contract, "Count", []) ==
               {:error, {:invalid_destination, name}}
    end

    assert RemoteObject.call(probe, contract, "Missing", []) ==
             {:error, {:unknown_method, "Missing"}}

    # No limit is so high that it could be open.
    assert RemoteObject.call(probe, contract, "Take", [0x7FFFFFFE]) ==
             {:error, {:unix_fd, :ebadf}}

    for fd <- [-1, nil, 0x80000000] do
      assert {:error, {:marshal, _reason}} = RemoteObject.call(probe, contract, "Take", [fd])
    end

    assert RemoteObject.call(probe, contract, "Count", []) == {:ok, [1]}
  end

  # Taken for text, the first list would reach the service as "ab". The count says that the
  # service was not called for any.
  test "a list in a variant is sent with its type, or not at all", %{probe: probe} do
    for bare <- [["a", "b"], [], ~c"ab"] do
      assert {:error, {:marshal, _reason}} = Probe.Interface.configure(probe, %{"tags" => bare})
    end

    assert Probe.Interface.count(probe) == {:ok, 1}

    tags = Message.dbus_variant(type: {:array, :string}, value: ["a", "b"])
    assert Probe.Interface.configure(probe, %{"tags" => tags}) == :ok
    assert_receive {:configured, [%{"tags" => ^tags}]}, @timeout
  end

  test "a reply of other types than the contract is an error", %{probe: probe} do
    assert RemoteObject.call(probe, Probe.Other, "Count", []) == {:error, {:bad_reply, "u"}}

    # One structure, and two arguments, have the same body.
    assert RemoteObject.call(probe, Probe.Other, "Split", [{"a", 2}]) ==
             {:error, {:bad_reply, "su"}}
  end

  # The other end of a descriptor reads `:closed` once each copy of it is closed, wherever it
  # is: `open_fd/0`.
  describe "a file descriptor" do
    test "that is given to a function is written to by the server, and stays open", context do
      {fd, other_end} = open_fd()
      assert Probe.Interface.take(context.probe, fd) == :ok
      assert :socket.recv(other_end, 15, @timeout) == {:ok, "from the server"}

      assert :ok = write(fd, "afterwards")
      assert :socket.recv(other_end, 10, @timeout) == {:ok, "afterwards"}
      assert :ok = :dbus_fd.close(fd)
      assert :socket.recv(other_end, 0, @timeout) == {:error, :closed}
    end

    test "that a function returns is read from, and closed by who called", %{probe: probe} do
      assert {:ok, [{"a", fd}]} = Probe.Interface.give(probe)
      assert_receive {:gave, other_end}, @timeout

      :ok = :socket.send(other_end, "from the other end")
      assert read(fd, 18) == "from the other end"
      assert :ok = :dbus_fd.close(fd)
      assert :socket.recv(other_end, 0, @timeout) == {:error, :closed}
    end

    test "goes both ways, at any depth", %{client: client, probe: probe} do
      start_server("/panel", Panel.Server, [])
      {fd, other_end} = open_fd()
      assert Panel.Client.attach(%{probe | bus: client.conn, path: "/panel"}, fd) == [:ok, :ok]
      assert :ok = :dbus_fd.close(fd)
      assert :socket.recv(other_end, 0, @timeout) == {:error, :closed}
    end

    test "is closed when the reply has other types than the contract", %{probe: probe} do
      assert RemoteObject.call(probe, Probe.Other, "Give", []) == {:error, {:bad_reply, "a(sh)"}}
      assert_receive {:gave, other_end}, @timeout
      assert :socket.recv(other_end, 0, @timeout) == {:error, :closed}
    end

    test "is closed when the reply comes after the timeout", %{probe: probe} do
      assert RemoteObject.call(%{probe | timeout: 0}, Probe.Interface, "GiveLate", []) ==
               {:error, :timeout}

      assert_receive {:held, call}, @timeout
      {fd, other_end} = open_fd()
      :ok = DBus.Server.reply(call, [fd])
      assert :ok = :dbus_fd.close(fd)
      assert :socket.recv(other_end, 0, @timeout) == {:error, :closed}
      assert Process.info(self(), :messages) == {:messages, []}
    end

    test "is closed when the contract has no place for it", %{probe: probe} do
      assert {{:ok, [1]}, log, other_end} = answered_with_fd(probe, "Count", "u", [1])
      assert log =~ "Closing 1 file descriptor(s) of a reply"
      assert :socket.recv(other_end, 0, @timeout) == {:error, :closed}
    end

    test "is closed when the reply has another index than its own", %{probe: probe} do
      assert {{:error, {:bad_fd_index, 1}}, _log, other_end} =
               answered_with_fd(probe, "GiveLate", "h", [1])

      assert :socket.recv(other_end, 0, @timeout) == {:error, :closed}
    end

    test "that a reply has twice is two, each to be closed", %{probe: probe} do
      values = [[{"a", 0}, {"b", 0}]]

      assert {{:ok, [[{"a", first}, {"b", second}]]}, _log, other_end} =
               answered_with_fd(probe, "Give", "a(sh)", values)

      assert first != second
      for fd <- [first, second], do: assert(:ok = :dbus_fd.close(fd))
      assert :socket.recv(other_end, 0, @timeout) == {:error, :closed}
    end

    # A bus that is reached over TCP, as its connection answers.
    test "is refused when the bus carries none", %{probe: probe} do
      conn =
        spawn_link(fn ->
          receive do
            {:"$gen_call", from, {:send, :method_call, _message}} ->
              GenServer.reply(from, {:error, :unix_fd_not_negotiated})
          end
        end)

      assert Probe.Interface.take(%{probe | bus: conn}, 0) ==
               {:error, {:unix_fd, :unix_fd_not_negotiated}}
    end
  end

  # The second call goes after the late reply on the same way, so that one has arrived.
  test "a reply that is late is not left in the mailbox", %{probe: probe} do
    assert RemoteObject.call(%{probe | timeout: 0}, Probe.Interface, "Hold", []) ==
             {:error, :timeout}

    assert_receive {:held, call}, @timeout
    :ok = DBus.Server.reply(call, ["late"])

    assert RemoteObject.call(probe, Probe.Interface, "Count", []) == {:ok, [2]}
    assert Process.info(self(), :messages) == {:messages, []}
  end

  # What the module documentation says of who answers, and the way it gives to call the owner.
  test "a call to a well-known name takes the reply of any client, and one to its owner the " <>
         "owner's",
       %{client: client, probe: probe} do
    name = "org.example.exdbus.Owned"
    {:ok, :primary_owner} = DBus.Bus.request_name(DBus.get_proxy(:session), name)
    forger = start_client(:forger)

    {:ok, owner} = Interfaces.Bus.get_name_owner(RemoteObject.bus(client.conn), name)
    assert owner == probe.destination

    assert answered_first(%{probe | destination: name}, forger) == {:ok, ["forged"]}
    assert answered_first(%{probe | destination: owner}, forger) == {:ok, ["owner"]}
  end

  # The bus handles the messages of one connection in their order: once it has answered the
  # forger, it has passed on the forged reply, which so comes before that of the owner.
  defp answered_first(object, forger) do
    waiting = Task.async(fn -> RemoteObject.call(object, Probe.Interface, "Hold", []) end)
    assert_receive {:held, call}, @timeout

    forged = Message.method_return(call.message, "s", ["forged"])
    :ok = Connection.reply(forger.conn, call.message, forged)
    {:ok, _id} = Interfaces.Bus.get_id(RemoteObject.bus(forger.conn))

    :ok = DBus.Server.reply(call, ["owner"])
    Task.await(waiting)
  end

  test "a method annotated NoReply is not waited for, unless it returns something", context do
    probe = %{context.probe | timeout: :infinity}

    assert RemoteObject.call(probe, Probe.Interface, "Quiet", []) == {:ok, []}
    assert_receive {:held, call}, @timeout
    assert Message.no_reply_expected?(call.message)

    assert RemoteObject.call(probe, Probe.Interface, "Loud", []) == {:ok, ["loud"]}
  end

  # `:session` is called from the connection that is lost, and the service is the client.
  test "the same struct works on the connection that follows one that is lost", %{
    client: client
  } do
    start_server("/hello", Hello.Server, [greeting: "Hi"], client.conn, :other_hello)
    hello = RemoteObject.new(:session, DBus.Bus.unique_name(client.bus), "/hello")
    assert RemoteObject.call(hello, Hello.Interface, "SayHello", ["Ada"]) == {:ok, ["Hi Ada"]}

    lost = DBus.Bus.unique_name(DBus.get_proxy(:session))
    :ok = Connection.subscribe(client.conn)
    :ok = DBus.Bus.add_match(client.bus, type: :signal, member: "NameOwnerChanged")

    Process.exit(DBus.get_conn(:session), :kill)
    assert ":" <> _ = await_new_connection(client, lost)

    assert RemoteObject.call(hello, Hello.Interface, "SayHello", ["Ada"]) == {:ok, ["Hi Ada"]}
  end

  test "a connection that ends during a call, or that there is not, is an error", context do
    start_server("/hold", Probe, self(), context.client.conn, :holder)
    holder = RemoteObject.new(:session, DBus.Bus.unique_name(context.client.bus), "/hold")

    waiting =
      Task.async(fn ->
        RemoteObject.call(%{holder | timeout: :infinity}, Probe.Interface, "Hold", [])
      end)

    assert_receive {:held, _call}, @timeout
    Process.exit(DBus.get_conn(:session), :kill)
    assert Task.await(waiting) == {:error, {:connection_down, :killed}}

    # No test starts this one.
    assert RemoteObject.call(%{holder | bus: "unix:path=/none"}, Probe.Interface, "Count", []) ==
             {:error, {:connection_down, :noproc}}
  end

  describe "an object that allows interactive authorization" do
    @required "org.freedesktop.DBus.Error.InteractiveAuthorizationRequired"

    test "says so on each call, and one that does not is refused", %{guard: guard} do
      assert {:error, %DBus.Error{name: @required, message: "Ask the user"}} =
               RemoteObject.call(guard, Guard.Interface, "Unlock", [])

      assert_received {:allowed, "Unlock", false}

      allowed = %{guard | allow_interactive_authorization: true, timeout: 120_000}
      assert RemoteObject.call(allowed, Guard.Interface, "Unlock", []) == {:ok, []}
      assert_received {:allowed, "Unlock", true}
    end

    test "says so to read and to write a property too", %{guard: guard} do
      allowed = %{guard | allow_interactive_authorization: true}

      assert RemoteObject.set(allowed, Guard.Interface, "Code", "1234") == :ok
      assert_received {:allowed, "Set", true}
      assert RemoteObject.get(allowed, Guard.Interface, "Code") == {:ok, "1234"}
      assert_received {:allowed, "Get", true}
      assert RemoteObject.get_all(allowed, Guard.Interface) == {:ok, %{"Code" => "1234"}}
      assert_received {:allowed, "Get", true}

      assert RemoteObject.set(guard, Guard.Interface, "Code", "0000") == :ok
      assert_received {:allowed, "Set", false}
      assert RemoteObject.get(guard, Guard.Interface, "Code") == {:ok, "0000"}
      assert_received {:allowed, "Get", false}
    end
  end

  test "an option that does not exist is refused" do
    assert %RemoteObject{timeout: 10, allow_interactive_authorization: false} =
             RemoteObject.new(:session, "a.b", "/", timeout: 10)

    assert %RemoteObject{allow_interactive_authorization: true} =
             RemoteObject.new(:session, "a.b", "/", allow_interactive_authorization: true)

    assert_raise ArgumentError, fn -> RemoteObject.new(:session, "a.b", "/", time: 10) end
  end

  defp fail(probe, how), do: RemoteObject.call(probe, Probe.Interface, "Fail", [how])

  # Calls an object that this process serves by hand, with the reply that `reply` makes of
  # the call. Returns the result, and what was logged.
  defp answered(probe, method \\ "Count", reply) do
    conn = DBus.get_conn(:session)
    :ok = Connection.export(conn, "/by_hand")

    with_log(fn ->
      object = %{probe | path: "/by_hand"}
      calling = Task.async(fn -> RemoteObject.call(object, Probe.Interface, method, []) end)

      assert_receive {:dbus, ^conn, :method_call, _serial, call}, @timeout
      :ok = Connection.reply(conn, call, reply.(call))
      Task.await(calling)
    end)
  end

  # As `answered/3`, where a descriptor goes with the reply. Returns its other end too.
  defp answered_with_fd(probe, method, signature, values) do
    {fd, other_end} = open_fd()

    {result, log} =
      answered(probe, method, fn call ->
        call |> Message.method_return(signature, values) |> Message.dbus_message(fds: [fd])
      end)

    assert :ok = :dbus_fd.close(fd)
    {result, log, other_end}
  end

  defp start_server(path, module, args, conn \\ DBus.get_conn(:session), id \\ nil) do
    start_supervised!(%{
      id: id || module,
      start: {DBus.Server, :start_link, [module, args, [conn: conn, path: path]]},
      # A connection that is lost stops it, and it would not find the next one.
      restart: :temporary
    })
  end

  # The unique name of the connection that says `Hello` once `lost` is gone.
  defp await_new_connection(%{conn: conn} = client, lost) do
    assert_receive {:dbus, ^conn, :signal, _serial, message}, @timeout

    case Message.args(message) do
      [":" <> _ = new, "", new] when new != lost -> new
      _other -> await_new_connection(client, lost)
    end
  end
end
