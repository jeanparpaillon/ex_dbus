defmodule DBus.Server.Testing do
  @moduledoc """
  Runs the handler of a `DBus.Server` module in a test, without a bus.

      test "greets" do
        assert {:reply, ["Hi Ada"], _state} =
                 DBus.Server.Testing.call(Hello.Server, %{greeting: "Hi"}, "SayHello", ["Ada"])
      end

  ## Signals

  A signal that a callback emits (`DBus.Server.emit/3`) is a message to the process that
  runs the test, after the checks that a server makes:

      DBus.Server.Testing.call(Hello.Server, state, "SayHello", ["Ada"])
      assert_received {:dbus_signal, Hello.Interface, "Greeted", ["Ada"]}

  A change of property is one too, after `set/5` as after a `Set`, with bare values:

      assert_received {:dbus_signal, DBus.Interfaces.Properties, "PropertiesChanged",
                       ["org.example.Hello", %{"Greeting" => "Hey"}, []]}

  One that has a destination is `{:dbus_signal, interface, name, args, destination}`.
  """
  alias DBus.Descriptors
  alias DBus.Message
  alias DBus.Server.Dispatch
  alias DBus.Server.Emitter

  require Message

  @type option() ::
          {:interface, String.t()}
          | {:path, String.t()}
          | {:sender, String.t()}
          | {:signature, Message.signature()}

  @type property_option() ::
          {:interface, String.t()} | {:path, String.t()} | {:sender, String.t()}

  @doc """
  Calls a method of a server module, with a given state.

  The call is looked up in the contracts as a server does, then handled in the
  calling process. The result is what the handler returned.

  It is `{:error, name, text, state}`, with the state that was given, for a call
  that the library refuses, for a `DBus.Error` that the handler raised, and for
  any other exception: the caller of a served object gets
  `org.freedesktop.DBus.Error.Failed` then, and the exception is in the log.

  `"Introspect"` is answered as a server does, for an object that has none below it.
  So are the methods of `org.freedesktop.DBus.Properties`, for which `get/4`,
  `get_all/3` and `set/5` are shorter.

  After `{:noreply, state}`, `DBus.Server.reply/2` has no connection to answer on,
  and returns an error.

  Values are returned as they are: whether they fit the contract is seen only
  when a server sends them.

  File descriptors are given to the handler and returned as they are too, and none is
  closed: they are the test's. An object would be given a copy.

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
    types = Message.parse_signature!(signature)
    {args, fds} = Descriptors.take(types, args)

    message =
      opts[:path]
      |> Message.method_call(member,
        interface: opts[:interface],
        signature: types,
        args: args
      )
      |> Message.dbus_message(fds: fds)
      |> deliver(member)

    case Dispatch.resolve(module, nil, message) do
      {:introspect, _call, _fds} ->
        {:reply, Dispatch.introspect(module, []), state}

      {:refused, error, _fds} ->
        {:error, Message.error_name(error), error |> Message.args() |> hd(), state}

      {action, call, _fds} ->
        Emitter.testing(module, opts[:path], fn ->
          Dispatch.run(module, action, %{call | sender: opts[:sender]}, state)
        end)
    end
  end

  @doc """
  Gives a message to `c:DBus.Server.handle_info/2` of a server module.

      assert {:noreply, _state} =
               DBus.Server.Testing.info(Hello.Server, state, {:arrived, "Ada"})

  The result is what the callback returned. Called directly, it could not emit: there is
  no object. An exception is not caught, since it would stop a server.

  `:path` is the only option, as that of `call/5`.
  """
  @spec info(module(), state, msg :: term(), path: String.t()) ::
          {:noreply, state} | {:stop, reason :: term(), state}
        when state: term()
  def info(module, state, msg, opts \\ []) do
    opts = Keyword.validate!(opts, path: "/")
    Emitter.testing(module, opts[:path], fn -> module.handle_info(msg, state) end)
  end

  @doc """
  Reads a property of a server module, as `Get` does.

      assert {:reply, "Hi", _state} =
               DBus.Server.Testing.get(Hello.Server, %{greeting: "Hi"}, "Greeting")

  The result is what the getter returned, or the error that the caller gets, as for
  `call/5`.

  The options are those of `call/5`, without `:signature`. `:interface` is that of the
  property. By default none is named, and the property is found if one contract of the
  server has it.
  """
  @spec get(module(), state, property :: String.t(), [property_option()]) ::
          {:reply, value :: term(), state}
          | {:error, name :: String.t(), text :: String.t(), state}
        when state: term()
  def get(module, state, property, opts \\ []) do
    with {:reply, [variant], state} <- call_properties(module, state, "Get", [property], opts) do
      {:reply, bare(variant), state}
    end
  end

  @doc """
  Reads the properties of a server module, as `GetAll` does.

      assert {:reply, %{"Greeting" => "Hi"}, _state} =
               DBus.Server.Testing.get_all(Hello.Server, %{greeting: "Hi"})

  A property that is not in the map is one that `get/4` gives an error for. The
  options are those of `get/4`. By default no interface is named, and the properties
  are those of all the contracts.
  """
  @spec get_all(module(), state, [property_option()]) ::
          {:reply, %{String.t() => term()}, state}
          | {:error, name :: String.t(), text :: String.t(), state}
        when state: term()
  def get_all(module, state, opts \\ []) do
    with {:reply, [values], state} <- call_properties(module, state, "GetAll", [], opts) do
      {:reply, Map.new(values, fn {name, variant} -> {name, bare(variant)} end), state}
    end
  end

  @doc """
  Writes a property of a server module, as `Set` does.

      assert {:ok, %{greeting: "Hey"}} =
               DBus.Server.Testing.set(Hello.Server, %{greeting: "Hi"}, "Greeting", "Hey")

  The result is what the setter returned, or the error that the caller gets, as for
  `call/5`. It may be the error of the getter, which gives the value to announce: the
  property is then written all the same.

  The options are those of `get/4`, and `:signature`, the type of the value. It is that
  of the contract by default. Another one is how to see a value refused:

      assert {:error, "org.freedesktop.DBus.Error.InvalidArgs", _text, _state} =
               DBus.Server.Testing.set(Hello.Server, state, "Greeting", 3, signature: "i")

  A value that does not fit the signature raises `ArgumentError`, and so does a
  signature that is not one complete type.
  """
  @spec set(module(), state, property :: String.t(), value :: term(), [option()]) ::
          {:ok, state}
          | {:error, name :: String.t(), text :: String.t(), state}
        when state: term()
  def set(module, state, property, value, opts \\ []) do
    {signature, opts} = Keyword.pop(opts, :signature)
    variant = typed_value(module, property, value, signature, opts[:interface] || "")

    with {:reply, [], state} <-
           call_properties(module, state, "Set", [property, variant], opts) do
      {:ok, state}
    end
  end

  # As `typed_args/4`: a property that is not found has no type to give to its value, and
  # is refused before it is looked at.
  defp typed_value(module, property, value, nil, interface) do
    case Dispatch.lookup_property(module, interface, property) do
      {:ok, _interface, found} -> Message.dbus_variant(type: found.dbus_type, value: value)
      {:error, _reason} -> Message.dbus_variant(type: :string, value: "")
    end
  end

  defp typed_value(_module, property, value, signature, _interface) do
    case Message.parse_signature!(signature) do
      [type] ->
        Message.dbus_variant(type: type, value: value)

      _types ->
        raise ArgumentError,
              "the value of #{property} has one complete type, got: #{inspect(signature)}"
    end
  end

  # The interface of the property is an argument, and not that of the call.
  defp call_properties(module, state, member, args, opts) do
    opts = Keyword.validate!(opts, [:path, :sender, interface: ""])
    {interface, opts} = Keyword.pop!(opts, :interface)
    opts = [interface: "org.freedesktop.DBus.Properties"] ++ opts
    call(module, state, member, [interface | args], opts)
  end

  defp bare(Message.dbus_variant(value: value)), do: value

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
    fds = Message.dbus_message(message, :fds)
    {:ok, [delivered], "", []} = :dbus_marshaller.unmarshal_data(binary, fds)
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
