defmodule DBus.Interfaces.Introspectable do
  @moduledoc """
  The contract of `org.freedesktop.DBus.Introspectable`, by which an object
  describes itself: its interfaces, and the objects below it.

  `DBus.Server` answers it for every object. No application declares it.
  """
  use DBus.Interface, name: "org.freedesktop.DBus.Introspectable"

  method "Introspect" do
    arg "xml_data", "s", :out
  end
end
