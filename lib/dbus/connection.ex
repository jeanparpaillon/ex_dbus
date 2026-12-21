defmodule DBus.Connection do
  @moduledoc """
  A connection to a D-Bus peer, which is a bus in most cases.

  `DBus` starts one and gives its pid: `DBus.get_conn/1`.

  What the peer sends is delivered as `{:dbus, conn, type, serial, message}`:

    * a reply, to the process that sent the call, which need not subscribe;
    * a method call, to the process that exported its path (`export/3`), and to
      no other;
    * a signal, to every process that called `subscribe/1`. So does a method call on
      a connection that watches the bus, and the reply to a call of another client.

  It is `:dbus_connection`, of erlang-dbus, for Elixir.
  """
  alias DBus.Message

  @type connection :: GenServer.server()

  @typedoc """
  `:subtree` exports a path with every path below it.
  """
  @type export_opt :: :subtree

  def child_spec(opts) do
    %{
      id: DBus.Connection,
      start: {DBus.Connection, :start_link, opts}
    }
  end

  defdelegate start_link(addresses), to: :dbus_connection

  @doc """
  Connect to a peer, and authenticate.

  `DBus.start_link/2` does it, and is the one to use: this is for a peer that is no bus,
  or for a test. `addresses` is what `:dbus_address.parse/1` returns.

  Options:

    * `monitor: true` - the connection watches a bus, and serves nothing: it answers no
      method call, gives each to the processes that called `subscribe/1`, and refuses
      `export/3` with `{:error, :monitor}`. `DBus` says more, in "Watching a bus";
    * `auth_ctx: map` - what the mechanisms of authentication are given.
  """
  defdelegate start_link(addresses, options), to: :dbus_connection

  defdelegate stop(conn), to: :dbus_connection

  defdelegate get_guid(conn), to: :dbus_connection

  @doc """
  Have the calling process receive the signals.

  They are those of every match rule of the connection, whoever added it, and the
  process closes the file descriptors that come with them. For the signals of one
  object, use `DBus.RemoteObject.subscribe/3`.

  On a connection started with `monitor: true`, the process also receives every method
  call, whoever it is for, and the replies to the calls of other clients. It answers
  none of them: the caller would get its answer beside that of the one it called, and
  after `BecomeMonitor` the bus closes the connection.
  """
  defdelegate subscribe(conn), to: :dbus_connection

  @doc false
  # The name that `DBus.start_link/2` gave to a connection, `nil` for one that has none, or
  # `:error` for one that has ended.
  @spec registered_name(pid() | nil) :: {:ok, atom()} | :error
  def registered_name(nil), do: :error
  def registered_name(conn) when node(conn) != node(), do: {:ok, nil}

  def registered_name(conn) do
    case Process.info(conn, :registered_name) do
      {:registered_name, name} when is_atom(name) -> {:ok, name}
      {:registered_name, []} -> {:ok, nil}
      nil -> :error
    end
  end

  @doc """
  Export an object path: see `export/3`.
  """
  @spec export(connection(), path :: String.t()) ::
          :ok | {:error, :dbus_connection.export_error()}
  defdelegate export(conn, path), to: :dbus_connection

  @doc """
  Have the calling process receive the method calls to an object path.

  It receives all of them, and answers each with `reply/3`. With `[:subtree]`
  it also receives the calls to the paths below, except those another process
  exported.

  A path has one process: a second one gets `{:error, {:already_exported, pid}}`.
  On a connection that `DBus` started, the subtree at `/` is taken, by the process
  that answers on the paths above the objects. An object at `/`, and a subtree at any
  other path, can be exported.

  The export lasts as long as the process and as the connection.

  Export the objects first and request the name last: in the other order, a
  peer that sees the name can call an object that is not there yet.
  """
  @spec export(connection(), path :: String.t(), [export_opt()]) ::
          :ok | {:error, :dbus_connection.export_error()}
  defdelegate export(conn, path, options), to: :dbus_connection

  @doc """
  Stop receiving the method calls to a path the calling process exported.
  """
  @spec unexport(connection(), path :: String.t()) :: :ok | {:error, :not_exported}
  defdelegate unexport(conn, path), to: :dbus_connection

  @doc """
  The names of what is exported below an object path: the next element of the path
  of each, sorted.

      iex> DBus.Connection.children(conn, "/org/example")
      ["Hello"]

  Whichever process exported them counts. The path itself need not be exported.
  """
  @spec children(connection(), path :: String.t()) :: [String.t()]
  defdelegate children(conn, path), to: :dbus_connection

  @doc """
  Send a message.

  Answer a method call with `reply/3` instead, which does not send a reply the
  caller asked not to get.
  """
  defdelegate send(conn, message), to: :dbus_connection

  @doc """
  Answer `call` with `reply`, a method return or an error.

  Nothing is sent, and the result is `:ok`, when the call is flagged
  `NO_REPLY_EXPECTED`. Any process can answer, at any time, if it has the call.
  """
  @spec reply(connection(), call :: Message.t(), reply :: Message.t()) ::
          :ok | {:error, term()}
  defdelegate reply(conn, call, reply), to: :dbus_connection
end
