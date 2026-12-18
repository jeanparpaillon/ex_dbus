defmodule DBus.BusTest do
  use DBus.BusCase

  alias DBus.Bus
  alias DBus.Connection

  @dbus "org.freedesktop.DBus"
  @dbus_path "/org/freedesktop/DBus"

  test "the entry point connects" do
    conn = DBus.get_conn(:session)
    bus = DBus.get_proxy(:session)

    assert is_pid(conn) and Process.alive?(conn)
    assert is_pid(bus) and Process.alive?(bus)
    assert {:ok, guid} = Connection.get_guid(conn)
    assert is_binary(guid)
  end

  test "stop/1 leaves no connection and no proxy" do
    ref = Process.monitor(DBus.get_conn(:session))
    # Through the supervisor of the test, which would start the bus again.
    :ok = stop_supervised(DBus)

    assert_receive {:DOWN, ^ref, :process, _pid, _reason}
    assert DBus.get_conn(:session) == nil
    assert DBus.get_proxy(:session) == nil

    {:ok, _sup} = DBus.start_link(:session)
    assert is_pid(DBus.get_conn(:session))
    assert DBus.stop(:session) == :ok
    assert DBus.get_conn(:session) == nil
  end

  # The four replies of `RequestName`, in the one order that provokes them with
  # no release in between.
  test "request_name tells the replies of the bus apart", %{client: client} do
    name = unique_name("Replies")
    bus = DBus.get_proxy(:session)

    assert Bus.request_name(bus, name, [:do_not_queue]) == {:ok, :primary_owner}
    assert Bus.request_name(bus, name, [:do_not_queue]) == {:ok, :already_owner}
    assert Bus.request_name(client.bus, name, [:do_not_queue]) == {:ok, :exists}
    assert Bus.request_name(client.bus, name) == {:ok, :in_queue}
  end

  test "a name the bus refuses is an error" do
    assert {:error, {"org.freedesktop.DBus.Error.InvalidArgs", _text}} =
             Bus.request_name(DBus.get_proxy(:session), "not a name")
  end

  # The path from the client, over the bus, to a process of this connection, and
  # back: what every later test of a served object stands on.
  test "a call reaches the process that exported its path, until it unexports it",
       %{client: client} do
    name = unique_name("Export")
    conn = DBus.get_conn(:session)
    test = self()

    # The test waits for the reply in `call/7`, so another process serves.
    server =
      start_supervised!(
        {Task,
         fn ->
           :ok = Connection.export(conn, "/org/example/exdbus")
           send(test, :exported)
           assert_receive {:dbus, ^conn, :method_call, _serial, call}, 5_000
           reply = :dbus_method_return.build(call, [:string], ["pong"])
           :ok = Connection.reply(conn, call, reply)
           :ok = Connection.unexport(conn, "/org/example/exdbus")
           send(test, :unexported)
         end}
      )

    assert_receive :exported
    assert {:error, {:already_exported, ^server}} = Connection.export(conn, "/org/example/exdbus")
    {:ok, :primary_owner} = Bus.request_name(DBus.get_proxy(:session), name)

    assert call(client, name, "/org/example/exdbus", "org.example.exdbus", "Frob") ==
             {:ok, "pong"}

    assert_receive :unexported

    assert {:error, {"org.freedesktop.DBus.Error.UnknownObject", _text}} =
             call(client, name, "/org/example/exdbus", "org.example.exdbus", "Frob")
  end

  # The rule is added, then taken back. The change of the second name must not
  # arrive, and is made before the third, whose rule is a new one.
  test "a match rule brings the signals it matches, until it is removed", %{client: client} do
    conn = DBus.get_conn(:session)
    bus = DBus.get_proxy(:session)
    :ok = Connection.subscribe(conn)

    [first, second, third] = for n <- ["One", "Two", "Three"], do: unique_name(n)

    assert Bus.add_match(bus, owner_changed(first)) == :ok
    {:ok, :primary_owner} = Bus.request_name(client.bus, first)
    assert next_owner_changed(conn) == first

    assert Bus.remove_match(bus, owner_changed(first)) == :ok
    release(client, first)
    {:ok, :primary_owner} = Bus.request_name(client.bus, second)

    assert Bus.add_match(bus, owner_changed(third)) == :ok
    {:ok, :primary_owner} = Bus.request_name(client.bus, third)
    assert next_owner_changed(conn) == third
  end

  defp owner_changed(name) do
    [type: :signal, sender: @dbus, member: "NameOwnerChanged", arg: {0, name}]
  end

  defp next_owner_changed(conn) do
    assert_receive {:dbus, ^conn, :signal, _serial, message}, 5_000

    case {DBus.Message.member(message), DBus.Message.body(message)} do
      {"NameOwnerChanged", {name, _old, _new}} -> name
      # `NameAcquired` is addressed to the connection, and needs no rule.
      _other -> next_owner_changed(conn)
    end
  end

  # 1 is `DBUS_RELEASE_NAME_REPLY_RELEASED`.
  defp release(client, name) do
    {:ok, 1} = call(client, @dbus, @dbus_path, @dbus, "ReleaseName", "s", [name])
  end

  defp unique_name(suffix) do
    "org.example.exdbus.p#{System.pid()}.#{suffix}"
  end
end
