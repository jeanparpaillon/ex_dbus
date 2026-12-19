defmodule DBus.Server.Testing do
  @moduledoc """
  Runs the handler of a `DBus.Server` module in a test, without a bus.

      test "greets" do
        assert {:reply, ["Hi Ada"], _state} =
                 DBus.Server.Testing.call(Hello.Server, %{greeting: "Hi"}, "SayHello", ["Ada"])
      end
  """
  alias DBus.Message
  alias DBus.Server.Dispatch

  @type option() ::
          {:interface, String.t()}
          | {:path, String.t()}
          | {:sender, String.t()}
          | {:signature, Message.signature()}

  @doc """
  Calls a method of a server module, with a given state.

  The call is looked up in the contracts as a server does, then handled in the
  calling process. The result is what the handler returned.

  It is `{:error, name, text, state}`, with the state that was given, for a call
  that the library refuses, for a `DBus.Error` that the handler raised, and for
  any other exception: the caller of a served object gets
  `org.freedesktop.DBus.Error.Failed` then, and the exception is in the log.

  `"Introspect"` is answered as a server does, for an object that has none below it.

  After `{:noreply, state}`, `DBus.Server.reply/2` has no connection to answer on,
  and returns an error.

  Values are returned as they are: whether they fit the contract is seen only
  when a server sends them.

  Options:

    * `:interface` - the interface the call names. By default it names none, and
      is resolved if one interface of the server has the method;
    * `:path` - the object path, `"/"` by default;
    * `:sender` - the unique name of the caller, `":1.0"` by default;
    * `:signature` - the types of the arguments, those of the contract by default.
      Another one is how to see a call refused.

  Arguments that do not fit the signature raise `ArgumentError`: no caller could
  send them.
  """
  @spec call(module(), state, member :: String.t(), args :: [term()], [option()]) ::
          {:reply, values :: [term()], state}
          | {:error, name :: String.t(), text :: String.t(), state}
          | {:noreply, state}
        when state: term()
  def call(module, state, member, args, opts \\ []) do
    opts = Keyword.validate!(opts, [:interface, :signature, path: "/", sender: ":1.0"])
    {signature, args} = typed_args(module, member, args, opts)

    message =
      opts[:path]
      |> Message.method_call(member,
        interface: opts[:interface],
        signature: signature,
        args: args
      )
      |> deliver(member)

    case Dispatch.resolve(module, nil, message) do
      {:ok, call, _fds} ->
        Dispatch.handle(module, %{call | sender: opts[:sender]}, state)

      {:introspect, _call, _fds} ->
        {:reply, Dispatch.introspect(module, []), state}

      {:refused, error, _fds} ->
        {:error, Message.error_name(error), error |> Message.args() |> hd(), state}
    end
  end

  # A method that is not found has no types to give to its arguments, and is
  # refused before they are looked at.
  defp typed_args(module, member, args, opts) do
    case {opts[:signature], Dispatch.lookup(module, opts[:interface], member)} do
      {nil, {:ok, _interface, method}} -> {method.in_signature, args}
      {nil, {:error, _reason}} -> {"", []}
      {signature, _found} -> {signature, args}
    end
  end

  # Over the wire and back, so that the handler gets what it would from a
  # connection: a variant, for one, is then its bare value.
  defp deliver(message, member) do
    binary = :dbus_marshaller.marshal_message(:dbus_message.set_serial(1, message))
    {:ok, [delivered], ""} = :dbus_marshaller.unmarshal_data(binary)
    delivered
  rescue
    ErlangError ->
      reraise ArgumentError,
              [
                message:
                  "the arguments #{inspect(Message.args(message))} of #{member} do not fit " <>
                    "the signature #{inspect(Message.signature(message))}"
              ],
              __STACKTRACE__
  end
end
