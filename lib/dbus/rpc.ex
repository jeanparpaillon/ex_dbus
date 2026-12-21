defmodule DBus.RPC do
  @moduledoc """
  Calls a method with a message built by hand, and waits for its reply.

  `DBus.RemoteObject` does it from a contract. This is for what has none.

  The call is made in the process that calls, which waits for the reply: 5 seconds, unless
  a timeout is given.

  The reply to a call to a unique name, or to the bus, comes from the one it was made to,
  or from the bus. **That of a call to a well-known name comes from any client** that gives
  its serial: "Who answers" in `DBus.RemoteObject` says how to call the owner instead.

  It is `:dbus_rpc`, of erlang-dbus, for Elixir.
  """
  alias DBus.{Connection, Message}

  @doc """
  Calls a method, and returns the body of its reply. See `call/3`.
  """
  defdelegate call(conn, request), to: :dbus_rpc

  @doc """
  Calls a method, and returns the body of its reply, as `DBus.Message.body/1` gives it.

  The file descriptors of the reply are closed.
  """
  defdelegate call(conn, request, timeout), to: :dbus_rpc

  @doc """
  Calls a method, and returns the message that answers it. See `call_message/3`.
  """
  @spec call_message(Connection.connection() | nil, Message.t()) ::
          {:ok, Message.t()} | :ok | {:error, term()}
  defdelegate call_message(conn, request), to: :dbus_rpc

  @doc """
  Calls a method, and returns the message that answers it.

  `DBus.Message.args/1` reads the values, and `DBus.Message.fd/2` the file descriptor that
  an `h` stands for. The descriptors are the caller's, which closes them with
  `:dbus_fd.close/1`.

  It returns `:ok`, without waiting, for a call built with `no_reply_expected: true`.
  `{:error, reason}` is `{name, text}`, or `name` alone, for an error that the peer
  answered with, `:timeout`, `{:connection_down, reason}`, or the reason why the call was
  not sent.
  """
  @spec call_message(Connection.connection() | nil, Message.t(), timeout()) ::
          {:ok, Message.t()} | :ok | {:error, term()}
  defdelegate call_message(conn, request, timeout), to: :dbus_rpc
end
