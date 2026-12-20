defmodule DBus.InstancesTest do
  use DBus.BusCase

  alias DBus.RemoteObject

  @timeout 5_000
  @prefix "org.example.exdbus.p#{System.pid()}.Instances"
  @path "/org/example/Hello"

  defmodule Service do
    use DBus.Service
    object "/org/example/Hello", Hello.Server, greeting: "Hi"
  end

  # Two applications that know nothing of each other, next to the instance without a name that
  # `DBus.BusCase` starts. Each has its supervisor, and the same service under a name of its own.
  setup do
    for {app, name} <- [{AppA, "A"}, {AppB, "B"}], do: start_app(app, "#{@prefix}.#{name}")
    start_supervised!({Service, bus: :session, name: "#{@prefix}.Session"})
    :ok
  end

  test "each has a connection of its own, with its name and its objects", %{client: client} do
    instances = [session: "Session"] ++ [{AppA, "A"}, {AppB, "B"}]

    owners =
      for {instance, name} <- instances do
        hello = RemoteObject.new(client.conn, "#{@prefix}.#{name}", @path)
        assert Hello.Interface.say_hello(hello, "Ada") == {:ok, "Hi Ada"}

        unique = DBus.Bus.unique_name(DBus.get_proxy(instance))
        bus = RemoteObject.bus(instance)
        assert DBus.Interfaces.Bus.get_name_owner(bus, "#{@prefix}.#{name}") == {:ok, unique}
        unique
      end

    assert owners == Enum.uniq(owners)
  end

  test "one that stops leaves the others as they were, and can be started again" do
    kept = for instance <- [:session, AppB], do: processes(instance)

    :ok = stop_supervised(AppA)
    assert processes(AppA) == {nil, nil}
    assert kept == for(instance <- [:session, AppB], do: processes(instance))

    for {instance, name} <- [{:session, "Session"}, {AppB, "B"}] do
      hello = RemoteObject.new(instance, "#{@prefix}.#{name}", @path)
      assert Hello.Interface.say_hello(hello, "Ada") == {:ok, "Hi Ada"}
    end

    start_app(AppA, "#{@prefix}.A")
    hello = RemoteObject.new(AppB, "#{@prefix}.A", @path)
    assert Hello.Interface.say_hello(hello, "Ada") == {:ok, "Hi Ada"}
  end

  # Both subscribe to the same signal of the same object, so that they need the same rule. What
  # the first leaves with is its own.
  test "the signals of one still arrive after the other has stopped" do
    [a, b] =
      for instance <- [AppA, AppB] do
        hello = RemoteObject.new(instance, "#{@prefix}.Session", @path)
        {:ok, ref} = RemoteObject.subscribe(hello, Hello.Interface, "Greeted")
        {hello, ref}
      end

    {hello, ref_b} = b
    {_hello, ref_a} = a
    assert {:ok, _text} = Hello.Interface.say_hello(hello, "Ada")
    assert_receive {:dbus_signal, ^ref_a, "Greeted", ["Ada"]}, @timeout
    assert_receive {:dbus_signal, ^ref_b, "Greeted", ["Ada"]}, @timeout

    :ok = stop_supervised(AppA)
    assert_receive {:DOWN, ^ref_a, :process, _pid, _reason}, @timeout

    assert {:ok, _text} = Hello.Interface.say_hello(hello, "Grace")
    assert_receive {:dbus_signal, ^ref_b, "Greeted", ["Grace"]}, @timeout
  end

  test "a connection that is lost comes back under its name, and is not that of another" do
    kept = processes(AppB)
    {lost, _proxy} = processes(AppA)
    hello = RemoteObject.new(AppA, "#{@prefix}.B", @path)
    assert {:ok, _text} = Hello.Interface.say_hello(hello, "Ada")

    ref = Process.monitor(lost)
    Process.exit(lost, :kill)
    assert_receive {:DOWN, ^ref, :process, ^lost, :killed}, @timeout

    # It waits for the supervisor, which is at it.
    assert DBus.get_conn(AppA) not in [nil, lost]
    assert {:ok, _text} = Hello.Interface.say_hello(hello, "Ada")
    assert {:ok, _ref} = RemoteObject.subscribe(hello, Hello.Interface, "Greeted")
    assert processes(AppB) == kept
  end

  test "a name is started once" do
    {conn, _proxy} = processes(AppA)
    assert {:error, {:already_started, _pid}} = DBus.start_link(:session, name: AppA)
    assert {:error, {:already_started, _pid}} = DBus.start_link(:session, name: nil)
    assert DBus.get_conn(AppA) == conn
  end

  test "one supervisor can have several" do
    children = for name <- [AppC, AppD], do: {DBus, [:session, [name: name]]}

    start_supervised!(%{
      id: :both,
      type: :supervisor,
      start: {Supervisor, :start_link, [children, [strategy: :one_for_one]]}
    })

    assert DBus.get_conn(AppC) != DBus.get_conn(AppD)
  end

  defp start_app(app, name) do
    children = [{DBus, [:session, [name: app]]}, {Service, bus: app, name: name}]

    start_supervised!(%{
      id: app,
      type: :supervisor,
      start: {Supervisor, :start_link, [children, [strategy: :rest_for_one]]}
    })
  end

  defp processes(instance), do: {DBus.get_conn(instance), DBus.get_proxy(instance)}
end
