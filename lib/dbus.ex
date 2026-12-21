defmodule DBus do
  @moduledoc """
  The connection to a D-Bus bus: the entry point of this library.

  `start_link/2` starts a supervisor with four processes: the connection
  (`DBus.Connection`), the proxy of the bus itself (`DBus.Bus`), through which
  names are requested and match rules added, one that answers on the paths
  above the objects that the application serves, and one that gives each process
  the signals it asked for. The third is not started on a connection that watches
  the bus (see "Watching a bus"). Put it in a supervision tree, ahead of what uses
  the bus:

      children = [
        {DBus, [:session]}
      ]

  The other processes find the first two by the address they were started with:

      conn = DBus.get_conn(:session)
      bus = DBus.get_proxy(:session)

  When the connection is lost, all are started again, under new pids. Names,
  exports and match rules go with the connection.

  ## When the bus goes away

  The connection is made again at once. A bus that is not back by then, as one that takes a
  second to be restarted, stops `DBus`, and then the supervisor above it. With the option
  `:reconnect`, `DBus` waits for the bus instead, however long it is away:

      children = [
        {DBus, [:system, [reconnect: true]]},
        {Hello.Service, bus: :system}
      ]

  A `DBus.Service` then waits too, and serves its objects under its name again on the next
  connection. A process that calls a service gets `{:error, {:connection_down, :noproc}}`
  meanwhile. One that subscribed to signals is told of the next connection by `watch/1`.

  ## Several applications in one VM

  An address is started once in a VM: the second start is
  `{:error, {:already_started, pid}}`. So **an application that does not know what else
  runs in its VM gives a name**, as a library does, and uses it wherever the address goes:

      children = [
        {DBus, [:session, [name: MyApp]]},
        {Hello.Service, bus: MyApp}
      ]

      conn = DBus.get_conn(MyApp)
      hello = DBus.RemoteObject.new(MyApp, "org.example.Hello", "/org/example/Hello")

  It then has a connection to itself. Names, objects and signals are not shared with the
  others on the same bus, and it stops without them.

  ## The other processes

  The third has no function to call. For an object at `/org/example/Hello`, it
  answers `Introspect` on `/`, `/org` and `/org/example` with the names below them,
  by which `busctl tree` or D-Feet finds the object. For that it holds the subtree
  at `/` (`DBus.Connection.export/3`). A path that leads to no object gets
  `org.freedesktop.DBus.Error.UnknownObject`.

  The fourth is behind `DBus.RemoteObject.subscribe/3`.

  ## Watching a bus

  A connection may be given the calls that are for other clients: by a match rule that has
  `eavesdrop`, or by the bus once it was asked `BecomeMonitor`. It must answer none of them, and
  is started with `monitor: true`:

      {:ok, _bus} = DBus.start_link(:session, name: Watcher, monitor: true)
      conn = DBus.get_conn(Watcher)
      :ok = DBus.Connection.subscribe(conn)

      become_monitor =
        DBus.Message.method_call("/org/freedesktop/DBus", "BecomeMonitor",
          interface: "org.freedesktop.DBus.Monitoring",
          destination: "org.freedesktop.DBus",
          signature: "asu",
          args: [["type='method_call',interface='org.example.Hello'"], 0]
        )

      {:ok, _none} = DBus.RPC.call(conn, become_monitor)

  The process that subscribed then receives each call as `{:dbus, conn, :method_call, serial,
  message}`, whoever it is for, and the replies to the calls of others. It answers none of them,
  and neither does the connection. `DBus.Connection` says more.

    * **Nothing is served there.** The third process is not started, and `DBus.Server` and
      `DBus.Service` fail with `:monitor`.
    * **After `BecomeMonitor`, the bus closes a connection that sends anything**: a call, a match
      rule, a request for a name. `DBus.RemoteObject` and `DBus.Bus` are not used on it, nor
      `DBus.RemoteObject.subscribe/3`, which adds a rule. Another start of `DBus`, with another
      name, is a connection to call from.
    * **The rule, or `BecomeMonitor`, goes with the connection.** With `reconnect: true`, send it
      again at each `{:dbus_up, ref, conn}` that `watch/1` sends.

  The rest is `:dbus`, of erlang-dbus, for Elixir.
  """
  alias DBus.Connection

  @typedoc """
  The bus to connect to.

  `:system` and `:session` are the two well-known buses, at the address the
  environment gives (`DBUS_SYSTEM_BUS_ADDRESS`, `DBUS_SESSION_BUS_ADDRESS`) or
  else at the default one. Any other bus is given by its address, such as
  `"unix:path=/run/user/1000/bus"`.
  """
  @type address() ::
          :system
          | :session
          | binary()

  @typedoc """
  What `start_link/2` started: the name that it was given, or else the address.
  """
  @type instance() :: address() | atom()

  @type opt() ::
          {:name, atom()} | {:reconnect, boolean()} | {:monitor, boolean()} | {:auth_ctx, map()}

  @doc """
  The specification that starts a bus under a supervisor.

  The argument is the list of those of `start_link/2`: `{DBus, [:session]}`, or
  `{DBus, [:session, [name: MyApp]]}`. The `:id` is `DBus` for the first, and
  `{DBus, MyApp}` for the second: one supervisor can have several that have a name.
  """
  def child_spec(args) do
    %{
      id: child_id(args),
      start: {__MODULE__, :start_link, args}
    }
  end

  defp child_id([_address, options]) do
    if name = options[:name], do: {__MODULE__, name}, else: __MODULE__
  end

  defp child_id(_args), do: __MODULE__

  @doc """
  Connect to a bus, with no option. See `start_link/2`.
  """
  @spec start_link(address()) :: Supervisor.on_start()
  def start_link(address), do: start_link(address, [])

  @doc """
  Connect to a bus.

  When it returns, the connection is authenticated and has its unique name.

  Options:

    * `:name` - an atom, which the other functions then take in place of the address, and so
      do `DBus.Service` and `DBus.RemoteObject`. Two names are two connections, to the same
      bus or not. `:session` and `:system` are addresses, and as a name are
      `{:error, {:bad_name, name}}`. `nil` is for no name;
    * `:reconnect` - `true` to wait for a bus that goes away, until it is back. It is asked
      again after 100 ms, then after twice as long each time, up to 10 seconds. `false` by
      default. The first connection is not waited for: without a bus, this function fails with
      the option too;
    * `:monitor` - `true` for a connection that watches the bus, and serves nothing: see "Watching
      a bus". `false` by default;
    * `:auth_ctx` - that of `:dbus_connection.start_link/2`.

  One connection can be started per name, and one per address without a name: a second one
  gets `{:error, {:already_started, pid}}`.
  """
  @spec start_link(address(), [opt()]) :: Supervisor.on_start()
  def start_link(address, options) do
    # An atom as any other in Erlang, and not the lack of a name.
    options = Enum.reject(options, &(&1 == {:name, nil}))

    with {:ok, bus} <- :dbus.start_link(address, options) do
      case start_children(bus, options[:name] || address, children(options)) do
        :ok ->
          {:ok, bus}

        {:error, module, reason} ->
          # The caller gets the error, and not the exit of a process it never knew.
          Process.unlink(bus)
          :ok = Supervisor.stop(bus)
          # As `:dbus` says it of the two others.
          {:error, {:shutdown, {:failed_to_start_child, module, reason}}}
      end
    end
  end

  # A connection that watches the bus refuses every export, and has no object to walk down to:
  # `DBus.Tree` would fail there. `DBus.Signals` exports nothing, and sends nothing until a
  # process subscribes.
  defp children(options) do
    if options[:monitor] == true, do: [DBus.Signals], else: [DBus.Tree, DBus.Signals]
  end

  # After the two others under their `:rest_for_one` supervisor, so that they are
  # started again with each new connection.
  #
  # They are given the name of the connection, which outlives a restart when the pid does
  # not. `get_conn/1` cannot be asked for it then: it calls the supervisor, which is busy
  # starting its children.
  defp start_children(bus, instance, children) do
    conn =
      case Connection.registered_name(get_conn(instance)) do
        {:ok, name} -> name
        :error -> nil
      end

    Enum.reduce_while(children, :ok, fn module, :ok ->
      case start_child(bus, module, conn) do
        {:ok, pid} when is_pid(pid) -> {:cont, :ok}
        # It is not started without a connection, which has just ended.
        {:ok, :undefined} -> {:halt, {:error, module, :no_connection}}
        {:error, reason} -> {:halt, {:error, module, reason}}
      end
    end)
  end

  defp start_child(_bus, _module, nil), do: {:error, :no_connection}

  defp start_child(bus, module, conn) do
    bus |> Supervisor.start_child({module, conn}) |> bare_reason()
  end

  # The supervisor gives the child that failed along with the reason, as a record of
  # its own.
  defp bare_reason({:error, {reason, child}}) when elem(child, 0) == :child,
    do: {:error, reason}

  defp bare_reason(result), do: result

  @doc """
  The connection to a bus, or `nil` when there is none at the moment.

  The argument is the name that `start_link/2` was given, or else the address.

  The pid is that of the present connection. Ask for it again rather than keep
  it across a restart.
  """
  @spec get_conn(instance()) :: pid() | nil
  def get_conn(instance), do: instance |> :dbus.get_conn() |> pid_or_nil()

  @doc """
  The proxy of a bus, which the functions of `DBus.Bus` take, or `nil` when
  there is none at the moment. The argument is that of `get_conn/1`.
  """
  @spec get_proxy(instance()) :: pid() | nil
  def get_proxy(instance), do: instance |> :dbus.get_proxy() |> pid_or_nil()

  @doc """
  Have the calling process told of each connection to a bus that was started with
  `reconnect: true`. The argument is that of `get_conn/1`.

  The process receives `{:dbus_up, ref, conn}` when there is a connection: at once if there is
  one now, and then each time that it was lost and is made again. What went with the one before
  is for the process to make again, such as its subscriptions:

      def init(hello) do
        {:ok, up} = DBus.watch(:session)
        {:ok, %{hello: hello, up: up, greeted: nil}}
      end

      def handle_info({:dbus_up, up, _conn}, %{up: up} = state) do
        {:ok, greeted} = DBus.RemoteObject.subscribe(state.hello, Hello.Interface, "Greeted")
        {:noreply, %{state | greeted: greeted}}
      end

  It then goes on when its subscriptions end. A `DBus.Service` does this by itself.

  `ref` is a monitor: `{:DOWN, ref, :process, pid, reason}` says that no other message will come,
  as after `stop/1`. The result is `{:error, :no_reconnect}` for a bus that was started without
  the option, or is not started.
  """
  @spec watch(instance()) :: {:ok, reference()} | {:error, :no_reconnect}
  defdelegate watch(instance), to: :dbus

  @doc """
  Close the connection to a bus. The argument is that of `get_conn/1`.
  """
  @spec stop(instance()) :: :ok
  defdelegate stop(instance), to: :dbus

  # `:dbus` tells a bus that is not started, `:undefined`, from one whose
  # process is `:restarting`. A caller can do no more with the one than with
  # the other: there is nothing to talk to.
  defp pid_or_nil(pid) when is_pid(pid), do: pid
  defp pid_or_nil(_none), do: nil
end
