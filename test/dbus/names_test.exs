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
    end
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
