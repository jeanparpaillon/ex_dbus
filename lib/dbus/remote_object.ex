defmodule DBus.RemoteObject do
  @moduledoc """
  An object that another program serves, called through its contract.

      hello = DBus.RemoteObject.new(:session, "org.example.Hello", "/org/example/Hello")

      {:ok, "Hi Ada"} = Hello.Interface.say_hello(hello, "Ada")

      {:ok, "Hi"} = Hello.Interface.greeting(hello)
      :ok = Hello.Interface.set_greeting(hello, "Hey")

  `Hello.Interface` is a `DBus.Interface`, and can be the module that the server uses. It
  has these functions from its declarations. `call/4`, `get/3` and `set/4` are what they
  stand on, and take the name of a member.

  The types of the arguments and of the properties are those that it declares, and what
  the service answers is checked against it.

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

      Hello.Interface.say_hello(%{hello | timeout: 30_000}, "Ada")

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
    * `{:bad_reply, signature}` when the reply, or the value of a property, has other
      types than the contract. The method ran;
    * `{:bad_fd_index, index}` when the reply says that it has a file descriptor, and it
      does not come with it. The method ran;

  and, when nothing was sent:

    * `{:unknown_method, name}` or `{:unknown_property, name}` for a member that the
      contract does not have;
    * `{:marshal, reason}` for arguments or a value that do not fit the contract, or for a
      path that is none;
    * `{:invalid_destination, name}` for a destination that is not the name of a
      connection;
    * `{:unix_fd, :ebadf}` for a file descriptor that is not open, and
      `{:unix_fd, :unix_fd_not_negotiated}` for any on a bus that carries none, as one that
      is reached over TCP.

  ## File descriptors

  The value of an `h` is the file descriptor, in the arguments and in what is returned, also
  inside of an array, a structure or a dictionary.

    * One that is given to a call **stays the caller's**, which can use and close it as soon
      as the call returns. The service gets a copy.
    * One that a call returns **is the caller's, which closes it** with `:dbus_fd.close/1`.
      Nothing else does, not even the end of the process: it is a number, and the file is
      open until the VM stops.

  With `Login.Interface` for the contract of `org.freedesktop.login1.Manager`:

      {:ok, lock} = Login.Interface.inhibit(login, "sleep", "Backup", "Copying", "delay")

      try do
        copy_the_files()
      after
        :dbus_fd.close(lock)
      end

  A call that fails leaves none open, whatever came with its reply. Those that no `h` of the
  contract stands for are closed, one inside of a variant included.

  ## Variants

  The contract gives the type of an argument, and not of what a variant holds. A bare string
  there is sent as a string. The type of anything else is stated with a `dbus_variant`
  (`DBus.Message`): a bare `30` would be sent as a `uint16`, which a service that expects a
  `uint32` most often refuses.

      require DBus.Message
      timeout = DBus.Message.dbus_variant(type: :uint32, value: 30)
      tags = DBus.Message.dbus_variant(type: {:array, :string}, value: ["a", "b"])
      options = %{"reason" => "Downloading", "timeout" => timeout, "tags" => tags}

  A list or a map without its type is refused, with `{:error, {:marshal, reason}}`. Bytes are a
  binary too, and need their type, `{:array, :byte}`. Without it they are sent as a string, or
  refused when they are not a valid one.
  """
  alias DBus.{Connection, Descriptors, Interface, Message, RPC}
  alias DBus.Interface.{Method, Property}
  alias DBus.Interfaces.Properties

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
          | {:unknown_property, name :: String.t()}
          | {:marshal, reason :: term()}
          | {:invalid_destination, name :: term()}
          | {:unix_fd, reason :: atom()}
          | {:bad_fd_index, index :: non_neg_integer()}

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
  The bus itself, which `DBus.Interfaces.Bus` is the contract of.

      iex> DBus.Interfaces.Bus.name_has_owner(DBus.RemoteObject.bus(:session), "org.example.Hello")
      {:ok, true}
  """
  @spec bus(DBus.address() | pid()) :: t()
  def bus(bus), do: new(bus, "org.freedesktop.DBus", "/org/freedesktop/DBus")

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
    with {:ok, values, _reply} <- request(object, interface, method, args), do: {:ok, values}
  end

  @doc """
  Reads a property of a contract.

      iex> DBus.RemoteObject.get(hello, Hello.Interface, "Greeting")
      {:ok, "Hi"}

  The module documentation lists the errors. The contract says who can read and write a
  property, and it is the service that refuses.
  """
  @spec get(t(), interface :: module(), property :: String.t()) ::
          {:ok, value :: term()} | {:error, error()}
  def get(%__MODULE__{} = object, interface, name) do
    with {:ok, property} <- fetch_property(interface, name),
         {:ok, [value], reply} <-
           request(object, Properties, "Get", [interface_name(interface), name]) do
      [typed] = Message.typed_args(reply)

      with :ok <- check_type(typed, property), do: {:ok, value}
    end
  end

  @doc """
  Writes a property of a contract.

      iex> DBus.RemoteObject.set(hello, Hello.Interface, "Greeting", "Hey")
      :ok

  `value` is the bare value: its type is that of the contract. The errors are those of
  `get/3`.
  """
  @spec set(t(), interface :: module(), property :: String.t(), value :: term()) ::
          :ok | {:error, error()}
  def set(%__MODULE__{} = object, interface, name, value) do
    with {:ok, %Property{dbus_type: type}} <- fetch_property(interface, name),
         variant = Message.dbus_variant(type: type, value: value),
         {:ok, [], _reply} <-
           request(object, Properties, "Set", [interface_name(interface), name, variant]) do
      :ok
    end
  end

  @doc """
  Reads all the properties of a contract, as a map of their names and values.

      iex> DBus.RemoteObject.get_all(hello, Hello.Interface)
      {:ok, %{"Greeting" => "Hi"}}

  A property is not there when the service does not give it, when the contract does not
  have it, as that of a newer service, or when its value has another type than the
  contract: `get/3` says which.
  """
  @spec get_all(t(), interface :: module()) ::
          {:ok, %{String.t() => term()}} | {:error, error()}
  def get_all(%__MODULE__{} = object, interface) do
    with {:ok, [values], reply} <-
           request(object, Properties, "GetAll", [interface_name(interface)]) do
      [typed] = Message.typed_args(reply)

      {:ok, Map.filter(values, fn {name, _value} -> declared?(interface, name, typed[name]) end)}
    end
  end

  defp fetch_property(interface, name) do
    with :error <- Interface.fetch_property(interface, name) do
      {:error, {:unknown_property, name}}
    end
  end

  defp declared?(interface, name, typed) do
    case Interface.fetch_property(interface, name) do
      {:ok, property} -> check_type(typed, property) == :ok
      :error -> false
    end
  end

  # The value of a property comes in a variant, which says its type.
  defp check_type(Message.dbus_variant(type: type), %Property{dbus_type: type}), do: :ok

  defp check_type(Message.dbus_variant(type: type), _property) do
    {:error, {:bad_reply, Message.write_types([type])}}
  end

  defp interface_name(interface), do: interface.__dbus_interface__().name

  # Returns the values, whose types are those of the contract, and the reply, or `:sent` when
  # there is none.
  defp request(object, interface, method, args) do
    with {:ok, method} <- fetch_method(interface, method),
         :ok <- check_destination(object.destination) do
      object
      |> connection()
      |> RPC.call_message(message(object, interface, method, args), object.timeout)
      |> result(method)
    end
  end

  defp fetch_method(interface, name) do
    with :error <- Interface.fetch_method(interface, name) do
      {:error, {:unknown_method, name}}
    end
  end

  # The bus closes the connection that names another one wrongly. The contract checked the
  # two other names of a call, that of the interface and that of the method.
  defp check_destination(name) do
    if DBus.Bus.valid_name?(name), do: :ok, else: {:error, {:invalid_destination, name}}
  end

  @spec connection(t()) :: Connection.connection() | nil
  defp connection(%{bus: conn}) when is_pid(conn), do: conn
  defp connection(%{bus: address}), do: DBus.get_conn(address)

  defp message(object, interface, method, args) do
    {args, fds} = Descriptors.take(method.in_types, args)

    object.path
    |> Message.method_call(method.name,
      interface: interface_name(interface),
      destination: object.destination,
      signature: method.in_types,
      args: args,
      # A method that returns something is waited for, whatever its annotation says.
      no_reply_expected: method.out == [] and @no_reply in method.annotations
    )
    |> Message.dbus_message(fds: fds)
  end

  defp result(:ok, _method), do: {:ok, [], :sent}

  # The descriptors that are not given to the caller are closed: those of a reply that is
  # refused, and those that no `h` of the contract stands for. A peer can attach some to any
  # reply, and a variant can hold one.
  defp result({:ok, reply}, method) do
    fds = Message.dbus_message(reply, :fds)

    with :ok <- check_signature(reply, method),
         {:ok, values, claimed} <-
           Descriptors.put_own(method.out_types, Message.args(reply), fds) do
      close(fds -- claimed)
      {:ok, values, reply}
    else
      {:error, reason} ->
        close(fds)
        {:error, reason}
    end
  end

  # An error of D-Bus is named by a string, and one of the call by an atom.
  defp result({:error, {name, text}}, _method) when is_binary(name) do
    {:error, %DBus.Error{name: name, message: text}}
  end

  defp result({:error, name}, _method) when is_binary(name) do
    {:error, %DBus.Error{name: name, message: name}}
  end

  defp result({:error, reason}, _method) when reason in [:ebadf, :unix_fd_not_negotiated] do
    {:error, {:unix_fd, reason}}
  end

  defp result({:error, reason}, _method), do: {:error, reason}

  defp check_signature(reply, %Method{out_signature: expected}) do
    case Message.signature(reply) do
      ^expected -> :ok
      signature -> {:error, {:bad_reply, signature}}
    end
  end

  defp close([]), do: :ok

  defp close(fds) do
    Logger.warning("Closing #{length(fds)} file descriptor(s) of a reply")
    Enum.each(fds, &:dbus_fd.close/1)
  end
end
