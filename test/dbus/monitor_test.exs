defmodule DBus.MonitorTest do
  use DBus.BusCase

  alias DBus.Connection
  alias DBus.Message
  alias DBus.RemoteObject

  @timeout 5_000
  @name "org.example.exdbus.p#{System.pid()}.Watched"
  @path "/org/example/Hello"
  @rule "type='method_call',interface='org.example.Hello'"

  defmodule Service do
    use DBus.Service, name: "org.example.exdbus.p#{System.pid()}.Watched"
    object "/org/example/Hello", Hello.Server, greeting: "Hi"
  end

  # The service is called by its well-known name, which takes the reply of any client: an
  # answer of the connection that watches would be taken for that of the service.
  setup %{client: client} do
    start_supervised!({Service, bus: :session})
    {:ok, hello: RemoteObject.new(client.conn, @name, @path)}
  end

  defp start_watcher(options \\ []) do
    start_supervised!({DBus, [:session, [name: Watcher, monitor: true] ++ options]})
    DBus.get_conn(Watcher)
  end

  defp say_hello(hello, names) do
    for name <- names, do: assert(Hello.Interface.say_hello(hello, name) == {:ok, "Hi #{name}"})
  end

  defp watched(conn) do
    assert_receive {:dbus, ^conn, :method_call, _serial, call}, @timeout
    {Message.member(call), Message.args(call)}
  end

  defp become_monitor(conn) do
    call =
      Message.method_call("/org/freedesktop/DBus", "BecomeMonitor",
        interface: "org.freedesktop.DBus.Monitoring",
        destination: "org.freedesktop.DBus",
        signature: "asu",
        args: [[@rule], 0]
      )

    {:ok, _none} = DBus.RPC.call(conn, call, @timeout)
  end

  test "a call is given to the process that subscribed, which answers it as little as the " <>
         "connection does",
       %{hello: hello} do
    conn = start_watcher()
    :ok = Connection.subscribe(conn)
    rule = [type: :method_call, interface: "org.example.Hello", eavesdrop: true]
    :ok = DBus.Bus.add_match(DBus.get_proxy(Watcher), rule)

    say_hello(hello, ["Ada", "Bob", "Cy"])

    assert for(_ <- 1..3, do: watched(conn)) ==
             [{"SayHello", ["Ada"]}, {"SayHello", ["Bob"]}, {"SayHello", ["Cy"]}]
  end

  # The bus closes a monitor that sends anything. A monitor has no name of its own there, so it is
  # seen to be there by what it goes on receiving.
  test "after BecomeMonitor, the connection is still there once it has seen a call",
       %{hello: hello} do
    conn = start_watcher()
    :ok = Connection.subscribe(conn)
    become_monitor(conn)

    for name <- ["Ada", "Bob", "Cy"] do
      say_hello(hello, [name])
      assert watched(conn) == {"SayHello", [name]}
    end

    assert DBus.get_conn(Watcher) == conn
  end

  test "nothing is served there, by a server or a service" do
    conn = start_watcher()
    Process.flag(:trap_exit, true)

    assert DBus.Server.start_link(Hello.Server, [], conn: conn, path: @path) ==
             {:error, :monitor}

    assert Service.start_link(bus: Watcher) == {:error, {:object, @path, :monitor}}
  end

  test "with reconnect, the next connection watches the bus too", %{hello: hello} do
    first = start_watcher(reconnect: true)
    {:ok, up} = DBus.watch(Watcher)
    assert_receive {:dbus_up, ^up, ^first}, @timeout

    Process.exit(first, :kill)
    assert_receive {:dbus_up, ^up, second}, @timeout
    assert second != first
    assert Connection.export(second, @path) == {:error, :monitor}

    :ok = Connection.subscribe(second)
    become_monitor(second)
    say_hello(hello, ["Ada"])
    assert watched(second) == {"SayHello", ["Ada"]}
  end

  # The paths above the objects are answered, as on any connection: there is a process for them.
  test "monitor: false is as no option", %{client: client} do
    start_supervised!({DBus, [:session, [name: Plain, monitor: false]]})
    conn = DBus.get_conn(Plain)

    assert {:error, {:already_exported, _tree}} = Connection.export(conn, "/", [:subtree])

    start_supervised!(
      Supervisor.child_spec({Service, bus: Plain, name: "#{@name}.Plain"}, id: :plain)
    )

    hello = RemoteObject.new(client.conn, "#{@name}.Plain", @path)
    say_hello(hello, ["Ada"])
  end
end
