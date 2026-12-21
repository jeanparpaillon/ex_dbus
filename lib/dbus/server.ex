defmodule DBus.Server do
  @moduledoc """
  A process that serves one object path.

      defmodule Hello.Server do
        use DBus.Server, interfaces: [Hello.Interface]

        @impl true
        def init(opts), do: {:ok, %{greeting: Keyword.get(opts, :greeting, "Hello")}}

        @impl true
        def handle_method("SayHello", [name], _call, state) do
          {:reply, ["\#{state.greeting} \#{name}"], state}
        end
      end

  `interfaces:` is the list of the contracts (`DBus.Interface`) the object
  implements. An application publishes its servers with `DBus.Service`, which
  starts them. `start_link/3` starts one alone:

      DBus.Server.start_link(Hello.Server, [greeting: "Hi"],
        conn: DBus.get_conn(:session),
        path: "/org/example/Hello"
      )

  Each server is a process of its own, so a handler that takes its time delays
  the calls to its object, and to no other.

  ## Calls

  Every call is looked up in the contracts before `c:handle_method/4` runs. The
  library answers by itself a call to an interface or to a method that is not
  declared (`UnknownInterface`, `UnknownMethod`), and one whose arguments are not
  of the declared types (`InvalidArgs`). A handler never sees them.

  Nor does it see `org.freedesktop.DBus.Introspectable`, by which a tool such as
  `busctl introspect` reads the interfaces of an object, and the names of those
  below it. Every server answers it from its contracts, and
  `org.freedesktop.DBus.Properties` too, as the next section says. The connection
  answers `org.freedesktop.DBus.Peer`. So none of the three is in `interfaces:`, and a
  server that declares a contract of that name does not start.

  Values are the terms of erlang-dbus (`DBus.Message`). The contract gives their
  types. Values that do not fit it are logged, and the caller gets
  `org.freedesktop.DBus.Error.Failed`.

  The value of an `ay` is a binary, `<<1, 2>>` and not `[1, 2]`, whatever the caller sent it
  from. A handler returns either.

  A call may ask for no reply. Its handler runs all the same, and its result is
  not sent.

  ## Properties

  A client reads the properties of the contracts one at a time (`Get`), or all those
  of an interface (`GetAll`), and writes them one at a time (`Set`). `c:handle_get/3`
  gives the value of each, and `c:handle_set/4` takes a new one:

      @impl true
      def handle_get("Greeting", _call, state), do: {:reply, state.greeting, state}

      @impl true
      def handle_set("Greeting", value, _call, state), do: {:ok, %{state | greeting: value}}

  A server does not start without `c:handle_get/3` if its contracts have a property
  that can be read, nor without `c:handle_set/4` if they have one that can be written.

  These callbacks see only a property that exists and has the access, and a value of
  its type. The library answers the rest:

    * `UnknownInterface`, or `UnknownProperty`;
    * `AccessDenied` to read a property that is `:write`;
    * `PropertyReadOnly` to write one that is `:read`;
    * `InvalidArgs` for a value of another type. The types are compared exactly: an
      `int32` is refused for a `"u"`, even if the value fits.

  `GetAll` has what `Get` would answer, and leaves the rest out without a word to the
  caller: a `:write` property; one whose getter returns an error or raises; and, when
  the caller names no interface, a name that several contracts have. A getter that
  raises is logged here too.

  The clients are told of a new value with the signal `PropertiesChanged`. What it says
  is the `emits_changed:` of the contract: the value, the name alone, or nothing.

  After a `Set` that the setter accepted, the server sends it by itself, before the
  reply. The value is that of `c:handle_get/3`, as a client would read it. If the getter
  fails, the caller of `Set` gets its error and nobody is told of the change, though the
  property is written.

  For any other change, the application calls `properties_changed/2`:

      def handle_info({:locale, greeting}, state) do
        :ok = DBus.Server.properties_changed(Hello.Interface, %{"Greeting" => greeting})
        {:noreply, %{state | greeting: greeting}}
      end

  ## Signals

  A callback tells the clients that something happened with `emit/3`, which sends a
  signal of the contracts from the path of the object:

      def handle_method("SayHello", [name], _call, state) do
        :ok = DBus.Server.emit(Hello.Interface, "Greeted", [name])
        {:reply, ["\#{state.greeting} \#{name}"], state}
      end

  Only the process of the object emits. Another one, such as a task that a handler
  started, sends it a message, and `c:handle_info/2` emits. So does what happens in the
  application and that no client asked for.

  ## Errors

  A handler refuses a call with `{:error, name, message, state}`, or by raising a
  `DBus.Error`. The caller gets the same error, and raising leaves the state as it
  was before the call.

  Any other exception is logged. The caller gets
  `org.freedesktop.DBus.Error.Failed` with a fixed text, and the object goes on
  serving with the state it had before the call. An `exit` or a `throw` is not
  caught: it stops the process, and the call is not answered.

  ### Interactive authorization

  An operation that would be allowed once the user is asked, through polkit or the
  like, is asked for only if the call allows it: the caller then waits for a person.
  A handler reads that with `DBus.Message.allow_interactive_authorization?/1` on
  `call.message`, and refuses a call that does not allow it with
  `DBus.Error.InteractiveAuthorizationRequired`. The caller then knows that it can
  call again and allow it, where `DBus.Error.AccessDenied` would tell it that it
  cannot:

      def handle_method("Unlock", [], call, state) do
        unless DBus.Message.allow_interactive_authorization?(call.message) do
          raise DBus.Error.InteractiveAuthorizationRequired, message: "Ask the user"
        end

        # Ask the user, then answer.
      end

  The library never asks, and never refuses.

  ## Answering later

  A handler that cannot answer at once keeps the call and returns
  `{:noreply, state}`. Any process that has the call then answers it, with
  `reply/2` or `reply_error/3`:

      def handle_method("Print", [file], call, state) do
        Task.start(fn -> DBus.Server.reply(call, [Printer.print(file)]) end)
        {:noreply, state}
      end

  Meanwhile the object takes other calls. Nothing keeps track of a call that was
  put off: its caller waits for its own timeout if nobody answers, and ignores a
  second answer.

  ## File descriptors

  The value of an `h` is the file descriptor, in the arguments of a handler and in the
  values that it returns, also inside of an array, a structure or a dictionary.

  **A handler closes none of them.** The library closes those that it was given and those
  that it returned once the call is answered, whatever the handler did, and also when it
  raised. So a handler that goes on using one makes a copy, with `:dbus_fd.dup/1`, which it
  closes when it is done:

      def handle_method("Log", [fd], _call, state) do
        {:ok, copy} = :dbus_fd.dup(fd)
        {:reply, [], %{state | logs: [copy | state.logs]}}
      end

      def handle_method("Open", [], _call, state) do
        {:ok, fd} = :socket.getopt(state.socket, {:otp, :fd})
        {:ok, copy} = :dbus_fd.dup(fd)
        {:reply, [copy], state}
      end

  The descriptor of a socket, as in the second, is always to be copied: the socket still
  uses it. So is one that a handler that returns `{:noreply, state}` leaves to a task.

  `reply/2` closes nothing: what is given to it stays with the process that calls, which
  closes it afterwards.

  A caller is free to attach descriptors to any call. Those that no `h` of the contract
  stands for are closed before the handler runs, one inside of a variant included.

  ## Lifetime

  The path is served as long as the process lives. When the connection ends, the
  process stops, with the reason `{:shutdown, {:connection_down, reason}}`.

  `DBus.Server.Testing` runs a handler without a bus.
  """
  @behaviour GenServer

  alias DBus.Call
  alias DBus.Connection
  alias DBus.Message
  alias DBus.Server.Dispatch
  alias DBus.Server.Emitter
  alias DBus.Server.Reply

  @finish :__dbus_finish__

  @type state() :: term()

  @type option() :: {:conn, Connection.connection()} | {:path, String.t()}

  @type emit_option() :: {:destination, String.t()}

  @doc """
  Gives the object its first state, before any call can reach it.

  By default, the state is the argument of `start_link/3`.
  """
  @callback init(args :: term()) :: {:ok, state()} | {:stop, reason :: term()}

  @doc """
  Handles a call to a method of the contracts.

  `args` has one element per `:in` argument, and `values` one per `:out` argument:
  `[]` for a method that returns nothing, which is still answered. The file descriptors in
  either are closed by the library, as the module documentation says.

  `{:error, name, message, state}` answers with an error, whose name is formed as
  `DBus.Error` says. `{:noreply, state}` answers nothing now: see `reply/2`.
  """
  @callback handle_method(member :: String.t(), args :: [term()], Call.t(), state()) ::
              {:reply, values :: [term()], state()}
              | {:error, name :: String.t(), message :: String.t(), state()}
              | {:noreply, state()}

  @doc """
  Gives the value of a property of the contracts, for `Get` and `GetAll`.

  The value is bare: the contract gives its type. `call.interface` is the interface
  of the property, which tells two contracts that share a name apart. `call.member` is
  `"Get"` or `"GetAll"`.

  It is `"Set"` when the property has just been written, and its new value is about to be
  sent to every client, and not only to `call.sender`.

  It answers at once: there is no `{:noreply, state}`. A value that takes time to
  obtain is kept in the state. An error, returned or raised, is as that of
  `c:handle_method/4`.
  """
  @callback handle_get(property :: String.t(), Call.t(), state()) ::
              {:reply, value :: term(), state()}
              | {:error, name :: String.t(), message :: String.t(), state()}

  @doc """
  Takes a new value for a property of the contracts, for `Set`.

  The value is bare, and of the type of the contract. For a property of type `"v"`, the
  type of what is inside is in `DBus.Message.typed_args/1` of `call.message`.
  `call.interface` is the interface of the property, and `call.member` is `"Set"`.

  `{:ok, state}` tells the caller that it is done, and the other clients that the
  property has changed, as its `emits_changed:` says. It answers at once, as
  `c:handle_get/3` does, and an error is as that of `c:handle_method/4`: raising leaves
  the state as it was.
  """
  @callback handle_set(property :: String.t(), value :: term(), Call.t(), state()) ::
              {:ok, state()}
              | {:error, name :: String.t(), message :: String.t(), state()}

  @optional_callbacks handle_get: 3, handle_set: 4

  @doc """
  Handles any other message the process receives. By default, it is ignored.
  """
  @callback handle_info(msg :: term(), state()) ::
              {:noreply, state()} | {:stop, reason :: term(), state()}

  @doc false
  defmacro __using__(opts) do
    interfaces =
      case Keyword.keyword?(opts) && Keyword.fetch(opts, :interfaces) do
        {:ok, interfaces} -> interfaces
        _ -> raise ArgumentError, "use DBus.Server needs the contracts of the object, interfaces:"
      end

    quote do
      @behaviour DBus.Server

      @doc false
      def __dbus_interfaces__, do: unquote(interfaces)

      @impl DBus.Server
      def init(args), do: {:ok, args}

      @impl DBus.Server
      def handle_info(_msg, state), do: {:noreply, state}

      defoverridable init: 1, handle_info: 2
    end
  end

  @doc """
  Starts a server of `module` for the object path `path:`, on the connection
  `conn:`.

  When it returns, `c:init/1` has run and the path is served. It fails with the
  reason of `c:init/1`, or with that of the export: `{:already_exported, pid}` for
  a path that another process serves, `{:invalid_path, path}`, and `:monitor` on a
  connection that watches the bus, where nothing is served (`DBus`, "Watching a bus"). It is
  `{:reserved_interface, name}` for a contract named like an interface that the
  library answers, and `{:missing_callback, {module, :handle_get, 3}}`, or
  `{module, :handle_set, 4}`, for one with a property that the module has no callback
  to read or to write.
  """
  @spec start_link(module(), args :: term(), [option()]) :: GenServer.on_start()
  def start_link(module, args, opts) do
    conn = Keyword.fetch!(opts, :conn)
    path = Keyword.fetch!(opts, :path)
    GenServer.start_link(__MODULE__, {module, args, conn, path})
  end

  @doc """
  Answers a call that `c:handle_method/4` put off with `{:noreply, state}`.

  `values` has one element per `:out` argument of the method. Any process that has
  the call can answer it.

  `{:error, reason}` says that nothing was sent: `{:marshal, reason}` for values
  that do not fit the contract, and the call can still be answered. The result is
  `:ok`, and nothing is sent, for a call that asked for no reply.

  File descriptors are left open: they are closed by who calls this, when it returns.
  """
  @spec reply(Call.t(), values :: [term()]) :: :ok | {:error, reason :: term()}
  def reply(%Call{} = call, values) when is_list(values) do
    answer(call, Dispatch.reply(call, values))
  end

  @doc """
  Answers with an error a call that `c:handle_method/4` put off.

  It returns what `reply/2` does, and `{:error, {:invalid_error_name, name}}` for a
  name that is not formed as `DBus.Error` says.
  """
  @spec reply_error(Call.t(), name :: String.t(), message :: String.t()) ::
          :ok | {:error, reason :: term()}
  def reply_error(%Call{} = call, name, message) do
    if DBus.Error.valid_name?(name) do
      answer(call, Message.error(call.message, name, message))
    else
      {:error, {:invalid_error_name, name}}
    end
  end

  @doc """
  Emits a signal of the contracts, from the path of the object.

  It is called from a callback of the server, but for `c:init/1`: no client can know the
  object yet. `interface` is the module of the contract, and `args` has one element per
  argument of the signal.

      DBus.Server.emit(Hello.Interface, "Greeted", ["Ada"])

  The signal is a broadcast: the bus gives it to every client that has a match rule for
  it. With `destination:`, it goes to that connection alone, which needs no rule. The
  caller of a method is `call.sender`:

      DBus.Server.emit(Hello.Interface, "Greeted", ["Ada"], destination: call.sender)

  It is sent at once, before the reply of the handler that emits it, and also if that
  handler raises afterwards.

  `{:error, reason}` says that nothing was sent:

    * `{:unknown_interface, module}` for one that is not in the `interfaces:` of the
      server, and `{:unknown_signal, name}` for a signal that the contract does not have;
    * `{:marshal, reason}` for arguments that do not fit the contract;
    * `{:invalid_destination, name}` for a destination that is not the name of a
      connection, `nil` included;
    * `:not_serving` in another process than that of a server, or in `c:init/1`;
    * any other reason when the connection has ended. The server is about to stop.

  A handler that does not look at the result loses the signal without a word. `:ok =`
  before the call makes a mistake visible: the caller gets `Failed`, and the log says
  why.
  """
  @spec emit(interface :: module(), signal :: String.t(), args :: [term()], [emit_option()]) ::
          :ok | {:error, reason :: term()}
  def emit(interface, signal, args, opts \\ []) when is_list(args) do
    Emitter.emit(interface, signal, args, Keyword.validate!(opts, [:destination]))
  end

  @doc """
  Tells the clients that properties have new values.

      DBus.Server.properties_changed(Hello.Interface, %{"Greeting" => "Salut"})

  It is for the changes that start in the application. The server announces those of a
  `Set` by itself.

  It is called from a callback, as `emit/4`, and sends at once. `values` has the new value
  of each property, which is to be what `c:handle_get/3` gives from now on. What is sent of
  each is the `emits_changed:` of the contract:

  | `emits_changed:` | What the clients get |
  |---|---|
  | `true` | the name and the value |
  | `:invalidates` | the name |
  | `false`, for a `:write` property too | nothing |

  All of them are in one signal. When none has anything to say, there is no signal, and the
  result is `:ok`.

  `{:error, reason}` says that nothing was sent, for any of them. Besides the reasons of
  `emit/4`, it is `{:unknown_property, name}`, or `{:constant_property, name}` for one
  that is `:const`. A value that does not fit the contract is `{:marshal, reason}`, if it
  is one that is sent.
  """
  @spec properties_changed(interface :: module(), values :: %{String.t() => term()}) ::
          :ok | {:error, reason :: term()}
  def properties_changed(interface, values) when is_map(values) do
    Emitter.properties_changed(interface, values)
  end

  @doc false
  # Has each server finish with the calls that it has received, and waits for them until
  # the timeout, which is for all. One that does not answer is left as it is.
  @spec finish([pid()], timeout :: non_neg_integer()) :: :ok
  def finish(servers, timeout) do
    deadline = {:abs, System.monotonic_time(:millisecond) + timeout}

    # All are asked before any is waited for.
    servers
    |> Enum.map(&:gen_server.send_request(&1, @finish))
    |> Enum.each(&:gen_server.receive_response(&1, deadline))
  end

  defp answer(call, reply) do
    case Reply.try_send(call.conn, call.message, reply) do
      {:exit, reason} -> {:error, reason}
      result -> result
    end
  end

  @impl GenServer
  def init({module, args, conn, path}) do
    # A module that is no contract fails here, and not at the first call. The
    # export comes last: a call can be delivered as soon as it is done.
    with :ok <- Dispatch.check_contracts(module),
         {:ok, state} <- module.init(args),
         :ok <- Connection.export(conn, path) do
      :ok = Emitter.serve(module, conn, path)
      {:ok, %{module: module, conn: conn, monitor: Process.monitor(conn), state: state}}
    else
      {:stop, reason} -> {:stop, reason}
      {:error, reason} -> {:stop, reason}
    end
  end

  # Its place in the mailbox is after the calls that came before.
  @impl GenServer
  def handle_call(@finish, _from, server), do: {:reply, :ok, server}

  @impl GenServer
  def handle_info({:dbus, _conn, :method_call, _serial, message}, server) do
    case Dispatch.resolve(server.module, server.conn, message) do
      {:introspect, call, unclaimed} ->
        Reply.close(unclaimed)

        with {:ok, children} <- Reply.children(server.conn, message) do
          Reply.introspect(server.module, call, children)
        end

        {:noreply, server}

      {:refused, error, unclaimed} ->
        Reply.close(unclaimed)
        Reply.send(server.conn, message, error)
        {:noreply, server}

      {action, call, unclaimed} ->
        # Before the handler runs: it may not return.
        Reply.close(unclaimed)
        {:noreply, %{server | state: Reply.run(server.module, action, call, server.state)}}
    end
  end

  def handle_info({:DOWN, monitor, :process, _pid, reason}, %{monitor: monitor} = server) do
    {:stop, {:shutdown, {:connection_down, reason}}, server}
  end

  def handle_info(msg, server) do
    case server.module.handle_info(msg, server.state) do
      {:noreply, state} -> {:noreply, %{server | state: state}}
      {:stop, reason, state} -> {:stop, reason, %{server | state: state}}
    end
  end
end
