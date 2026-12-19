defmodule DBus.Interfaces.Bus do
  @moduledoc """
  The contract of `org.freedesktop.DBus`, the interface of the bus itself.

  `DBus.RemoteObject.bus/1` is the object that serves it:

      bus = DBus.RemoteObject.bus(:session)

      {:ok, names} = DBus.Interfaces.Bus.list_names(bus)
      {:ok, ":1.42"} = DBus.Interfaces.Bus.get_name_owner(bus, "org.example.Hello")

  It is for what is asked of the bus about the other programs: which names there are, who
  has one, and which user or process that is.

  `DBus.Bus` is for what a connection asks for itself. Use `DBus.Bus.request_name/3`,
  `DBus.Bus.release_name/2`, `DBus.Bus.add_match/2` and `DBus.Bus.remove_match/2` rather
  than the functions of the same names here: they return `:primary_owner` and not `1`, and
  write the match rule. `hello/1` is called by the library when it connects, and the bus
  refuses a second one.

  It has what the specification defines, in "Message Bus Messages". A bus may lack some of
  it, or have more.
  """
  use DBus.Interface, name: "org.freedesktop.DBus"

  property "Features", "as", :read, emits_changed: :const
  property "Interfaces", "as", :read, emits_changed: :const

  method "Hello" do
    arg "unique_name", "s", :out
  end

  method "RequestName" do
    arg "name", "s", :in
    arg "flags", "u", :in
    arg "reply", "u", :out
  end

  method "ReleaseName" do
    arg "name", "s", :in
    arg "reply", "u", :out
  end

  method "ListQueuedOwners" do
    arg "name", "s", :in
    arg "owners", "as", :out
  end

  method "ListNames" do
    arg "names", "as", :out
  end

  method "ListActivatableNames" do
    arg "names", "as", :out
  end

  method "NameHasOwner" do
    arg "name", "s", :in
    arg "has_owner", "b", :out
  end

  method "StartServiceByName" do
    arg "name", "s", :in
    arg "flags", "u", :in
    arg "reply", "u", :out
  end

  method "UpdateActivationEnvironment" do
    arg "environment", "a{ss}", :in
  end

  method "GetNameOwner" do
    arg "name", "s", :in
    arg "owner", "s", :out
  end

  method "GetConnectionUnixUser" do
    arg "bus_name", "s", :in
    arg "user_id", "u", :out
  end

  method "GetConnectionUnixProcessID" do
    arg "bus_name", "s", :in
    arg "process_id", "u", :out
  end

  method "GetConnectionCredentials" do
    arg "bus_name", "s", :in
    arg "credentials", "a{sv}", :out
  end

  method "GetAdtAuditSessionData" do
    arg "bus_name", "s", :in
    arg "data", "ay", :out
  end

  method "GetConnectionSELinuxSecurityContext" do
    arg "bus_name", "s", :in
    arg "context", "ay", :out
  end

  method "AddMatch" do
    arg "rule", "s", :in
  end

  method "RemoveMatch" do
    arg "rule", "s", :in
  end

  method "GetId" do
    arg "id", "s", :out
  end

  signal "NameOwnerChanged" do
    arg "name", "s"
    arg "old_owner", "s"
    arg "new_owner", "s"
  end

  signal "NameLost" do
    arg "name", "s"
  end

  signal "NameAcquired" do
    arg "name", "s"
  end

  signal "ActivatableServicesChanged"
end
