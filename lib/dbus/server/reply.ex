defmodule DBus.Server.Reply do
  @moduledoc false
  # What a process that serves a path sends and closes: `DBus.Server` for an object,
  # and `DBus.Tree` above the objects.
  #
  # The connection may end at any moment. Nobody is left to answer then, so no
  # function here exits because of it.

  alias DBus.Connection
  alias DBus.Message
  alias DBus.Server.Dispatch

  require Logger
  require Message

  @failed "org.freedesktop.DBus.Error.Failed"

  @doc """
  Sends the reply to a call.

  The caller is owed an answer, also when the one it should get does not marshal.
  Nothing was sent then, so the second reply is the only one.
  """
  @spec send(Connection.connection(), call :: Message.t(), reply :: Message.t()) :: :ok
  def send(conn, message, reply) do
    case try_send(conn, message, reply) do
      :ok ->
        :ok

      {:error, reason} ->
        log_unsent(message, reason)

        _ =
          try_send(conn, message, Message.error(message, @failed, "The reply could not be sent."))

        :ok

      {:exit, reason} ->
        log_unsent(message, reason)
    end
  end

  @doc """
  Sends the reply to a call, or says why it could not be.
  """
  @spec try_send(Connection.connection(), call :: Message.t(), reply :: Message.t()) ::
          :ok | {:error, term()} | {:exit, term()}
  def try_send(conn, message, reply) do
    Connection.reply(conn, message, reply)
  catch
    :exit, reason -> {:exit, reason}
  end

  @doc """
  Runs what a call was found to be, as `DBus.Server.Dispatch.run/4` does, sends the
  answer, and returns the new state.

  The file descriptors that the handler was given are closed, and those that it returned,
  whatever becomes of the call.
  """
  @spec run(module(), Dispatch.action(), DBus.Call.t(), state) :: state when state: term()
  def run(module, action, call, state) do
    case Dispatch.run(module, action, call, state) do
      {:reply, values, state} ->
        reply = Dispatch.reply(call, values)
        send(call.conn, call.message, reply)
        # Sending one gives a copy. The handler may return one that it was given, or the
        # same one twice: a number is closed once, since another file may have it next.
        close(Enum.uniq(Message.dbus_message(reply, :fds)) -- Dispatch.given(action))
        state

      {:error, name, text, state} ->
        send(call.conn, call.message, Message.error(call.message, name, text))
        state

      {:noreply, state} ->
        state
    end
  after
    # Also when the handler exits or throws, which stops the server and not the VM.
    close(Dispatch.given(action))
  end

  @doc """
  Answers `Introspect` for a module that has contracts, with the names below it.
  """
  @spec introspect(module(), DBus.Call.t(), children :: [String.t()]) :: :ok
  def introspect(module, call, children) do
    values = Dispatch.introspect(module, children)
    send(call.conn, call.message, Dispatch.reply(call, values))
  end

  @doc """
  The names of what is exported below the path of a call.

  Only the connection knows what the other processes export. `:error` says that it
  has ended, and that the call is not answered.
  """
  @spec children(Connection.connection(), call :: Message.t()) :: {:ok, [String.t()]} | :error
  def children(conn, message) do
    {:ok, Connection.children(conn, Message.path(message))}
  catch
    :exit, reason ->
      log_unsent(message, reason)
      :error
  end

  @doc """
  Closes file descriptors that nobody will use.
  """
  @spec close([non_neg_integer()]) :: :ok
  def close(fds), do: Enum.each(fds, &:dbus_fd.close/1)

  defp log_unsent(message, reason) do
    Logger.error(
      "The reply to #{Message.interface(message)}.#{Message.member(message)} " <>
        "on #{Message.path(message)} could not be sent: #{inspect(reason)}"
    )
  end
end
