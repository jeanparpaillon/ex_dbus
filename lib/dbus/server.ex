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
  below it. Every server answers it from its contracts. The connection answers
  `org.freedesktop.DBus.Peer`. So neither is in `interfaces:`, and a server that
  declares a contract of that name does not start.

  Values are the terms of erlang-dbus (`DBus.Message`). The contract gives their
  types. Values that do not fit it are logged, and the caller gets
  `org.freedesktop.DBus.Error.Failed`.

  A call may ask for no reply. Its handler runs all the same, and its result is
  not sent.

  ## Errors

  A handler refuses a call with `{:error, name, message, state}`, or by raising a
  `DBus.Error`. The caller gets the same error, and raising leaves the state as it
  was before the call.

  Any other exception is logged. The caller gets
  `org.freedesktop.DBus.Error.Failed` with a fixed text, and the object goes on
  serving with the state it had before the call. An `exit` or a `throw` is not
  caught: it stops the process, and the call is not answered.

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

  The descriptors of a call are the handler's if the contract has an `h` among
  the `:in` arguments: it reads them with `DBus.Message.fd/2` on `call.message`,
  and closes them. In any other case the server closes them, a caller being free
  to attach some to any call. An `h` inside of a variant does not count.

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

  require Logger

  @failed "org.freedesktop.DBus.Error.Failed"

  @type state() :: term()

  @type option() :: {:conn, Connection.connection()} | {:path, String.t()}

  @doc """
  Gives the object its first state, before any call can reach it.

  By default, the state is the argument of `start_link/3`.
  """
  @callback init(args :: term()) :: {:ok, state()} | {:stop, reason :: term()}

  @doc """
  Handles a call to a method of the contracts.

  `args` has one element per `:in` argument, and `values` one per `:out` argument:
  `[]` for a method that returns nothing, which is still answered.

  `{:error, name, message, state}` answers with an error, whose name is formed as
  `DBus.Error` says. `{:noreply, state}` answers nothing now: see `reply/2`.
  """
  @callback handle_method(member :: String.t(), args :: [term()], Call.t(), state()) ::
              {:reply, values :: [term()], state()}
              | {:error, name :: String.t(), message :: String.t(), state()}
              | {:noreply, state()}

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
  a path that another process serves, `{:invalid_path, path}`. It is
  `{:reserved_interface, name}` for a contract named like an interface that the
  library answers.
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

  defp answer(call, reply) do
    case try_reply(call.conn, call.message, reply) do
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
      {:ok, %{module: module, conn: conn, monitor: Process.monitor(conn), state: state}}
    else
      {:stop, reason} -> {:stop, reason}
      {:error, reason} -> {:stop, reason}
    end
  end

  @impl GenServer
  def handle_info({:dbus, _conn, :method_call, _serial, message}, server) do
    case Dispatch.resolve(server.module, server.conn, message) do
      {:ok, call, unclaimed} ->
        # Before the handler runs: it may not return.
        close(unclaimed)
        {:noreply, %{server | state: handle_call_message(call, server)}}

      {:introspect, call, unclaimed} ->
        close(unclaimed)
        introspect(call, server)
        {:noreply, server}

      {:refused, error, unclaimed} ->
        close(unclaimed)
        send_reply(server.conn, message, error)
        {:noreply, server}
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

  defp handle_call_message(call, server) do
    case Dispatch.handle(server.module, call, server.state) do
      {:reply, values, state} ->
        send_reply(server.conn, call.message, Dispatch.reply(call, values))
        state

      {:error, name, text, state} ->
        send_reply(server.conn, call.message, Message.error(call.message, name, text))
        state

      {:noreply, state} ->
        state
    end
  end

  # Only the connection knows what the other processes export. If it has ended,
  # there is nobody to answer, as for any other reply.
  defp introspect(call, server) do
    case try_children(server.conn, call.path) do
      {:ok, children} ->
        values = Dispatch.introspect(server.module, children)
        send_reply(server.conn, call.message, Dispatch.reply(call, values))

      {:exit, reason} ->
        log_unsent(call.message, reason)
    end
  end

  defp try_children(conn, path) do
    {:ok, Connection.children(conn, path)}
  catch
    :exit, reason -> {:exit, reason}
  end

  defp close(fds), do: Enum.each(fds, &:dbus_fd.close/1)

  # The caller is owed an answer, also when the one it should get does not
  # marshal. Nothing was sent then, so the second reply is the only one.
  defp send_reply(conn, message, reply) do
    case try_reply(conn, message, reply) do
      :ok ->
        :ok

      {:error, reason} ->
        log_unsent(message, reason)

        _ =
          try_reply(
            conn,
            message,
            Message.error(message, @failed, "The reply could not be sent.")
          )

        :ok

      {:exit, reason} ->
        log_unsent(message, reason)
    end
  end

  # The connection may end while a handler runs. The server then stops on the
  # message of its monitor, with the reason of a shutdown, and not here.
  defp try_reply(conn, message, reply) do
    Connection.reply(conn, message, reply)
  catch
    :exit, reason -> {:exit, reason}
  end

  defp log_unsent(message, reason) do
    Logger.error(
      "The reply to #{Message.interface(message)}.#{Message.member(message)} " <>
        "on #{Message.path(message)} could not be sent: #{inspect(reason)}"
    )
  end
end
