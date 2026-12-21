defmodule DBus.Tree do
  @moduledoc false
  # Answers on the paths above the objects, for a tool to walk down from `/` to each
  # of them: `/`, `/org` and `/org/example` for an object at `/org/example/Hello`.
  #
  # There is one per connection, which `DBus.start_link/2` starts, and not one per
  # service: two services may share a connection, and these paths with it. It holds
  # the subtree at `/`, which the connection uses only for a path that no other
  # process exports.
  #
  # It does not watch the connection: it is started after it under a `:rest_for_one`
  # supervisor, which stops it and starts it again with the connection. While the bus is away, with
  # the option `:reconnect`, that supervisor starts it without one, and is told `:ignore`.

  use GenServer

  alias DBus.Connection
  alias DBus.Message
  alias DBus.Server.Dispatch
  alias DBus.Server.Reply

  require Message

  @doc """
  Starts it on a connection, given by its registered name: the pid is not the same
  once the supervisor has started both again.
  """
  @spec start_link(conn :: atom()) :: GenServer.on_start()
  def start_link(conn), do: GenServer.start_link(__MODULE__, conn)

  # A path above the objects is an object that has no contract of its own, and gets
  # its answers from `DBus.Server.Dispatch` as any other.
  def __dbus_interfaces__, do: []

  @impl GenServer
  def init(conn) do
    case Connection.export(conn, "/", [:subtree]) do
      :ok -> {:ok, nil}
      {:error, reason} -> {:stop, reason}
    end
  catch
    # There is no connection, or it has just ended. The supervisor is to go on.
    :exit, _reason -> :ignore
  end

  @impl GenServer
  def handle_info({:dbus, conn, :method_call, _serial, message}, state) do
    case Reply.children(conn, message) do
      {:ok, []} ->
        Reply.close(Message.dbus_message(message, :fds))
        Reply.send(conn, message, :dbus_error.unknown_object(message))

      {:ok, children} ->
        answer(conn, message, children)

      :error ->
        Reply.close(Message.dbus_message(message, :fds))
    end

    {:noreply, state}
  end

  def handle_info(_msg, state), do: {:noreply, state}

  defp answer(conn, message, children) do
    case Dispatch.resolve(__MODULE__, conn, message) do
      {:introspect, call, unclaimed} ->
        Reply.close(unclaimed)
        Reply.introspect(__MODULE__, call, children)

      {:refused, error, unclaimed} ->
        Reply.close(unclaimed)
        Reply.send(conn, message, error)

      # `GetAll`, of no property.
      {action, call, unclaimed} ->
        Reply.close(unclaimed)
        Reply.run(__MODULE__, action, call, nil)
    end
  end
end
