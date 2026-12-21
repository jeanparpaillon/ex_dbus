defmodule DBus.Service do
  @moduledoc """
  Objects published on a bus under a well-known name.

      defmodule Hello.Service do
        use DBus.Service, name: "org.example.Hello"

        object "/org/example/Hello", Hello.Server, greeting: "Hi"
      end

  It goes in the supervision tree of the application, after the bus:

      children = [
        {DBus, [:session]},
        {Hello.Service, bus: :session}
      ]

  `bus:` is the address that `DBus` was started with, or its name if it was given one.

  Each `object/3` is a `DBus.Server`, in a process of its own, to which the
  connection delivers the calls to its path. The service supervises them and owns
  the name. It sees no call, and runs no code of the application.

  ## Name

  `name:` is the well-known name to request. It is given to `use DBus.Service`, or when
  the service starts, for a name that is not known before. The one given at start wins:

      {Tray.Service, bus: :session, name: "org.example.Tray-\#{System.pid()}"}

  The other options say what happens when another program wants the name too. They are
  given in the same two places.

    * `when_taken:` - what to do while another program has the name, when the service
      starts or later: `:stop`, the default, or `:wait` for it. A service that waits
      serves its objects, under the unique name of its connection;
    * `allow_replacement:` - `true` lets another program take the name from this one;
    * `replace_existing:` - `true` takes the name from its owner, if that one allows it;
    * `notify:` - the process that is told, by its pid or its registered name.

  That process receives `{:dbus_name, name, event}`, where `event` is:

    * `:acquired` - the service has the name, at its start or after it waited;
    * `:queued` - the service starts, another program has the name, and the service waits
      for it;
    * `:lost` - another program took the name. The service then stops, or waits again.

  The first one is sent before `start_link/1` returns. Nothing is sent when the name is
  gone for another reason, the connection or the service having stopped: the next start
  sends `:acquired` or `:queued`. The last two are logged too, as warnings.

  A service that stops because it lost its name is not started again: it would find the
  name taken. An application that is to end with it says so to its supervisor:

      children = [
        {DBus, [:session]},
        Supervisor.child_spec({Hello.Service, bus: :session}, significant: true)
      ]

      Supervisor.start_link(children, strategy: :one_for_one, auto_shutdown: :any_significant)

  A service may have no name. Its clients then know it by the unique name of its
  connection, `DBus.Bus.unique_name/1`, which the application gives them. A client that
  the application calls knows it too, as the sender of the call.

  ## Start

  The objects are served first, in the order they are written, and the name is
  requested last: a client that waits for the name finds every object behind it.

  When one step fails, nothing is left of the others, and the reason says which:

    * `{:no_bus, bus}` - `DBus` is not started under this address or this name, or
      has no connection at the moment and does not wait for one;
    * `{:object, path, reason}` - a server did not start: `DBus.Server.start_link/3` gives
      the reasons. It is `:monitor` on a bus that `DBus` watches, where nothing is served;
    * `{:name_taken, name}` - another connection owns the name, and the service does
      not wait for it;
    * `{:name, name, reason}` - the bus refused the request.

  ## Failures

  A server that crashes is started again, with a new state, and the other objects
  do not notice. One that stops with the reason `:normal` or `:shutdown` is not:
  its object is gone.

  The service stops when servers crash more than 3 times in 5 seconds, and when the
  connection ends, since the exports and the name end with it. Its supervisor
  starts it again, on the new connection. The reasons are `{:servers_down, reason}` and
  `{:connection_down, reason}`.

  If the bus was started with `reconnect: true`, the service does not stop with the connection.
  It stops its servers, waits for the next connection, and then does as at its start: the
  servers have a new state, and the process of `notify:` is told of the name again. Without a
  bus, it can be started too, and waits. It stops if it cannot have its objects or its name on
  the next connection, with the reasons of a start.

  It is `restart: :transient`, for the one reason after which it is not started again:
  `{:shutdown, {:name_lost, name}}`.

  ## Stop

  A service that stops alone, its connection staying, gives its name back first, to
  the next program that waits for it if there is one. Its servers then finish with the
  calls that they have received, for 5 seconds at most, and stop. A reply that was put
  off (`DBus.Server.reply/2`) is not waited for.

  ## Formatting

  `object` is written without parentheses if the `.formatter.exs` of the project
  has `import_deps: [:ex_dbus]`.
  """
  @behaviour GenServer

  alias DBus.Bus
  alias DBus.Connection
  alias DBus.Message
  alias DBus.Server
  alias DBus.Server.Reply
  alias DBus.Service.Options

  require Logger
  require Message

  @typedoc """
  `:bus` is the address or the name that `DBus.start_link/2` was given. It is required.

  The others are those of `use DBus.Service`, in place of what was given there.
  """
  @type option() ::
          {:bus, DBus.instance()}
          | {:name, String.t() | nil}
          | {:when_taken, :stop | :wait}
          | {:allow_replacement, boolean()}
          | {:replace_existing, boolean()}
          | {:notify, pid() | atom()}

  @typedoc """
  What the process of `notify:` receives.
  """
  @type name_message() ::
          {:dbus_name, name :: String.t(), event :: :acquired | :queued | :lost}

  # For the servers to finish with their calls, all of them together.
  @finish_timeout 5_000

  @bus "org.freedesktop.DBus"
  @bus_path "/org/freedesktop/DBus"

  @options :__dbus_service_options__
  @paths :__dbus_service_paths__
  @objects :__dbus_service_objects__

  @doc false
  defmacro __using__(opts \\ []) do
    Module.put_attribute(__CALLER__.module, @objects, [])

    quote do
      import DBus.Service, only: [object: 2, object: 3]
      @before_compile DBus.Service

      DBus.Service.__start__(__MODULE__, unquote(opts), unquote(location(__CALLER__)))

      @doc """
      Returns a specification to start this service under a supervisor.
      """
      def child_spec(opts) do
        # Its servers have their time to stop, and then it stops. It is started again,
        # but after it lost its name.
        %{
          id: __MODULE__,
          start: {__MODULE__, :start_link, [opts]},
          restart: :transient,
          shutdown: :infinity
        }
      end

      @doc """
      Starts this service. See `DBus.Service`.
      """
      @spec start_link([DBus.Service.option()]) :: GenServer.on_start()
      def start_link(opts), do: DBus.Service.start_link(__MODULE__, opts)

      defoverridable child_spec: 1
    end
  end

  @doc false
  defmacro __before_compile__(env) do
    options = Module.get_attribute(env.module, @options)
    objects = env.module |> Module.get_attribute(@objects) |> Enum.reverse()

    quote do
      @doc false
      def __dbus_options__, do: unquote(options)

      # A function, and not a value: the arguments of a server are evaluated
      # when the service starts, and not when the application is compiled.
      @doc false
      def __dbus_objects__, do: unquote(objects)
    end
  end

  @doc """
  Declares an object: its path, the module of its server (`DBus.Server`), and the
  argument of `c:DBus.Server.init/1`, `[]` by default.

  The argument is evaluated each time the service starts. Two objects with one
  path are a `CompileError`.
  """
  defmacro object(path, server, args \\ []) do
    objects = Module.get_attribute(__CALLER__.module, @objects)
    object = {:{}, [], [path, server, args]}
    Module.put_attribute(__CALLER__.module, @objects, [object | objects])

    quote do
      DBus.Service.__object__(__MODULE__, unquote(path), unquote(location(__CALLER__)))
    end
  end

  defp location(env), do: [file: env.file, line: env.line]

  @doc false
  def __start__(module, opts, location) do
    case Options.check(opts) do
      :ok ->
        Module.put_attribute(module, @options, opts)
        Module.put_attribute(module, @paths, [])

      {:error, description} ->
        error!(location, "use DBus.Service: #{description}")
    end
  end

  @doc false
  def __object__(module, path, location) do
    paths = Module.get_attribute(module, @paths)

    cond do
      not is_binary(path) ->
        error!(location, "the path of an object is a string, got: #{inspect(path)}")

      path in paths ->
        error!(location, "object #{inspect(path)} is already declared: a path has one server")

      true ->
        Module.put_attribute(module, @paths, [path | paths])
    end
  end

  @spec error!(keyword(), String.t()) :: no_return()
  defp error!(location, description) do
    raise CompileError, [description: description] ++ location
  end

  @doc false
  @spec start_link(module(), [option()]) :: GenServer.on_start()
  def start_link(module, opts) do
    {bus, opts} = Keyword.pop!(opts, :bus)

    GenServer.start_link(
      __MODULE__,
      {module, bus, Options.merge!(module.__dbus_options__(), opts)}
    )
  end

  @impl GenServer
  def init({module, bus, opts}) do
    # For the supervisor of the servers, which is linked: its end is a message,
    # and `terminate/2` runs when this process is told to stop.
    Process.flag(:trap_exit, true)

    # Before the connection is looked up: the one that comes in between is not missed.
    service = disconnected(%{module: module, bus: bus, opts: opts, watch: watch(bus)})

    with {:error, reason} <- connect(service), do: {:stop, reason}
  end

  @impl GenServer
  def handle_info({:DOWN, monitor, :process, _pid, reason}, %{monitor: monitor} = service) do
    if service.watch,
      do: {:noreply, disconnect(service)},
      else: {:stop, {:connection_down, reason}, service}
  end

  # The bus was stopped, by `DBus.stop/1` or its supervisor: there will be no other connection.
  def handle_info({:DOWN, watch, :process, _pid, reason}, %{watch: watch} = service) do
    {:stop, {:connection_down, reason}, service}
  end

  # The one that the service has found by itself.
  def handle_info({:dbus_up, watch, conn}, %{watch: watch, conn: conn} = service) do
    {:noreply, service}
  end

  def handle_info({:dbus_up, watch, _conn}, %{watch: watch} = service) do
    case service |> disconnect() |> connect() do
      {:ok, service} -> {:noreply, service}
      {:error, reason} -> {:stop, reason, disconnected(service)}
    end
  end

  # They crashed too often, and each crash is in the log.
  def handle_info({:EXIT, servers, reason}, %{servers: servers} = service) do
    {:stop, {:servers_down, reason}, service}
  end

  # Every signal of the connection comes here, with descriptors that are to be closed.
  def handle_info({:dbus, conn, _type, _serial, message}, service) do
    :ok = Reply.close(Message.dbus_message(message, :fds))
    # What a connection that is lost has left says nothing of the name on the next one.
    signal = if conn == service.conn, do: name_signal(message, service.opts[:name])

    case {signal, service.owner?} do
      {"NameAcquired", false} -> acquired(service)
      {"NameLost", true} -> lost(service)
      # Not about the name, or what the reply of the request has said already.
      _nothing_new -> {:noreply, service}
    end
  end

  def handle_info(_msg, service), do: {:noreply, service}

  @impl GenServer
  # It waits for a connection, and has nothing.
  def terminate(_reason, %{conn: nil}), do: :ok

  # The name went with the connection, and nobody can be answered any more.
  def terminate({:connection_down, _reason}, service), do: stop_servers(service.servers)

  def terminate(reason, service) do
    # A service that lost its name and does not wait has nothing to give back.
    if not match?({:shutdown, {:name_lost, _name}}, reason),
      do: release_name(service.proxy, service.opts[:name])

    service.servers |> servers() |> Server.finish(@finish_timeout)
    stop_servers(service.servers)
  end

  # `nil` for a bus that is not waited for.
  defp watch(bus) do
    case DBus.watch(bus) do
      {:ok, ref} -> ref
      {:error, :no_reconnect} -> nil
    end
  end

  # Without a connection, a service that waits is as it was, and `:dbus_up` comes later.
  defp connect(service) do
    case fetch_bus(service.bus) do
      {:ok, conn, proxy} -> connect(service, conn, proxy)
      {:error, reason} -> wait_or(reason, service)
    end
  end

  defp connect(service, conn, proxy) do
    monitor = Process.monitor(conn)

    with {:ok, servers} <- start_servers(service.module.__dbus_objects__(), conn),
         {:ok, owner?} <- request_name(conn, proxy, service.opts, servers) do
      connection = %{conn: conn, monitor: monitor, proxy: proxy, servers: servers, owner?: owner?}
      {:ok, Map.merge(service, connection)}
    else
      {:error, reason} ->
        Process.demonitor(monitor, [:flush])
        # The bus may be gone again, which is then why it failed.
        if Process.alive?(conn), do: {:error, reason}, else: wait_or(reason, service)
    end
  end

  defp wait_or(reason, %{watch: nil}), do: {:error, reason}
  defp wait_or(_reason, service), do: {:ok, service}

  defp disconnect(%{conn: nil} = service), do: service

  defp disconnect(service) do
    Process.demonitor(service.monitor, [:flush])
    stop_servers(service.servers)
    disconnected(service)
  end

  defp disconnected(service) do
    Map.merge(service, %{conn: nil, monitor: nil, proxy: nil, servers: nil, owner?: false})
  end

  defp fetch_bus(bus) do
    conn = DBus.get_conn(bus)
    proxy = DBus.get_proxy(bus)

    if conn && proxy, do: {:ok, conn, proxy}, else: {:error, {:no_bus, bus}}
  end

  defp start_servers(objects, conn) do
    children =
      for {path, server, args} <- objects do
        # A server that stops on purpose, or with the connection, is not
        # started again.
        %{
          id: path,
          start: {Server, :start_link, [server, args, [conn: conn, path: path]]},
          restart: :transient
        }
      end

    case Supervisor.start_link(children, strategy: :one_for_one) do
      {:ok, servers} ->
        {:ok, servers}

      {:error, {:shutdown, {:failed_to_start_child, path, reason}}} ->
        {:error, {:object, path, reason}}
    end
  end

  # Whether the service owns the name. `terminate/2` is not called for a start that fails.
  defp request_name(conn, proxy, opts, servers) do
    case opts[:name] && ask_name(conn, proxy, opts) do
      nil ->
        {:ok, false}

      {:ok, reply} when reply in [:primary_owner, :already_owner] ->
        notify(opts, :acquired)
        {:ok, true}

      {:ok, :in_queue} ->
        Logger.warning("The name #{opts[:name]} is taken: the service waits for it")
        notify(opts, :queued)
        {:ok, false}

      {:ok, :exists} ->
        stop_servers(servers)
        {:error, {:name_taken, opts[:name]}}

      {:error, reason} ->
        stop_servers(servers)
        {:error, {:name, opts[:name], reason}}
    end
  end

  # Subscribed first: the signal of a name that comes, or goes, just after the request
  # may be ahead of the reply.
  defp ask_name(conn, proxy, opts) do
    :ok = Connection.subscribe(conn)

    flags =
      for {flag, true} <- [
            do_not_queue: opts[:when_taken] == :stop,
            allow_replacement: opts[:allow_replacement],
            replace_existing: opts[:replace_existing]
          ],
          do: flag

    Bus.request_name(proxy, opts[:name], flags)
  catch
    # The connection ends at the same time, and the proxy with it.
    :exit, reason -> {:error, {:connection_down, reason}}
  end

  # `NameAcquired` or `NameLost` for this name, from the bus. Any program can send one
  # that differs by its sender alone, which the bus writes.
  defp name_signal(message, name) do
    with @bus <- Message.sender(message),
         @bus_path <- Message.path(message),
         @bus <- Message.interface(message),
         [^name] <- Message.args(message) do
      Message.member(message)
    else
      _other -> nil
    end
  end

  defp acquired(service) do
    notify(service.opts, :acquired)
    {:noreply, %{service | owner?: true}}
  end

  defp lost(%{opts: opts} = service) do
    Logger.warning("The name #{opts[:name]} went to another program")
    notify(opts, :lost)
    service = %{service | owner?: false}

    case opts[:when_taken] do
      # The bus has it in the queue again.
      :wait -> {:noreply, service}
      :stop -> {:stop, {:shutdown, {:name_lost, opts[:name]}}, service}
    end
  end

  defp notify(opts, event) do
    target = opts[:notify]
    pid = if is_atom(target), do: Process.whereis(target), else: target
    if pid, do: send(pid, {:dbus_name, opts[:name], event})
    :ok
  end

  defp release_name(_proxy, nil), do: :ok

  defp release_name(proxy, name) do
    case Bus.release_name(proxy, name) do
      {:ok, _reply} -> :ok
      {:error, reason} -> log_unreleased(name, reason)
    end
  catch
    # The connection ends at the same time, and the proxy with it.
    :exit, reason -> log_unreleased(name, reason)
  end

  defp log_unreleased(name, reason) do
    Logger.warning("The name #{name} could not be released: #{inspect(reason)}")
  end

  defp servers(supervisor) do
    for {_path, server, _type, _modules} <- Supervisor.which_children(supervisor),
        is_pid(server),
        do: server
  catch
    # They crashed too often, and the supervisor has stopped.
    :exit, _reason -> []
  end

  defp stop_servers(servers) do
    Supervisor.stop(servers, :shutdown)
  catch
    # It has stopped already.
    :exit, _reason -> :ok
  end
end
