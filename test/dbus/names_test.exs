defmodule DBus.NamesTest do
  use DBus.BusCase

  alias DBus.Bus
  alias DBus.Connection
  alias DBus.Message

  defmodule Probe.Interface do
    use DBus.Interface, name: "org.example.exdbus.Names"

    method "Ping" do
      arg "pong", "s", :out
    end

    method "Hold" do
      arg "released", "b", :out
    end
  end

  # The process of the test is registered under the name of its module.
  defmodule Probe do
    use DBus.Server, interfaces: [Probe.Interface]

    @impl true
    def handle_method("Ping", [], _call, state), do: {:reply, ["pong"], state}

    def handle_method("Hold", [], _call, state) do
      send(DBus.NamesTest, {:held, self()})

      receive do
        :release -> {:reply, [true], state}
      end
    end
  end

  @name "org.example.exdbus.p#{System.pid()}.Names"
  @path "/org/example/exdbus/Names"
  @interface "org.example.exdbus.Names"
  @dbus "org.freedesktop.DBus"

  defmodule Service do
    use DBus.Service, name: "org.example.exdbus.p#{System.pid()}.Names"

    object "/org/example/exdbus/Names", Probe
  end

  defmodule Nameless do
    use DBus.Service

    object "/org/example/exdbus/Names", Probe
  end

  setup do
    Process.register(self(), __MODULE__)
    :ok
  end

  describe "the name of a service" do
    test "may be none: the service answers to the unique name of its connection",
         %{client: client} do
      start_supervised!({Nameless, bus: :session})
      unique = Bus.unique_name(DBus.get_proxy(:session))

      assert ping(client, unique) == {:ok, "pong"}
      # It asked for nothing: the bus has no other name for this connection.
      assert names_of(client, unique) == [unique]

      :ok = stop_supervised(Nameless)

      assert {:error, {"org.freedesktop.DBus.Error.UnknownObject", _text}} = ping(client, unique)
    end

    test "may be given when it starts", %{client: client} do
      start_supervised!({Nameless, bus: :session, name: @name})
      assert ping(client) == {:ok, "pong"}
    end

    test "is the one given when it starts, if its module has one too", %{client: client} do
      start_supervised!({Service, bus: :session, name: @name <> ".Other"})

      assert ping(client, @name <> ".Other") == {:ok, "pong"}
      assert names_of(client, owner(client, @name <> ".Other")) |> Enum.member?(@name) == false
    end

    test "is a string, and the only options are those of a service" do
      assert_raise ArgumentError, ~r/name: is the name/, fn ->
        Service.start_link(bus: :session, name: :hello)
      end

      assert_raise ArgumentError, ~r/:path is not an option/, fn ->
        Service.start_link(bus: :session, path: "/")
      end

      assert_raise ArgumentError, ~r/when_taken: is about the name/, fn ->
        Nameless.start_link(bus: :session, when_taken: :wait)
      end
    end
  end

  describe "when the name is taken at the start" do
    test "the service stops, by default", %{client: client} do
      {:ok, :primary_owner} = Bus.request_name(client.bus, @name)
      Process.flag(:trap_exit, true)

      assert Service.start_link(bus: :session, notify: self()) == {:error, {:name_taken, @name}}
      refute_received {:dbus_name, _name, _event}
      # It is not in the queue either.
      assert queue(client) == [unique(client)]
    end

    test "or it waits, and is told when the name comes", %{client: client} do
      {:ok, :primary_owner} = Bus.request_name(client.bus, @name)

      start_supervised!({Service, bus: :session, when_taken: :wait, notify: self()})
      assert_received {:dbus_name, @name, :queued}
      # Its objects are served already.
      assert ping(client, Bus.unique_name(DBus.get_proxy(:session))) == {:ok, "pong"}

      {:ok, :released} = Bus.release_name(client.bus, @name)
      assert_receive {:dbus_name, @name, :acquired}, 5_000
      assert ping(client) == {:ok, "pong"}
    end

    test "a service that waits leaves the queue when it stops", %{client: client} do
      {:ok, :primary_owner} = Bus.request_name(client.bus, @name)
      start_supervised!({Service, bus: :session, when_taken: :wait})
      assert length(queue(client)) == 2

      :ok = stop_supervised(Service)
      assert queue(client) == [unique(client)]
    end

    test "or it takes the name, if its owner allows that", %{client: client} do
      {:ok, :primary_owner} = Bus.request_name(client.bus, @name, [:allow_replacement])

      start_supervised!({Service, bus: :session, replace_existing: true, notify: __MODULE__})
      assert_received {:dbus_name, @name, :acquired}
      assert ping(client) == {:ok, "pong"}
    end
  end

  describe "when another program takes the name" do
    test "it cannot, unless the service allows it", %{client: client} do
      start_supervised!({Service, bus: :session})
      assert Bus.request_name(client.bus, @name, [:replace_existing]) == {:ok, :in_queue}
    end

    test "the service is told, stops, and is not started again", %{client: client} do
      {supervisor, service} = start_application(allow_replacement: true, notify: self())
      assert_received {:dbus_name, @name, :acquired}

      ref = Process.monitor(service)
      {:ok, :primary_owner} = Bus.request_name(client.bus, @name, [:replace_existing])
      assert_receive {:dbus_name, @name, :lost}, 5_000
      assert_receive {:DOWN, ^ref, _, _, {:shutdown, {:name_lost, @name}}}, 5_000

      assert next_child(supervisor, service) == :undefined
      assert queue(client) == [unique(client)]
    end

    test "the application ends with it, if it says so", %{client: client} do
      {supervisor, _service} =
        start_application([allow_replacement: true], [significant: true],
          auto_shutdown: :any_significant
        )

      ref = Process.monitor(supervisor)
      {:ok, :primary_owner} = Bus.request_name(client.bus, @name, [:replace_existing])
      assert_receive {:DOWN, ^ref, _, _, :shutdown}, 5_000
    end

    test "or the service waits, and gets it back", %{client: client} do
      opts = [bus: :session, allow_replacement: true, when_taken: :wait, notify: self()]
      start_supervised!({Service, opts})
      assert_received {:dbus_name, @name, :acquired}

      {:ok, :primary_owner} = Bus.request_name(client.bus, @name, [:replace_existing])
      assert_receive {:dbus_name, @name, :lost}, 5_000
      {:ok, :released} = Bus.release_name(client.bus, @name)
      assert_receive {:dbus_name, @name, :acquired}, 5_000
      assert ping(client) == {:ok, "pong"}
    end
  end

  # Both signals are addressed to the connection, which needs no match rule for them.
  test "a NameLost or a NameAcquired that another program sends is ignored",
       %{client: client} do
    service = start_supervised!({Service, bus: :session, notify: self()})
    assert_received {:dbus_name, @name, :acquired}
    forge(client, "NameLost")
    seen(client, service)
    refute_received {:dbus_name, _name, _event}
    :ok = stop_supervised(Service)

    {:ok, :primary_owner} = Bus.request_name(client.bus, @name)
    service = start_supervised!({Service, bus: :session, when_taken: :wait, notify: self()})
    assert_received {:dbus_name, @name, :queued}
    forge(client, "NameAcquired")
    seen(client, service)
    refute_received {:dbus_name, _name, _event}
  end

  test "the descriptors of a signal are closed", %{client: client} do
    start_supervised!({Service, bus: :session})
    other_end = send_with_socket(client, forged("NameLost"))
    assert :socket.recv(other_end, 0, 5_000) == {:error, :closed}
  end

  test "a process to notify that is not there changes nothing", %{client: client} do
    start_supervised!({Service, bus: :session, notify: DBus.NamesTest.Nobody})
    assert ping(client) == {:ok, "pong"}
  end

  # A supervisor that allows a single restart: the service comes back at its first try.
  test "a service that waits does so again after its connection is lost", %{client: client} do
    {:ok, :primary_owner} = Bus.request_name(client.bus, @name)
    :ok = stop_supervised(DBus)

    children = [
      {DBus, [:session]},
      {Service, bus: :session, when_taken: :wait, notify: self()}
    ]

    opts = [strategy: :one_for_one, max_restarts: 1]
    start_supervised!(%{id: :application, start: {Supervisor, :start_link, [children, opts]}})
    assert_received {:dbus_name, @name, :queued}

    Process.exit(DBus.get_conn(:session), :kill)
    assert_receive {:dbus_name, @name, :queued}, 5_000
    {:ok, :released} = Bus.release_name(client.bus, @name)
    assert_receive {:dbus_name, @name, :acquired}, 5_000
    assert ping(client) == {:ok, "pong"}
  end

  describe "a service that stops" do
    test "gives its name to the program that waits for it", %{client: client} do
      start_supervised!({Service, bus: :session})
      assert Bus.request_name(client.bus, @name) == {:ok, :in_queue}

      :ok = stop_supervised(Service)
      assert Bus.request_name(client.bus, @name) == {:ok, :already_owner}
    end

    test "leaves a name that nobody owns", %{client: client} do
      start_supervised!({Service, bus: :session})
      assert ping(client) == {:ok, "pong"}
      :ok = stop_supervised(Service)

      assert {:error, {"org.freedesktop.DBus.Error.ServiceUnknown", _text}} = ping(client)
    end

    # Its name is already another's when the handler returns.
    test "answers the calls that it has received", %{client: client} do
      service = start_supervised!({Service, bus: :session}, restart: :temporary)
      {:ok, :in_queue} = Bus.request_name(client.bus, @name)

      opts = [interface: @interface, destination: @name]
      {:ok, held} = Connection.send(client.conn, Message.method_call(@path, "Hold", opts))
      assert_receive {:held, server}, 5_000
      {:ok, queued} = Connection.send(client.conn, Message.method_call(@path, "Ping", opts))
      # A round trip: the bus has passed the second call on.
      _owner = owner(client, @name)

      :ok = Connection.subscribe(client.conn)
      ref = Process.monitor(service)
      stopping = Task.async(fn -> GenServer.stop(service, :shutdown) end)
      assert next_name_signal(client) == {"NameAcquired", @name}
      # The second call, then the service that asks the server to finish.
      assert queued(server, 2) == :ok
      send(server, :release)

      conn = client.conn
      assert_receive {:dbus, ^conn, :method_return, ^held, reply}, 5_000
      assert Message.args(reply) == [true]
      assert_receive {:dbus, ^conn, :method_return, ^queued, reply}, 5_000
      assert Message.args(reply) == ["pong"]

      assert_receive {:DOWN, ^ref, _, _, :shutdown}, 5_000
      assert Task.await(stopping) == :ok
    end

    # `terminate/2` does not run: the connection keeps the name.
    test "by being killed finds its name again", %{client: client} do
      service = start_supervised!({Service, bus: :session})
      {:ok, :in_queue} = Bus.request_name(client.bus, @name)
      unique = owner(client, @name)

      ref = Process.monitor(service)
      Process.exit(service, :kill)
      assert_receive {:DOWN, ^ref, _, _, :killed}, 5_000
      started(service)

      assert ping(client) == {:ok, "pong"}
      assert owner(client, @name) == unique
    end
  end

  # The service under a supervisor of its own, as in an application.
  defp start_application(opts, child \\ [], supervisor \\ []) do
    children = [Supervisor.child_spec({Service, [bus: :session] ++ opts}, child)]
    args = [children, [strategy: :one_for_one] ++ supervisor]

    pid =
      start_supervised!(%{
        id: :application,
        start: {Supervisor, :start_link, args},
        restart: :temporary
      })

    [{Service, service, _type, _modules}] = Supervisor.which_children(pid)
    {pid, service}
  end

  # What the supervisor has in the place of a child that stopped, once it knows.
  defp next_child(supervisor, old) do
    case Supervisor.which_children(supervisor) do
      [{Service, ^old, _type, _modules}] -> next_child(supervisor, old)
      [{Service, child, _type, _modules}] -> child
    end
  end

  defp forged(member) do
    :dbus_signal.build("/org/freedesktop/DBus", @dbus, member, {[:string], [@name]},
      destination: Bus.unique_name(DBus.get_proxy(:session))
    )
  end

  defp forge(client, member) do
    {:ok, _serial} = Connection.send(client.conn, forged(member))
  end

  # What the client sent before has been handled by the service: its connection passes
  # messages on in order, and the reply of `Ping` came after.
  defp seen(client, service) do
    {:ok, "pong"} = ping(client, Bus.unique_name(DBus.get_proxy(:session)))
    _state = :sys.get_state(service)
  end

  defp unique(client), do: Bus.unique_name(client.bus)

  defp queue(client) do
    {:ok, names} =
      call(client, @dbus, "/org/freedesktop/DBus", @dbus, "ListQueuedOwners", "s", [@name])

    names
  end

  # Waits for a process that is busy to have received that many messages.
  defp queued(pid, count) do
    case Process.info(pid, :message_queue_len) do
      {:message_queue_len, ^count} -> :ok
      {:message_queue_len, _fewer} -> queued(pid, count)
      nil -> :dead
    end
  end

  # The supervisor of the test has the service back.
  defp started(old) do
    {:ok, supervisor} = ExUnit.fetch_test_supervisor()

    case List.keyfind(Supervisor.which_children(supervisor), Service, 0) do
      {Service, pid, _type, _modules} when is_pid(pid) and pid != old -> pid
      _not_yet -> started(old)
    end
  end

  defp ping(client, destination \\ @name) do
    call(client, destination, @path, @interface, "Ping")
  end

  defp owner(client, name) do
    {:ok, owner} =
      call(client, @dbus, "/org/freedesktop/DBus", @dbus, "GetNameOwner", "s", [name])

    owner
  end

  defp names_of(client, unique) do
    {:ok, names} = call(client, @dbus, "/org/freedesktop/DBus", @dbus, "ListNames")

    for name <- names, name == unique or owner(client, name) == unique, do: name
  end

  # The first signals of a connection are about its unique name.
  defp next_name_signal(%{conn: conn} = client) do
    assert_receive {:dbus, ^conn, :signal, _serial, message}, 5_000

    case Message.args(message) do
      [":" <> _unique] -> next_name_signal(client)
      [name] -> {Message.member(message), name}
    end
  end
end
