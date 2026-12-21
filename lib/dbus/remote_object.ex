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

    * `bus` - the address or the name that `DBus.start_link/2` was given, or the pid of a
      connection;
    * `destination` - the name of the service, well-known or unique;
    * `path` - the path of the object;
    * `timeout` - how long a call waits for its reply, in milliseconds, or `:infinity`;
    * `allow_interactive_authorization` - whether the service may ask the user before it
      allows a call, `false` by default. The section of that name says more.

  With an address or a name for `bus`, the connection is looked up at each call: the struct can be
  kept, and works again once a connection that was lost is back. It names no interface,
  since an object has several.

  Another object of the same service, or another timeout, is an update of it:

      Hello.Interface.say_hello(%{hello | timeout: 30_000}, "Ada")

  ## Interactive authorization

  A service may ask the user, through polkit or the like, before it allows a call: for a
  password, or a confirmation. It does so only for a call that says that the caller can
  wait for it, with the flag `ALLOW_INTERACTIVE_AUTHORIZATION`. Each call of an object
  with `allow_interactive_authorization: true` has it, `get/3`, `set/4` and `get_all/2`
  included, as writing a property may need an authorization as much as a method:

      %{login | allow_interactive_authorization: true, timeout: 120_000}

  **Give it a long timeout**: the 5 seconds of the default are not enough for a person
  to answer. Without the flag, a service may answer
  `org.freedesktop.DBus.Error.InteractiveAuthorizationRequired` where it would have
  asked, which tells the caller that it can call again with it. The specification asks a
  client not to set it unless it is asked to ("Message Format"): set it on an object that
  a person waits on, not by default. The match rules of `subscribe/3` and `watch/2` are
  calls to the bus, and never have it.

  ## The process that calls

  A call is made in the process that calls, which waits for the reply. What it receives
  meanwhile stays in its mailbox.

  A handler of a `DBus.Server` can call another object, and its own answers nobody until
  the reply comes. If that matters, it makes the call in a task, and answers later with
  `DBus.Server.reply/2`. **An object that calls itself** waits for itself, until the
  timeout.

  ## Who answers

  A call to a unique name, as `":1.42"`, or to the bus, is answered by the one it was made
  to, or by the bus, and by no other. **A call to a well-known name is answered by any
  client** that gives the serial of the call: only the bus knows who has the name. The
  default configuration of a system bus refuses such a reply, and that of a session bus
  lets any client send it.

  Where that matters, ask the bus for the owner, and call it by its unique name:

      bus = DBus.RemoteObject.bus(:session)

      hello =
        case DBus.Interfaces.Bus.get_name_owner(bus, "org.example.Hello") do
          {:ok, owner} -> %{hello | destination: owner}
          {:error, %DBus.Error{name: "org.freedesktop.DBus.Error.NameHasNoOwner"}} -> hello
        end

    * **A name that has no owner is called as it is.** That call starts the service if the
      bus can, which a call to a unique name never does, and is not protected. One that
      nobody can start fails as it does without this.
    * **The owner may change.** Ask again before each call, or follow it with the signal
      `NameOwnerChanged` of the bus (`subscribe/3`). A call to an owner that has ended is
      `org.freedesktop.DBus.Error.ServiceUnknown`, as for a name that nobody has. Do not
      make it again by itself: nothing tells that error of the bus from the same one
      answered by the service, which then ran the method.
    * **In a sandbox of Flatpak**, a client that may talk to a name may ask for its owner
      and call it. xdg-dbus-proxy passes it one reply for each call, by its serial: one of
      another client that comes first makes the call time out, rather than answer it.

  `get/3`, `set/4` and `get_all/2` are calls too. `subscribe/3` and `watch/2` follow the
  owner already.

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

  ## Signals

  A process asks for a signal of a contract, and receives it as a message:

      {:ok, ref} = DBus.RemoteObject.subscribe(hello, Hello.Interface, "Greeted")

      receive do
        {:dbus_signal, ^ref, "Greeted", [name]} -> name
      end

  It receives what it asked for, from that service, and nothing else. `subscribe/3` says more.

  `watch/2` does it for the properties: the process receives their new values when they change.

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

  ## Bytes

  An `ay` that a call returns is a binary, `<<1, 2>>` and not `[1, 2]`. One that is given may be
  either. In a variant that is received, nothing tells the bytes from a string: both are a
  binary.

  It is a part of the message that it came in, which stays in memory for as long as it does.
  `:binary.copy/1` makes one of its own, to keep a few bytes of a large message.
  """
  alias DBus.{Connection, Descriptors, Interface, Message, RPC, Signals}
  alias DBus.Interface.{Method, Property}
  alias DBus.Interfaces.Properties

  require Logger
  require Message

  @default_timeout 5_000

  # "Introspection Data Format" of the specification.
  @no_reply {"org.freedesktop.DBus.Method.NoReply", "true"}

  @enforce_keys [:bus, :destination, :path]
  defstruct [
    :bus,
    :destination,
    :path,
    timeout: @default_timeout,
    allow_interactive_authorization: false
  ]

  @type t() :: %__MODULE__{
          bus: DBus.instance() | pid(),
          destination: String.t(),
          path: String.t(),
          timeout: timeout(),
          allow_interactive_authorization: boolean()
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

  @typedoc """
  Why there is no subscription. `subscribe/3` says when.
  """
  @type subscribe_error() ::
          DBus.Error.t()
          | :timeout
          | {:connection_down, reason :: term()}
          | {:unknown_signal, name :: String.t()}
          | {:marshal, reason :: term()}
          | {:invalid_destination, name :: term()}
          | :no_supervisor

  @doc """
  The object at `path`, of the service that has the name `destination`.

  `bus` is the address that `DBus.start_link/2` was given, such as `:session`, or the name
  if it was given one, or the pid of a connection.

  The options are the fields of the same names:

    * `:timeout` - 5000 milliseconds by default;
    * `:allow_interactive_authorization` - `false` by default. The module documentation
      says when to set it, with a longer timeout.
  """
  @spec new(DBus.instance() | pid(), destination :: String.t(), path :: String.t(), [
          {:timeout, timeout()} | {:allow_interactive_authorization, boolean()}
        ]) :: t()
  def new(bus, destination, path, opts \\ []) do
    opts =
      Keyword.validate!(opts, timeout: @default_timeout, allow_interactive_authorization: false)

    %__MODULE__{
      bus: bus,
      destination: destination,
      path: path,
      timeout: opts[:timeout],
      allow_interactive_authorization: opts[:allow_interactive_authorization]
    }
  end

  @doc """
  The bus itself, which `DBus.Interfaces.Bus` is the contract of.

      iex> DBus.Interfaces.Bus.name_has_owner(DBus.RemoteObject.bus(:session), "org.example.Hello")
      {:ok, true}
  """
  @spec bus(DBus.instance() | pid()) :: t()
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

  @doc """
  Has the calling process receive a signal of a contract, emitted by the object.

      iex> DBus.RemoteObject.subscribe(hello, Hello.Interface, "Greeted")
      {:ok, ref}

  Each time, the process receives `{:dbus_signal, ref, name, args}`. `args` is the list that
  `DBus.Server.emit/3` was given: here, `{:dbus_signal, ref, "Greeted", ["Ada"]}`. A
  `GenServer` gets it in `handle_info/2`.

  The match rule is the library's to add, and to remove: with `unsubscribe/2`, or when the
  process ends.

  ## What is received

    * The signals of the service that has the name at that moment. They go on with the next
      one that takes it. What another program sends in its place is left out.
    * Those that the service emits once this function has returned.
    * A signal that the service sends to this connection alone, too.
    * Not a signal whose types are not those of the contract: a warning says so in the log.

  **Nothing says that the service is there**, or that the path is right. Subscribing does not
  start a service, as a call may do, and can be done before it runs. The bus tells who comes and
  goes, with a signal of its own:

      bus = DBus.RemoteObject.bus(:session)
      {:ok, ref} = DBus.RemoteObject.subscribe(bus, DBus.Interfaces.Bus, "NameOwnerChanged")

  Signals come in their order. **One may come after the reply to the call that caused it**, even
  if the service emitted it before.

  Subscribing twice is two subscriptions, with a message for each.

  ## When the connection is lost

  **The subscription ends with the connection.** The process receives
  `{:DOWN, ref, :process, pid, reason}`, with the same `ref`. It subscribes again, and reads again
  what it keeps of the service: signals may have been lost. A `GenServer` that subscribes in
  `init/1` can stop, for its supervisor to start it again. If the bus was started with
  `reconnect: true`, it goes on instead, and subscribes each time that `DBus.watch/1` tells it of
  a connection.

  ## Errors

  `{:error, reason}` is one of:

    * `{:unknown_signal, name}` when the contract does not have the signal;
    * `%DBus.Error{}` when the bus refuses, as for a path that is none, or for a connection that
      has too many rules: 512 by default on a system bus. A name takes one, and each signal of an
      object another;
    * `{:marshal, reason}`, `{:invalid_destination, name}`, `{:connection_down, reason}` and
      `:timeout` as for a call. The `timeout` of the object is not used: the bus has 5 seconds;
    * `:no_supervisor` when `bus` is a connection that `DBus.start_link/2` did not start.
  """
  @spec subscribe(t(), interface :: module(), signal :: String.t()) ::
          {:ok, reference()} | {:error, subscribe_error()}
  def subscribe(%__MODULE__{} = object, interface, name) do
    with {:ok, signal} <- fetch_signal(interface, name),
         :ok <- check_destination(object.destination) do
      object
      |> connection()
      |> Signals.subscribe(%{
        destination: object.destination,
        path: object.path,
        interface: interface_name(interface),
        signal: signal,
        watch: nil
      })
    end
  end

  @doc """
  Has the calling process told when the properties of a contract change.

      iex> DBus.RemoteObject.watch(hello, Hello.Interface)
      {:ok, ref}

  It then receives `{:dbus_properties, ref, changed, invalidated}`:

    * `changed` is a map of the names and the new values: `%{"Greeting" => "Hey"}`;
    * `invalidated` is the list of the names that changed, and whose value is to be asked for with
      `get/3`. The service says so for some of its properties. A value of another type than the
      contract is there too, and `get/3` then says `{:bad_reply, signature}`.

  A property that the contract does not have is left out, as that of a newer service, and those of
  the other interfaces of the object are not received.

  **The present values are not given. Watch first, then read** with `get_all/2`: in the other
  order, a change in between is lost.

      def init(hello) do
        {:ok, ref} = DBus.RemoteObject.watch(hello, Hello.Interface)
        {:ok, values} = DBus.RemoteObject.get_all(hello, Hello.Interface)
        {:ok, %{ref: ref, values: values}}
      end

      def handle_info({:dbus_properties, ref, changed, _invalidated}, %{ref: ref} = state) do
        {:noreply, %{state | values: Map.merge(state.values, changed)}}
      end

  A service says what it wants to of its properties. One that the contract has with
  `emits_changed: false` changes without a word.

  The rest is as for `subscribe/3`: `unsubscribe/2` ends it, the connection that is lost ends it
  with `:DOWN`, and the errors are the same, but for `{:unknown_signal, name}`.
  """
  @spec watch(t(), interface :: module()) :: {:ok, reference()} | {:error, subscribe_error()}
  def watch(%__MODULE__{} = object, interface) do
    {:ok, signal} = Interface.fetch_signal(Properties, "PropertiesChanged")

    with :ok <- check_destination(object.destination) do
      object
      |> connection()
      |> Signals.subscribe(%{
        destination: object.destination,
        path: object.path,
        interface: interface_name(Properties),
        signal: signal,
        watch: interface
      })
    end
  end

  @doc """
  Ends a subscription, that of `subscribe/3` or of `watch/2`.

  It is called by the process that subscribed, with the object that it subscribed to. Once it
  returns, no message of this subscription is in the mailbox, and none will come.

  A subscription that ended with its connection is `:ok` too. `{:error, :not_subscriber}` is for
  that of another process, which goes on.
  """
  @spec unsubscribe(t(), reference()) :: :ok | {:error, :not_subscriber}
  def unsubscribe(%__MODULE__{} = object, ref) when is_reference(ref) do
    object |> connection() |> Signals.unsubscribe(ref)
  end

  defp fetch_signal(interface, name) do
    with :error <- Interface.fetch_signal(interface, name) do
      {:error, {:unknown_signal, name}}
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
  defp connection(%{bus: instance}), do: DBus.get_conn(instance)

  defp message(object, interface, method, args) do
    {args, fds} = Descriptors.take(method.in_types, args)

    object.path
    |> Message.method_call(method.name,
      interface: interface_name(interface),
      destination: object.destination,
      signature: method.in_types,
      args: args,
      # A method that returns something is waited for, whatever its annotation says.
      no_reply_expected: method.out == [] and @no_reply in method.annotations,
      allow_interactive_authorization: object.allow_interactive_authorization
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
