defmodule DBus do
  @moduledoc """
  The connection to a D-Bus bus: the entry point of this library.

  `start_link/2` starts a supervisor with two processes: the connection
  (`DBus.Connection`), and the proxy of the bus itself (`DBus.Bus`), through
  which names are requested and match rules added. Put it in a supervision
  tree, ahead of what uses the bus:

      children = [
        {DBus, [:session]}
      ]

  The other processes find the two by the address they were started with:

      conn = DBus.get_conn(:session)
      bus = DBus.get_proxy(:session)

  When the connection is lost, both are started again, under new pids. Names,
  exports and match rules go with the connection.

  It is `:dbus`, of erlang-dbus, for Elixir.
  """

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

  @type opt() :: {:auth_ctx, map()}

  @doc """
  The specification that starts a bus under a supervisor.

  The argument is the list of those of `start_link/2`: `{DBus, [:session]}`.
  """
  def child_spec(args) do
    %{
      id: __MODULE__,
      start: {__MODULE__, :start_link, args}
    }
  end

  @doc """
  Connect to a bus, with no option. See `start_link/2`.
  """
  @spec start_link(address()) :: Supervisor.on_start()
  defdelegate start_link(address), to: :dbus

  @doc """
  Connect to a bus.

  When it returns, the connection is authenticated and has its unique name. One
  connection can be started per address: a second one gets
  `{:error, {:already_started, pid}}`.
  """
  @spec start_link(address(), [opt()]) :: Supervisor.on_start()
  defdelegate start_link(address, options), to: :dbus

  @doc """
  The connection to a bus, or `nil` when there is none at the moment.

  The pid is that of the present connection. Ask for it again rather than keep
  it across a restart.
  """
  @spec get_conn(address()) :: pid() | nil
  def get_conn(address), do: address |> :dbus.get_conn() |> pid_or_nil()

  @doc """
  The proxy of a bus, which the functions of `DBus.Bus` take, or `nil` when
  there is none at the moment.
  """
  @spec get_proxy(address()) :: pid() | nil
  def get_proxy(address), do: address |> :dbus.get_proxy() |> pid_or_nil()

  @doc """
  Close the connection to a bus.
  """
  @spec stop(address()) :: :ok
  defdelegate stop(address), to: :dbus

  # `:dbus` tells a bus that is not started, `:undefined`, from one whose
  # process is `:restarting`. A caller can do no more with the one than with
  # the other: there is nothing to talk to.
  defp pid_or_nil(pid) when is_pid(pid), do: pid
  defp pid_or_nil(_none), do: nil
end
