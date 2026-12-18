defmodule DBus.Server.Dispatch do
  @moduledoc false
  # What a server does with a call, without a process nor a connection:
  # `DBus.Server` sends and closes what these functions return, and
  # `DBus.Server.Testing` runs them without a bus.

  alias DBus.Call
  alias DBus.Interface
  alias DBus.Interface.Method
  alias DBus.Message

  require Logger
  require Message

  @failed "org.freedesktop.DBus.Error.Failed"
  @unknown_method "org.freedesktop.DBus.Error.UnknownMethod"
  @invalid_args "org.freedesktop.DBus.Error.InvalidArgs"

  @type refusal() ::
          :unknown_interface
          | :unknown_method
          | {:ambiguous, interfaces :: [String.t()]}

  @doc """
  Looks a call up in the contracts of a server module.

  `{:ok, call, fds}` is a call for the handler, and `{:refused, error, fds}` one
  that is answered with `error` and that the handler does not see. `fds` are the
  descriptors that came with the message and that nobody will read: the caller
  closes them.
  """
  @spec resolve(module(), DBus.Connection.connection() | nil, Message.t()) ::
          {:ok, Call.t(), fds :: [non_neg_integer()]}
          | {:refused, error :: Message.t(), fds :: [non_neg_integer()]}
  def resolve(module, conn, message) do
    member = Message.member(message)

    with {:ok, interface, method} <- lookup(module, Message.interface(message), member),
         :ok <- check_signature(message, interface, method) do
      {message, unclaimed} = split_fds(message, method)

      call = %Call{
        sender: Message.sender(message),
        path: Message.path(message),
        interface: interface,
        member: member,
        message: message,
        conn: conn,
        method: method
      }

      {:ok, call, unclaimed}
    else
      {:error, reason} ->
        {:refused, refusal(message, reason), Message.dbus_message(message, :fds)}
    end
  end

  @doc """
  Finds a method in the contracts of a server module.

  `INTERFACE` is optional in a method call. Without it, the method is the one
  declared interface that has the member: with several, none runs by accident.
  """
  @spec lookup(module(), interface :: String.t() | nil, member :: String.t()) ::
          {:ok, interface :: String.t(), Method.t()} | {:error, refusal()}
  def lookup(module, nil, member) do
    found =
      for interface <- module.__dbus_interfaces__(),
          {:ok, method} <- [Interface.fetch_method(interface, member)],
          do: {interface.__dbus_interface__().name, method}

    case found do
      [{name, method}] -> {:ok, name, method}
      [] -> {:error, :unknown_method}
      several -> {:error, {:ambiguous, Enum.map(several, &elem(&1, 0))}}
    end
  end

  def lookup(module, name, member) do
    case Enum.find(module.__dbus_interfaces__(), &(&1.__dbus_interface__().name == name)) do
      nil ->
        {:error, :unknown_interface}

      interface ->
        case Interface.fetch_method(interface, member) do
          {:ok, method} -> {:ok, name, method}
          :error -> {:error, :unknown_method}
        end
    end
  end

  @doc """
  Runs the handler of a server module on a call, and returns what to answer.

  An exception is an answer too, with the state as it was before the call. That
  of a `DBus.Error` is the error it stands for. Any other is logged, and the
  caller is told nothing of it: it may say more than a caller should read. An
  `exit` and a `throw` are not caught.
  """
  @spec handle(module(), Call.t(), state) ::
          {:reply, values :: [term()], state}
          | {:error, name :: String.t(), text :: String.t(), state}
          | {:noreply, state}
        when state: term()
  def handle(module, %Call{} = call, state) do
    call.member
    |> module.handle_method(Message.args(call.message), call, state)
    |> check_return!(module)
  rescue
    exception ->
      case DBus.Error.fetch(exception) do
        {:ok, name, text} ->
          {:error, name, text, state}

        :error ->
          log_exception(call, exception, __STACKTRACE__)
          {:error, @failed, "The method call failed.", state}
      end
  end

  @doc """
  Builds the reply to a call, whose types are the `:out` arguments of the method.
  """
  @spec reply(Call.t(), values :: [term()]) :: Message.t()
  def reply(%Call{} = call, values) do
    Message.method_return(call.message, call.method.out_types, values)
  end

  defp check_return!({:reply, values, _state} = reply, _module) when is_list(values), do: reply
  defp check_return!({:noreply, _state} = noreply, _module), do: noreply

  defp check_return!({:error, name, text, _state} = error, _module) when is_binary(text) do
    DBus.Error.check_name!(name)
    error
  end

  defp check_return!(other, module) do
    raise "#{inspect(module)}.handle_method/4 must return {:reply, values, state} with a list " <>
            "of values, {:error, name, message, state} or {:noreply, state}, " <>
            "got: #{inspect(other)}"
  end

  # `crash_reason` is the key of Logger that the tools that collect errors read.
  defp log_exception(call, exception, stacktrace) do
    # credo:disable-for-next-line Credo.Check.Warning.MissedMetadataKeyInLoggerConfig
    Logger.error(
      "The handler of #{call.interface}.#{call.member} on #{call.path} raised\n" <>
        Exception.format(:error, exception, stacktrace),
      crash_reason: {exception, stacktrace}
    )
  end

  defp check_signature(message, interface, method) do
    case Message.signature(message) do
      signature when signature == method.in_signature -> :ok
      signature -> {:error, {:invalid_args, signature, interface, method}}
    end
  end

  # A contract without `h` gives its handler no index to read a descriptor with.
  # `h` is in a signature for nothing else than a descriptor, at any depth.
  defp split_fds(message, method) do
    if String.contains?(method.in_signature, "h") do
      {message, []}
    else
      # They are about to be closed, and their numbers to be used again: the
      # handler must not find them in the message.
      {Message.dbus_message(message, fds: []), Message.dbus_message(message, :fds)}
    end
  end

  defp refusal(message, :unknown_interface), do: :dbus_error.unknown_interface(message)
  defp refusal(message, :unknown_method), do: :dbus_error.unknown_method(message)

  defp refusal(message, {:ambiguous, interfaces}) do
    Message.error(
      message,
      @unknown_method,
      "Method '#{Message.member(message)}' is in several interfaces, the call must name one: " <>
        Enum.map_join(interfaces, ", ", &"'#{&1}'") <> "."
    )
  end

  # The text is sd-bus's.
  defp refusal(message, {:invalid_args, signature, interface, method}) do
    Message.error(
      message,
      @invalid_args,
      "Invalid arguments '#{signature}' to call #{interface}.#{method.name}(), " <>
        "expecting '#{method.in_signature}'."
    )
  end
end
