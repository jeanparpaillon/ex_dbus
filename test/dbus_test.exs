defmodule DBusTest do
  use ExUnit.Case, async: true

  # `:dbus` answers `:undefined` for a bus that is not started.
  test "a bus that is not started has no connection and no proxy" do
    address = "unix:path=/nonexistent/org.example.exdbus"

    assert DBus.get_conn(address) == nil
    assert DBus.get_proxy(address) == nil
  end

  test "the arguments of the child spec are those of start_link" do
    assert %{id: DBus, start: {DBus, :start_link, [:session]}} =
             Supervisor.child_spec({DBus, [:session]}, [])
  end

  test "an address that does not parse is an error" do
    assert {:error, _reason} = DBus.start_link("not an address")
  end
end
