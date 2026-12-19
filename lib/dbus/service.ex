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

  `bus:` is the address that `DBus` was started with.

  Each `object/3` is a `DBus.Server`, in a process of its own, to which the
  connection delivers the calls to its path. The service supervises them and owns
  the name. It sees no call, and runs no code of the application.

  ## Name

  `name:` is the well-known name to request. It is given to `use DBus.Service`, or when
  the service starts, for a name that is not known before. The one given at start wins:

      {Tray.Service, bus: :session, name: "org.example.Tray-\#{System.pid()}"}

  A service may have no name. Its clients then know it by the unique name of its
  connection, `DBus.Bus.unique_name/1`, which the application gives them. A client that
  the application calls knows it too, as the sender of the call.

  ## Start

  The objects are served first, in the order they are written, and the name is
  requested last: a client that waits for the name finds every object behind it.

  When one step fails, nothing is left of the others, and the reason says which:

    * `{:no_bus, bus}` - `DBus` is not started for this address, or has no
      connection at the moment;
    * `{:object, path, reason}` - a server did not start;
    * `{:name_taken, name}` - another connection owns the name. The service does
      not wait for it;
    * `{:name, name, reason}` - the bus refused the request.

  ## Failures

  A server that crashes is started again, with a new state, and the other objects
  do not notice. One that stops with the reason `:normal` or `:shutdown` is not:
  its object is gone.

  The service stops when servers crash more than 3 times in 5 seconds, and when the
  connection ends, since the exports and the name end with it. Its supervisor
  starts it again, on the new connection.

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
  alias DBus.Server
  alias DBus.Service.Options

  require Logger

  @typedoc """
  `:bus` is an address, as `DBus.start_link/1` takes it. It is required.

  The others are those of `use DBus.Service`, in place of what was given there.
  """
  @type option() :: {:bus, DBus.address()} | {:name, String.t() | nil}

  # For the servers to finish with their calls, all of them together.
  @finish_timeout 5_000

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
        # Its servers have their time to stop, and then it stops.
        %{id: __MODULE__, start: {__MODULE__, :start_link, [opts]}, shutdown: :infinity}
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

    name = opts[:name]

    with {:ok, conn, proxy} <- fetch_bus(bus),
         monitor = Process.monitor(conn),
         {:ok, servers} <- start_servers(module.__dbus_objects__(), conn),
         :ok <- request_name(proxy, name, servers) do
      {:ok, %{monitor: monitor, proxy: proxy, servers: servers, name: name}}
    else
      {:error, reason} -> {:stop, reason}
    end
  end

  @impl GenServer
  def handle_info({:DOWN, monitor, :process, _pid, reason}, %{monitor: monitor} = service) do
    {:stop, {:shutdown, {:connection_down, reason}}, service}
  end

  # They crashed too often, and each crash is in the log.
  def handle_info({:EXIT, servers, reason}, %{servers: servers} = service) do
    {:stop, {:servers_down, reason}, service}
  end

  def handle_info(_msg, service), do: {:noreply, service}

  @impl GenServer
  # The name went with the connection, and nobody can be answered any more.
  def terminate({:shutdown, {:connection_down, _reason}}, service) do
    stop_servers(service.servers)
  end

  def terminate(_reason, service) do
    release_name(service.proxy, service.name)
    service.servers |> servers() |> Server.finish(@finish_timeout)
    stop_servers(service.servers)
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

  defp request_name(_proxy, nil, _servers), do: :ok

  # `terminate/2` is not called for a start that fails.
  defp request_name(proxy, name, servers) do
    case Bus.request_name(proxy, name, [:do_not_queue]) do
      {:ok, reply} when reply in [:primary_owner, :already_owner] ->
        :ok

      {:ok, :exists} ->
        stop_servers(servers)
        {:error, {:name_taken, name}}

      {:error, reason} ->
        stop_servers(servers)
        {:error, {:name, name, reason}}
    end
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
