defmodule DBus.Call do
  @moduledoc """
  A method call, as `c:DBus.Server.handle_method/4`, `c:DBus.Server.handle_get/3` and
  `c:DBus.Server.handle_set/4` get it.

    * `sender` - the unique name of the caller, such as `":1.42"`. The bus writes
      it, so a caller cannot claim another one. It is `nil` only on a connection
      that has no bus;
    * `path` - the object path the call is made to;
    * `interface` - the interface of the method. A call may name none: this is
      then the one it was resolved to. For a property, it is the interface of the
      property, and not `org.freedesktop.DBus.Properties`;
    * `member` - the name of the method: for a property, `"Get"`, `"GetAll"` or `"Set"`;
    * `message` - the call as it was delivered, to read with `DBus.Message`.
  """
  alias DBus.Interface.Method
  alias DBus.Message

  # `conn` and `method` are for the library: they are what it takes to send a
  # reply typed by the contract, from any process that has the call.
  @enforce_keys [:path, :interface, :member, :message, :method]
  defstruct [:sender, :path, :interface, :member, :message, :conn, :method]

  @type t() :: %__MODULE__{
          sender: String.t() | nil,
          path: String.t(),
          interface: String.t(),
          member: String.t(),
          message: Message.t(),
          conn: DBus.Connection.connection() | nil,
          method: Method.t()
        }
end
