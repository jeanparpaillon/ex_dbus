defmodule DBus.ServiceTest do
  use DBus.BusCase

  alias DBus.Connection
  alias DBus.Message

  defmodule Probe.Interface do
    use DBus.Interface, name: "org.example.exdbus.Probe"

    method "Count" do
      arg "count", "u", :out
    end

    method "Raise"

    method "Hold" do
      arg "released", "b", :out
    end
  end

  # The process of the test is registered under the name of its module. A server
  # tells it when it starts.
  defmodule Probe do
    use DBus.Server, interfaces: [Probe.Interface]

    @impl true
    def init({:stop, reason}), do: {:stop, reason}

    def init(id) do
      send(DBus.ServiceTest, {:started, id, self()})
      {:ok, 0}
    end

    @impl true
    def handle_method("Count", [], _call, count), do: {:reply, [count + 1], count + 1}
    def handle_method("Raise", [], _call, _count), do: raise("out of paper")

    def handle_method("Hold", [], _call, count) do
      send(DBus.ServiceTest, {:held, self()})

      receive do
        :release -> {:reply, [true], count}
      end
    end

    @impl true
    def handle_info({:stop, reason}, count), do: {:stop, reason, count}
  end

  @name "org.example.exdbus.p#{System.pid()}.Service"
  @hello_path "/org/example/exdbus/Hello"
  @a "/org/example/exdbus/A"
  @b "/org/example/exdbus/B"
  @hello "org.example.Hello"
  @probe "org.example.exdbus.Probe"
  @dbus "org.freedesktop.DBus"

  defmodule Service do
    use DBus.Service, name: "org.example.exdbus.p#{System.pid()}.Service"

    @a "/org/example/exdbus/A"

    object "/org/example/exdbus/Hello", Hello.Server, greeting: "Hi"
    object @a, Probe, :a
    object "/org/example/exdbus/B", Probe, :b
  end

  defmodule Broken do
    use DBus.Service, name: "org.example.exdbus.p#{System.pid()}.Broken"

    object "/org/example/exdbus/Hello", Hello.Server
    object "/org/example/exdbus/A", Probe, {:stop, :out_of_paper}
  end

  defmodule BadName do
    use DBus.Service, name: "not a name"

    object "/org/example/exdbus/Hello", Hello.Server
  end

  # Its argument is not the same when it is compiled and when it starts.
  defmodule Late do
    use DBus.Service, name: "org.example.exdbus.p#{System.pid()}.Late"

    object "/org/example/exdbus/Hello", Hello.Server,
      greeting: Application.get_env(:ex_dbus, :test_greeting, "compiled")
  end

  setup do
    Process.register(self(), __MODULE__)
    :ok
  end

  describe "once the service is started" do
    setup do
      {:ok, service: start_supervised!({Service, bus: :session})}
    end

    @tag :dbus_send
    test "dbus-send gets the reply of a method" do
      args = ["--session", "--print-reply", "--reply-timeout=5000", "--dest=#{@name}"]

      {output, status} =
        System.cmd("dbus-send", args ++ [@hello_path, "#{@hello}.SayHello", "string:Ada"],
          stderr_to_stdout: true
        )

      assert {status, output =~ ~s(string "Hi Ada")} == {0, true}, output
    end

    test "unknown methods and paths get their error, and the next call is answered",
         %{client: client} do
      assert {:error, {"org.freedesktop.DBus.Error.UnknownMethod", _text}} =
               call(client, @name, @hello_path, @hello, "SayBye")

      assert {:error, {"org.freedesktop.DBus.Error.UnknownObject", _text}} =
               call(client, @name, "/org/example/exdbus/Nowhere", @hello, "SayHello", "s", ["Ada"])

      assert say_hello(client) == {:ok, "Hi Ada"}
    end

    test "a handler that raises gives Failed, and the service still owns its name",
         %{client: client} do
      owner = owner(client)

      assert call(client, @name, @a, @probe, "Raise") ==
               {:error, {"org.freedesktop.DBus.Error.Failed", "The method call failed."}}

      assert call(client, @name, @a, @probe, "Count") == {:ok, 1}
      assert owner(client) == owner
    end

    test "a handler that takes its time does not delay the other objects", %{client: client} do
      opts = [interface: @probe, destination: @name]
      {:ok, serial} = Connection.send(client.conn, Message.method_call(@a, "Hold", opts))
      assert_receive {:held, server}, 5_000

      assert call(client, @name, @b, @probe, "Count") == {:ok, 1}

      send(server, :release)
      conn = client.conn
      assert_receive {:dbus, ^conn, :method_return, ^serial, reply}, 5_000
      assert Message.args(reply) == [true]
    end

    # The first change of owner that the client hears of is the end of the
    # connection, which comes last.
    test "a server that is killed answers again, and the name does not change owner",
         %{client: client} do
      owner = owner(client)
      watch_owner(client)
      assert call(client, @name, @a, @probe, "Count") == {:ok, 1}
      assert call(client, @name, @b, @probe, "Count") == {:ok, 1}

      assert_receive {:started, :a, server}, 5_000
      Process.exit(server, :kill)
      started(:a)

      # A new state, for this one only.
      assert call(client, @name, @a, @probe, "Count") == {:ok, 1}
      assert call(client, @name, @b, @probe, "Count") == {:ok, 2}

      :ok = stop_supervised(Service)
      :ok = stop_supervised(DBus)
      assert next_owner_change(client) == {owner, ""}
    end

    test "a server that stops on purpose is not started again", %{client: client} do
      assert_receive {:started, :a, server}, 5_000
      ref = Process.monitor(server)
      send(server, {:stop, :normal})
      assert_receive {:DOWN, ^ref, _, _, :normal}, 5_000

      # A server that would be back is ahead of this one, killed after it.
      assert_receive {:started, :b, other}, 5_000
      Process.exit(other, :kill)
      started(:b)

      refute_received {:started, :a, _server}

      assert {:error, {"org.freedesktop.DBus.Error.UnknownObject", _text}} =
               call(client, @name, @a, @probe, "Count")

      assert say_hello(client) == {:ok, "Hi Ada"}
    end

    # The connection stays, and answers to its unique name.
    test "the objects go with the service, which can be started again", %{client: client} do
      unique = owner(client)
      :ok = stop_supervised(Service)

      assert {:error, {"org.freedesktop.DBus.Error.ServiceUnknown", _text}} = say_hello(client)

      assert {:error, {"org.freedesktop.DBus.Error.UnknownObject", _text}} =
               call(client, unique, @hello_path, @hello, "SayHello", "s", ["Ada"])

      start_supervised!({Service, bus: :session})
      assert say_hello(client) == {:ok, "Hi Ada"}
    end
  end

  test "servers that crash too often stop the service" do
    service = start_supervised!({Service, bus: :session}, restart: :temporary)
    ref = Process.monitor(service)

    for _crash <- 1..3 do
      assert_receive {:started, :a, server}, 5_000
      :sys.get_state(server)
      Process.exit(server, :kill)
    end

    Process.exit(started(:a), :kill)
    assert_receive {:DOWN, ^ref, _, _, {:servers_down, :shutdown}}, 5_000
  end

  # As in an application, but for a supervisor that allows a single restart: the
  # service must come back at its first attempt. The name is requested last, so
  # its new owner is the sign that everything is back.
  test "a connection that is lost comes back with the objects and the name", %{client: client} do
    :ok = stop_supervised(DBus)
    watch_owner(client)

    children = [{DBus, [:session]}, {Service, bus: :session}]
    opts = [strategy: :one_for_one, max_restarts: 1]

    supervisor =
      start_supervised!(%{
        id: :application,
        start: {Supervisor, :start_link, [children, opts]},
        restart: :temporary
      })

    assert {"", first} = next_owner_change(client)
    Process.exit(DBus.get_conn(:session), :kill)
    assert next_owner_change(client) == {first, ""}
    assert {"", second} = next_owner_change(client)
    assert second != first

    assert say_hello(client) == {:ok, "Hi Ada"}
    assert call(client, @name, @a, @probe, "Count") == {:ok, 1}
    assert Process.alive?(supervisor)
  end

  describe "a service does not start" do
    setup do
      Process.flag(:trap_exit, true)
      :ok
    end

    # The objects were served before the name was asked for. The connection has
    # no name left to call them by but its unique one.
    test "when its name is taken, and serves nothing", %{client: client} do
      {:ok, :primary_owner} = DBus.Bus.request_name(client.bus, @name)
      unique = unique_name(client)

      assert Service.start_link(bus: :session) == {:error, {:name_taken, @name}}
      assert_received {:started, :a, server}
      refute Process.alive?(server)

      assert {:error, {"org.freedesktop.DBus.Error.UnknownObject", _text}} =
               call(client, unique, @hello_path, @hello, "SayHello", "s", ["Ada"])
    end

    test "when the bus refuses its name" do
      assert {:error, {:name, "not a name", {"org.freedesktop.DBus.Error.InvalidArgs", _text}}} =
               BadName.start_link(bus: :session)
    end

    # The object that is written before the one that fails is not served either.
    test "when one of its servers does not", %{client: client} do
      unique = unique_name(client)

      assert Broken.start_link(bus: :session) == {:error, {:object, @a, :out_of_paper}}

      assert {:error, {"org.freedesktop.DBus.Error.UnknownObject", _text}} =
               call(client, unique, @hello_path, @hello, "SayHello", "s", ["Ada"])
    end

    test "when the bus is not started" do
      :ok = stop_supervised(DBus)
      assert Service.start_link(bus: :session) == {:error, {:no_bus, :session}}
    end

    test "without a bus" do
      assert_raise KeyError, fn -> Service.start_link([]) end
    end
  end

  test "the argument of a server is evaluated when the service starts", %{client: client} do
    Application.put_env(:ex_dbus, :test_greeting, "started")
    on_exit(fn -> Application.delete_env(:ex_dbus, :test_greeting) end)
    start_supervised!({Late, bus: :session})

    assert call(client, Late.__dbus_options__()[:name], @hello_path, @hello, "SayHello", "s", [
             "Ada"
           ]) ==
             {:ok, "started Ada"}
  end

  # When a server says that it starts, its path is not exported yet.
  defp started(id) do
    assert_receive {:started, ^id, server}, 5_000
    _state = :sys.get_state(server)
    server
  end

  defp say_hello(client) do
    call(client, @name, @hello_path, @hello, "SayHello", "s", ["Ada"])
  end

  defp owner(client, name \\ @name) do
    {:ok, owner} =
      call(client, @dbus, "/org/freedesktop/DBus", @dbus, "GetNameOwner", "s", [name])

    owner
  end

  # The unique name of the connection under test, by a name that only serves to
  # ask for it.
  defp unique_name(client) do
    name = @name <> ".Unique"
    {:ok, :primary_owner} = DBus.Bus.request_name(DBus.get_proxy(:session), name)
    owner(client, name)
  end

  defp watch_owner(client) do
    :ok = Connection.subscribe(client.conn)
    rule = [type: :signal, sender: @dbus, member: "NameOwnerChanged", arg: {0, @name}]
    :ok = DBus.Bus.add_match(client.bus, rule)
  end

  defp next_owner_change(%{conn: conn} = client) do
    assert_receive {:dbus, ^conn, :signal, _serial, message}, 5_000

    case {Message.member(message), Message.args(message)} do
      {"NameOwnerChanged", [@name, old, new]} -> {old, new}
      _other -> next_owner_change(client)
    end
  end
end
