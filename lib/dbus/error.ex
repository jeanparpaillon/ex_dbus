# credo:disable-for-this-file Credo.Check.Consistency.ExceptionNames
defmodule DBus.Error do
  @moduledoc """
  An error that a D-Bus method replies with: a name, and a text for a person.

  Raised in `c:DBus.Server.handle_method/4`, it is the reply to the call:

      raise DBus.Error, name: "org.example.Hello.Error.TooLong", message: "One name at a time"

  An application that raises the same one in several places gives it a module:

      defmodule Hello.TooLong do
        use DBus.Error, name: "org.example.Hello.Error.TooLong"
      end

      raise Hello.TooLong, message: "One name at a time"

  Without a `message`, the text is the name of the error.

  ## Names

  A name is formed like that of an interface: two elements or more, separated by
  dots, each made of letters, digits and underscores and not starting with a
  digit. Any other raises `ArgumentError`: a bus closes the connection that sends
  one, and every object of the application goes with it.

  This library has the names of the reference implementation that a handler
  commonly needs: `DBus.Error.Failed`, `DBus.Error.InvalidArgs`,
  `DBus.Error.NotSupported`, `DBus.Error.AccessDenied` and
  `DBus.Error.InteractiveAuthorizationRequired`.
  """
  defexception [:name, :message]

  @type t() :: %__MODULE__{name: String.t(), message: String.t()}

  # "Bus names, interface names, and error names" in the specification.
  @max_length 255

  @impl true
  def exception(opts) do
    name = opts |> Keyword.fetch!(:name) |> check_name!()
    %__MODULE__{name: name, message: Keyword.get(opts, :message, name)}
  end

  @doc false
  defmacro __using__(opts) do
    quote bind_quoted: [opts: opts] do
      @dbus_error_name DBus.Error.check_name!(opts[:name])

      defexception name: @dbus_error_name, message: @dbus_error_name

      @doc false
      def __dbus_error__, do: @dbus_error_name
    end
  end

  @doc false
  # The name and the text of the reply an exception stands for, or `:error` for
  # an exception that is no D-Bus error.
  @spec fetch(Exception.t()) :: {:ok, name :: String.t(), text :: String.t()} | :error
  def fetch(%__MODULE__{name: name, message: message}) do
    # `exception/1` checked the name, unless the struct was written by hand.
    if valid_name?(name), do: {:ok, name, message}, else: :error
  end

  def fetch(%module{} = exception) do
    if function_exported?(module, :__dbus_error__, 0) do
      {:ok, module.__dbus_error__(), exception.message}
    else
      :error
    end
  end

  @doc false
  @spec check_name!(term()) :: String.t()
  def check_name!(name) do
    if valid_name?(name) do
      name
    else
      raise ArgumentError,
            "a D-Bus error needs a name such as \"org.example.Error.TooLong\", " <>
              "got: #{inspect(name)}"
    end
  end

  @doc false
  @spec valid_name?(term()) :: boolean()
  def valid_name?(name) when is_binary(name) and byte_size(name) <= @max_length do
    name =~ ~r/\A[A-Za-z_][A-Za-z0-9_]*(\.[A-Za-z_][A-Za-z0-9_]*)+\z/
  end

  def valid_name?(_name), do: false
end

defmodule DBus.Error.Failed do
  @moduledoc """
  `org.freedesktop.DBus.Error.Failed`: the call failed, for a reason that has no
  name of its own.
  """
  use DBus.Error, name: "org.freedesktop.DBus.Error.Failed"
end

defmodule DBus.Error.InvalidArgs do
  @moduledoc """
  `org.freedesktop.DBus.Error.InvalidArgs`: the arguments are of the right types,
  which the library checks, and their values are not acceptable.
  """
  use DBus.Error, name: "org.freedesktop.DBus.Error.InvalidArgs"
end

defmodule DBus.Error.NotSupported do
  @moduledoc """
  `org.freedesktop.DBus.Error.NotSupported`: the object cannot do this.
  """
  use DBus.Error, name: "org.freedesktop.DBus.Error.NotSupported"
end

defmodule DBus.Error.AccessDenied do
  @moduledoc """
  `org.freedesktop.DBus.Error.AccessDenied`: the caller is not allowed to do this.
  """
  use DBus.Error, name: "org.freedesktop.DBus.Error.AccessDenied"
end

defmodule DBus.Error.InteractiveAuthorizationRequired do
  @moduledoc """
  `org.freedesktop.DBus.Error.InteractiveAuthorizationRequired`: the caller would
  be allowed to do this once the user is asked, through polkit or the like, and the
  call does not allow the service to ask.

  A call allows it with the flag `ALLOW_INTERACTIVE_AUTHORIZATION` ("Message
  Format" in the specification). Raise this error for a call without the flag,
  when asking the user would allow the operation: the caller then knows that it
  can try again with the flag, where `DBus.Error.AccessDenied` tells it that it
  cannot.
  """
  use DBus.Error, name: "org.freedesktop.DBus.Error.InteractiveAuthorizationRequired"
end
