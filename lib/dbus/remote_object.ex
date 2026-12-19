defmodule DBus.RemoteObject do
  @moduledoc """
  An object that another program serves, called through its contract.

      hello = DBus.RemoteObject.new(:session, "org.example.Hello", "/org/example/Hello")

      {:ok, ["Hi Ada"]} = DBus.RemoteObject.call(hello, Hello.Interface, "SayHello", ["Ada"])

  `Hello.Interface` is a `DBus.Interface`, and can be the module that the server uses.
  The types of the arguments are those that it declares, and the reply is checked
  against it.

  ## It is data

  A remote object is a struct, and no process: where the object is, and how long to wait
  for it. Nothing is sent before the first call, and nothing says that the object is
  there.

    * `bus` - the bus, as `DBus.start_link/2` was given it, or the pid of a connection;
    * `destination` - the name of the service, well-known or unique;
    * `path` - the path of the object;
    * `timeout` - how long a call waits for its reply, in milliseconds, or `:infinity`.

  With an address for `bus`, the connection is looked up at each call: the struct can be
  kept, and works again once a connection that was lost is back. It names no interface,
  since an object has several.

  Another object of the same service, or another timeout, is an update of it:

      DBus.RemoteObject.call(%{hello | timeout: 30_000}, Hello.Interface, "SayHello", ["Ada"])

  ## The process that calls

  A call is made in the process that calls, which waits for the reply. What it receives
  meanwhile stays in its mailbox.

  A handler of a `DBus.Server` can call another object, and its own answers nobody until
  the reply comes. If that matters, it makes the call in a task, and answers later with
  `DBus.Server.reply/2`. **An object that calls itself** waits for itself, until the
  timeout.

  ## Errors

  `{:error, reason}` is one of:

    * `%DBus.Error{}`, with the name and the text of the error that the service answered
      with, or the bus. `raise/1` takes it: in a handler, it passes the error on;
    * `:timeout` when no reply came in time. The method may have run all the same;
    * `{:connection_down, reason}` when the connection ended before the reply came, and
      the method may have run; or when there is none;
    * `{:bad_reply, signature}` when the reply has other types than the contract. The
      method ran;

  and, when nothing was sent:

    * `{:unknown_method, name}` for a method that the contract does not have;
    * `{:marshal, reason}` for arguments that do not fit the contract, or for a path that
      is none;
    * `{:invalid_destination, name}` for a destination that is not the name of a
      connection;
    * `{:unix_fd, name}` for a method that takes or returns a file descriptor. It is
      called with `DBus.RPC.call_message/3`.

  ## Variants

  The contract gives the type of an argument, and not of what a variant holds. That one is
  stated with a `dbus_variant` (`DBus.Message`). **A bare string in a variant is sent as an
  array of bytes**, which the service most often refuses:

      require DBus.Message
      options = %{"reason" => DBus.Message.dbus_variant(type: :string, value: "Downloading")}
  """
  alias DBus.{Connection, Interface, Message, RPC}
  alias DBus.Interface.Method

  require Logger
  require Message

  @default_timeout 5_000

  # "Introspection Data Format" of the specification.
  @no_reply {"org.freedesktop.DBus.Method.NoReply", "true"}

  @enforce_keys [:bus, :destination, :path]
  defstruct [:bus, :destination, :path, timeout: @default_timeout]

  @type t() :: %__MODULE__{
          bus: DBus.address() | pid(),
          destination: String.t(),
          path: String.t(),
          timeout: timeout()
        }

  @typedoc """
  Why a call has no result. The module documentation says when.
  """
  @type error() ::
          DBus.Error.t()
          | :timeout
          | {:connection_down, reason :: term()}
          | {:bad_reply, signature :: String.t()}
          | {:unknown_method, name :: String.t()}
          | {:marshal, reason :: term()}
          | {:invalid_destination, name :: term()}
          | {:unix_fd, name :: String.t()}

  @doc """
  The object at `path`, of the service that has the name `destination`.

  `bus` is what `DBus.start_link/2` was given, such as `:session`, or the pid of a
  connection.

  The option is `:timeout`, 5000 milliseconds by default.
  """
  @spec new(DBus.address() | pid(), destination :: String.t(), path :: String.t(), [
          {:timeout, timeout()}
        ]) :: t()
  def new(bus, destination, path, opts \\ []) do
    opts = Keyword.validate!(opts, timeout: @default_timeout)
    %__MODULE__{bus: bus, destination: destination, path: path, timeout: opts[:timeout]}
  end

  @doc """
  Calls a method of a contract, and waits for its reply.

  `args` has one element for each `:in` argument of the method, and `values` one for each
  `:out` argument: it is `[]` for a method that returns nothing.

      iex> DBus.RemoteObject.call(hello, Hello.Interface, "SayHello", ["Ada"])
      {:ok, ["Hi Ada"]}

  The module documentation lists the errors.

  A method that the contract annotates with `org.freedesktop.DBus.Method.NoReply`, and
  that returns nothing, is called without waiting: `{:ok, []}` says that the call was sent,
  and no error of the service is known.
  """
  @spec call(t(), interface :: module(), method :: String.t(), args :: [term()]) ::
          {:ok, values :: [term()]} | {:error, error()}
  def call(%__MODULE__{} = object, interface, method, args) when is_list(args) do
    with {:ok, method} <- fetch_method(interface, method),
         :ok <- check_destination(object.destination) do
      object
      |> connection()
      |> RPC.call_message(message(object, interface, method, args), object.timeout)
      |> result(method)
    end
  end

  defp fetch_method(interface, name) do
    case Interface.fetch_method(interface, name) do
      {:ok, method} -> if holds_fd?(method), do: {:error, {:unix_fd, name}}, else: {:ok, method}
      :error -> {:error, {:unknown_method, name}}
    end
  end

  # The letter means nothing else in a signature.
  defp holds_fd?(method), do: String.contains?(method.in_signature <> method.out_signature, "h")

  # The bus closes the connection that names another one wrongly. The contract checked the
  # two other names of a call, that of the interface and that of the method.
  defp check_destination(name) do
    if DBus.Bus.valid_name?(name), do: :ok, else: {:error, {:invalid_destination, name}}
  end

  @spec connection(t()) :: Connection.connection() | nil
  defp connection(%{bus: conn}) when is_pid(conn), do: conn
  defp connection(%{bus: address}), do: DBus.get_conn(address)

  defp message(object, interface, method, args) do
    Message.method_call(object.path, method.name,
      interface: interface.__dbus_interface__().name,
      destination: object.destination,
      signature: method.in_types,
      args: args,
      # A method that returns something is waited for, whatever its annotation says.
      no_reply_expected: method.out == [] and @no_reply in method.annotations
    )
  end

  defp result(:ok, _method), do: {:ok, []}

  defp result({:ok, reply}, %Method{out_signature: expected}) do
    close_fds(reply)

    case Message.signature(reply) do
      ^expected -> {:ok, Message.args(reply)}
      signature -> {:error, {:bad_reply, signature}}
    end
  end

  # An error of D-Bus is named by a string, and one of the call by an atom.
  defp result({:error, {name, text}}, _method) when is_binary(name) do
    {:error, %DBus.Error{name: name, message: text}}
  end

  defp result({:error, name}, _method) when is_binary(name) do
    {:error, %DBus.Error{name: name, message: name}}
  end

  defp result({:error, reason}, _method), do: {:error, reason}

  # The contract has no `h`, so nobody will look for them. A peer can attach some to any
  # reply, and a variant can hold one.
  defp close_fds(reply) do
    case Message.dbus_message(reply, :fds) do
      [] ->
        :ok

      fds ->
        Logger.warning("Closing #{length(fds)} file descriptor(s) of a reply")
        Enum.each(fds, &:dbus_fd.close/1)
    end
  end
end
