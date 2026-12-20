defmodule DBus do
  @moduledoc """
  The connection to a D-Bus bus: the entry point of this library.

  `start_link/2` starts a supervisor with four processes: the connection
  (`DBus.Connection`), the proxy of the bus itself (`DBus.Bus`), through which
  names are requested and match rules added, one that answers on the paths
  above the objects that the application serves, and one that gives each process
  the signals it asked for. Put it in a supervision tree, ahead of what uses the
  bus:

      children = [
        {DBus, [:session]}
      ]

  The other processes find the first two by the address they were started with:

      conn = DBus.get_conn(:session)
      bus = DBus.get_proxy(:session)

  When the connection is lost, all are started again, under new pids. Names,
  exports and match rules go with the connection.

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

  @type opt() :: {:name, atom()} | {:auth_ctx, map()}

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
    * `:auth_ctx` - that of `:dbus_connection.start_link/2`.

  One connection can be started per name, and one per address without a name: a second one
  gets `{:error, {:already_started, pid}}`.
  """
  @spec start_link(address(), [opt()]) :: Supervisor.on_start()
  def start_link(address, options) do
    # An atom as any other in Erlang, and not the lack of a name.
    options = Enum.reject(options, &(&1 == {:name, nil}))

    with {:ok, bus} <- :dbus.start_link(address, options) do
      case start_children(bus, options[:name] || address) do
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

  # After the two others under their `:rest_for_one` supervisor, so that they are
  # started again with each new connection.
  #
  # They are given the name of the connection, which outlives a restart when the pid does
  # not. `get_conn/1` cannot be asked for it then: it calls the supervisor, which is busy
  # starting its children.
  defp start_children(bus, instance) do
    conn =
      case Connection.registered_name(get_conn(instance)) do
        {:ok, name} -> name
        :error -> nil
      end

    Enum.reduce_while([DBus.Tree, DBus.Signals], :ok, fn module, :ok ->
      case start_child(bus, module, conn) do
        {:ok, _pid} -> {:cont, :ok}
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
