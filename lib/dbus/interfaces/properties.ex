defmodule DBus.Interfaces.Properties do
  @moduledoc """
  The contract of `org.freedesktop.DBus.Properties`, by which a client reads and
  writes the properties of an object, and is told when they change.

  `DBus.Server` answers it for every object, from the properties of its contracts.
  No application declares it.

  The server sends `PropertiesChanged` after a `Set`, and when the application calls
  `DBus.Server.properties_changed/2`.
  """
  use DBus.Interface, name: "org.freedesktop.DBus.Properties"

  method "Get" do
    arg "interface_name", "s", :in
    arg "property_name", "s", :in
    arg "value", "v", :out
  end

  method "Set" do
    arg "interface_name", "s", :in
    arg "property_name", "s", :in
    arg "value", "v", :in
  end

  method "GetAll" do
    arg "interface_name", "s", :in
    arg "props", "a{sv}", :out
  end

  signal "PropertiesChanged" do
    arg "interface_name", "s"
    arg "changed_properties", "a{sv}"
    arg "invalidated_properties", "as"
  end
end
