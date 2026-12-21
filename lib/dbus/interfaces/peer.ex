defmodule DBus.Interfaces.Peer do
  @moduledoc """
  The contract of `org.freedesktop.DBus.Peer`, which is about the program at the
  other end of a connection, and not about any of its objects.

  The connection answers it, on every path: no server sees a call to it.
  """
  use DBus.Interface, name: "org.freedesktop.DBus.Peer"

  method "Ping"

  method "GetMachineId" do
    arg "machine_uuid", "s", :out
  end
end
