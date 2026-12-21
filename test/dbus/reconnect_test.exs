defmodule DBus.ReconnectTest do
  use DBus.BusCase

  alias DBus.RemoteObject

  @timeout 5_000
  @name "org.example.exdbus.p#{System.pid()}.Reconnect"
  @path "/org/example/Hello"

  defmodule Service do
    use DBus.Service, name: "org.example.exdbus.p#{System.pid()}.Reconnect"
    object "/org/example/Hello", Hello.Server, greeting: "Hi"
  end

  # A supervisor that allows no restart: it ends with the first of its children that does.
  defp start_app(address, opts \\ []) do
    children = [
      {DBus, [address, [name: App, reconnect: true]]},
      {Service, [bus: App, notify: self()] ++ opts}
    ]

    start_supervised!(%{
      id: :app,
      type: :supervisor,
      restart: :temporary,
      start: {Supervisor, :start_link, [children, [strategy: :one_for_one, max_restarts: 0]]}
    })
  end

  defp service(app),
    do: app |> Supervisor.which_children() |> List.keyfind!(Service, 0) |> elem(1)

  describe "a bus that is restarted" do
    setup do
      socket = Path.join(System.tmp_dir!(), "exdbus-#{System.pid()}.sock")
      on_exit(fn -> File.rm(socket) end)
      address = "unix:path=#{socket}"
      {:ok, address: address, daemon: start_daemon(address)}
    end

    test "is found again by the service, and the supervisor sees no restart", context do
      app = start_app(context.address)
      before = Supervisor.which_children(app)
      assert_received {:dbus_name, @name, :acquired}
      {:ok, up} = DBus.watch(App)
      assert_receive {:dbus_up, ^up, first}, @timeout

      hello = RemoteObject.new(App, @name, @path)
      {:ok, greeted} = RemoteObject.subscribe(hello, Hello.Interface, "Greeted")

      stop_daemon(context.daemon)
      assert_receive {:DOWN, ^greeted, :process, _pid, _reason}, @timeout
      assert {DBus.get_conn(App), DBus.get_proxy(App)} == {nil, nil}
      assert Hello.Interface.say_hello(hello, "Ada") == {:error, {:connection_down, :noproc}}

      start_daemon(context.address)
      assert_receive {:dbus_up, ^up, second}, @timeout
      assert_receive {:dbus_name, @name, :acquired}, @timeout
      assert second != first
      assert Supervisor.which_children(app) == before

      # The process that gives the signals is there, and so is the one above the objects.
      {:ok, greeted} = RemoteObject.subscribe(hello, Hello.Interface, "Greeted")
      client = start_client(:other, context.address)
      other = RemoteObject.new(client.conn, @name, @path)
      assert Hello.Interface.say_hello(other, "Ada") == {:ok, "Hi Ada"}
      assert_receive {:dbus_signal, ^greeted, "Greeted", ["Ada"]}, @timeout

      {:ok, xml} =
        call(client, @name, "/org", "org.freedesktop.DBus.Introspectable", "Introspect")

      assert xml =~ ~s(<node name="example")
    end

    test "is waited for by a service that is started meanwhile", context do
      start_supervised!({DBus, [context.address, [name: App, reconnect: true]]})
      lose(context.daemon)

      service = start_supervised!({Service, bus: App, notify: self()})
      refute_received {:dbus_name, @name, _event}

      start_daemon(context.address)
      assert_receive {:dbus_name, @name, :acquired}, @timeout
      assert Process.alive?(service)
      hello = RemoteObject.new(App, @name, @path)
      assert Hello.Interface.say_hello(hello, "Ada") == {:ok, "Hi Ada"}
    end

    test "is waited for no more once it is stopped here", context do
      {:ok, _bus} = DBus.start_link(context.address, name: App, reconnect: true)
      Process.flag(:trap_exit, true)
      {:ok, service} = Service.start_link(bus: App)
      {:ok, up} = DBus.watch(App)
      lose(context.daemon)

      :ok = DBus.stop(App)
      assert_receive {:EXIT, ^service, {:connection_down, _reason}}, @timeout
      assert_receive {:DOWN, ^up, :process, _pid, _reason}, @timeout
      assert DBus.watch(App) == {:error, :no_reconnect}
      assert {:error, {:no_bus, App}} = Service.start_link(bus: App)
    end

    test "does not keep the service that waits from stopping", context do
      app = start_app(context.address)
      service = service(app)
      lose(context.daemon)

      ref = Process.monitor(service)
      :ok = stop_supervised(:app)
      assert_receive {:DOWN, ^ref, :process, ^service, :shutdown}, @timeout
    end
  end

  # The bus stays, and gives the name to the client, which is in the queue.
  describe "a name that another program took while there was no connection" do
    setup %{client: client} do
      app = start_supervised!({DBus, [:session, [name: App, reconnect: true]]})
      {:ok, app: app, client: client}
    end

    test "is waited for with `:wait`", %{client: client} do
      service = start_supervised!({Service, bus: App, when_taken: :wait, notify: self()})
      assert_received {:dbus_name, @name, :acquired}
      assert DBus.Bus.request_name(client.bus, @name) == {:ok, :in_queue}

      Process.exit(DBus.get_conn(App), :kill)
      assert_receive {:dbus_name, @name, :queued}, @timeout

      assert DBus.Bus.release_name(client.bus, @name) == {:ok, :released}
      assert_receive {:dbus_name, @name, event}, @timeout
      assert event == :acquired
      assert Process.alive?(service)
    end

    test "stops the service without it", %{client: client} do
      Process.flag(:trap_exit, true)
      {:ok, service} = Service.start_link(bus: App)
      assert DBus.Bus.request_name(client.bus, @name) == {:ok, :in_queue}

      Process.exit(DBus.get_conn(App), :kill)
      assert_receive {:EXIT, ^service, {:name_taken, @name}}, @timeout
    end
  end

  test "the first connection is not waited for" do
    Process.flag(:trap_exit, true)

    assert {:error, {:shutdown, {:failed_to_start_child, :dbus_connection, _reason}}} =
             DBus.start_link("unix:path=/nonexistent/bus", name: App, reconnect: true)

    assert DBus.watch(App) == {:error, :no_reconnect}
  end

  test "a bus without the option has nothing to watch" do
    assert DBus.watch(:session) == {:error, :no_reconnect}
  end

  # The bus is gone, and this instance knows it.
  defp lose(daemon) do
    ref = Process.monitor(DBus.get_conn(App))
    stop_daemon(daemon)
    assert_receive {:DOWN, ^ref, :process, _pid, _reason}, @timeout
  end

  # It listens once it has printed its address.
  defp start_daemon(address) do
    daemon = start_program("dbus-daemon --session --nofork --print-address --address=#{address}")
    assert_receive {^daemon, {:data, "unix:path=" <> _}}, @timeout
    daemon
  end

  defp stop_daemon(daemon) do
    {:os_pid, pid} = Port.info(daemon, :os_pid)
    {_, 0} = System.cmd("kill", ["#{pid}"])
    assert_receive {^daemon, {:exit_status, _status}}, @timeout
  end
end
