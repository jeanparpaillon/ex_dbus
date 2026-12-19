defmodule DBus.Server.Dispatch do
  @moduledoc false
  # What a server does with a call, without a process nor a connection:
  # `DBus.Server.Reply` sends and closes what these functions return, and
  # `DBus.Server.Testing` runs them without a bus.

  alias DBus.Call
  alias DBus.Descriptors
  alias DBus.Interface
  alias DBus.Interface.Method
  alias DBus.Interface.Property
  alias DBus.Interface.Signal
  alias DBus.Interfaces.Introspectable
  alias DBus.Interfaces.Peer
  alias DBus.Interfaces.Properties
  alias DBus.Introspection
  alias DBus.Message
  alias DBus.Server.Emitter

  require Logger
  require Message

  @failed "org.freedesktop.DBus.Error.Failed"
  @unknown_interface "org.freedesktop.DBus.Error.UnknownInterface"
  @unknown_method "org.freedesktop.DBus.Error.UnknownMethod"
  @unknown_property "org.freedesktop.DBus.Error.UnknownProperty"
  @property_read_only "org.freedesktop.DBus.Error.PropertyReadOnly"
  @access_denied "org.freedesktop.DBus.Error.AccessDenied"
  @invalid_args "org.freedesktop.DBus.Error.InvalidArgs"

  # What every object has besides its own interfaces, in the order of its XML. The
  # connection answers `Peer`, whose calls never come here.
  @answered [Introspectable, Properties]
  @standard @answered ++ [Peer]
  @introspectable Introspectable.__dbus_interface__().name
  @properties Properties.__dbus_interface__().name

  @type refusal() ::
          :unknown_interface
          | :unknown_method
          | {:ambiguous, interfaces :: [String.t()]}

  @typedoc """
  What a call is answered with: the handler, with the arguments and the file descriptors
  that are among them, the XML of the object, the getters of one property or of several,
  each with the name of its interface, or the setter of one, with the bare value.
  """
  @type action() ::
          {:method, args :: [term()], given :: [:dbus_fd.fd()]}
          | :introspect
          | {:get, Property.t()}
          | {:get_all, [{interface :: String.t(), Property.t()}]}
          | {:set, Property.t(), value :: term()}

  @doc """
  Looks a call up in the contracts of a server module.

  `{{:method, args, given}, call, fds}` is a call for the handler, and it does not see the
  others. `{:introspect, call, fds}` is answered with `introspect/2`,
  `{:refused, error, fds}` with `error`, and any other action with `run/4`, as that of the
  handler is. `fds` are the descriptors that came with the message and that nobody will
  read: the caller closes them, and those of `given` once the call is answered.
  """
  @spec resolve(module(), DBus.Connection.connection() | nil, Message.t()) ::
          {action(), Call.t(), fds :: [non_neg_integer()]}
          | {:refused, error :: Message.t(), fds :: [non_neg_integer()]}
  def resolve(module, conn, message) do
    member = Message.member(message)

    with {:ok, interface, method} <- lookup(module, Message.interface(message), member),
         :ok <- check_signature(message, interface, method),
         {:ok, action, interface} <- action(module, interface, method, message) do
      call = %Call{
        sender: Message.sender(message),
        path: Message.path(message),
        interface: interface,
        member: member,
        # Its descriptors are in the arguments, or about to be closed, and their numbers to
        # be used again: the handler must not find them here.
        message: Message.dbus_message(message, fds: []),
        conn: conn,
        method: method
      }

      {action, call, Message.dbus_message(message, :fds) -- given(action)}
    else
      {:error, reason} ->
        {:refused, refusal(message, reason), Message.dbus_message(message, :fds)}
    end
  end

  # With the interface that `call.interface` is: for a getter or a setter, that of the
  # property.
  defp action(_module, @introspectable, %Method{name: "Introspect"}, _message) do
    {:ok, :introspect, @introspectable}
  end

  defp action(module, @properties, %Method{name: "Get"}, message) do
    [interface, name] = Message.args(message)

    with {:ok, interface, property} <- fetch_readable(module, interface, name) do
      {:ok, {:get, property}, interface}
    end
  end

  defp action(module, @properties, %Method{name: "GetAll"}, message) do
    [interface] = Message.args(message)

    with {:ok, properties} <- readable(module, interface) do
      {:ok, {:get_all, properties}, @properties}
    end
  end

  # The type of the value is in the typed arguments, and nowhere else: the signature of
  # the message says `v`, and the bare value may be of several types.
  defp action(module, @properties, %Method{name: "Set"}, message) do
    [interface, name, value] = Message.args(message)
    [_interface, _name, Message.dbus_variant(type: type)] = Message.typed_args(message)

    with {:ok, interface, property} <- fetch_writable(module, interface, name),
         :ok <- check_type(type, interface, property) do
      {:ok, {:set, property, value}, interface}
    end
  end

  defp action(_module, interface, method, message) do
    fds = Message.dbus_message(message, :fds)

    case Descriptors.put(method.in_types, Message.args(message), fds) do
      {:ok, args, given} -> {:ok, {:method, args, given}, interface}
      {:error, {:bad_fd_index, index}} -> {:error, {:bad_fd_index, index, interface, method}}
    end
  end

  @doc """
  The file descriptors that an action gives to a handler.
  """
  @spec given(action()) :: [:dbus_fd.fd()]
  def given({:method, _args, given}), do: given
  def given(_action), do: []

  @doc """
  Finds a method in the contracts of a server module.

  `INTERFACE` is optional in a method call. Without it, the method is the one
  declared interface that has the member: with several, none runs by accident.
  The contracts of the application come before `Introspectable` and `Properties`,
  which answer such a call only if none of them has the member.
  """
  @spec lookup(module(), interface :: String.t() | nil, member :: String.t()) ::
          {:ok, interface :: String.t(), Method.t()} | {:error, refusal()}
  def lookup(module, nil, member) do
    with {:error, :not_found} <- search(module.__dbus_interfaces__(), &fetch_method(&1, member)),
         {:error, :not_found} <- search(@answered, &fetch_method(&1, member)) do
      {:error, :unknown_method}
    end
  end

  def lookup(module, name, member) do
    with {:ok, interface} <- find_interface(module.__dbus_interfaces__() ++ @answered, name),
         {:error, :not_found} <- search([interface], &fetch_method(&1, member)) do
      {:error, :unknown_method}
    end
  end

  defp fetch_method(interface, member), do: Interface.fetch_method(interface, member)

  @doc """
  Finds a signal in a contract of a server module, which is named by its module.
  """
  @spec fetch_signal(module(), interface :: module(), name :: String.t()) ::
          {:ok, Signal.t()}
          | {:error, {:unknown_interface, module()} | {:unknown_signal, String.t()}}
  def fetch_signal(module, interface, name) do
    with :ok <- check_declared(module, interface) do
      case Interface.fetch_signal(interface, name) do
        {:ok, signal} -> {:ok, signal}
        :error -> {:error, {:unknown_signal, name}}
      end
    end
  end

  @doc """
  Says what to tell of properties that have new values, from the policy of each: the
  values to send, as variants, and the names to send without their value.

  A property that says nothing is in neither. If one of the names cannot be announced,
  none is.
  """
  @spec changes(module(), interface :: module(), values :: %{String.t() => term()}) ::
          {:ok, changed :: %{String.t() => term()}, invalidated :: [String.t()]}
          | {:error,
             {:unknown_interface, module()}
             | {:unknown_property, String.t()}
             | {:constant_property, String.t()}}
  def changes(module, interface, values) do
    with :ok <- check_declared(module, interface),
         properties = interface.__dbus_interface__().properties,
         :ok <- check_changing(properties, Map.keys(values)) do
      given = Enum.filter(properties, &is_map_key(values, &1.name))

      changed =
        for %Property{emits_changed: true} = property <- given,
            into: %{},
            do: {property.name, variant(property, values[property.name])}

      {:ok, changed, for(%Property{emits_changed: :invalidates} = p <- given, do: p.name)}
    end
  end

  defp check_changing(properties, names) do
    Enum.find_value(names, :ok, fn name ->
      case Enum.find(properties, &(&1.name == name)) do
        nil -> {:error, {:unknown_property, name}}
        %Property{emits_changed: :const} -> {:error, {:constant_property, name}}
        _property -> nil
      end
    end)
  end

  defp check_declared(module, interface) do
    if interface in module.__dbus_interfaces__(),
      do: :ok,
      else: {:error, {:unknown_interface, interface}}
  end

  # Finds the one interface that has a member, be it a method or a property.
  defp search(interfaces, fetch) do
    found =
      for interface <- interfaces,
          {:ok, member} <- [fetch.(interface)],
          do: {interface.__dbus_interface__().name, member}

    case found do
      [{name, member}] -> {:ok, name, member}
      [] -> {:error, :not_found}
      several -> {:error, {:ambiguous, Enum.map(several, &elem(&1, 0))}}
    end
  end

  defp find_interface(interfaces, name) do
    case Enum.find(interfaces, &(&1.__dbus_interface__().name == name)) do
      nil -> {:error, :unknown_interface}
      interface -> {:ok, interface}
    end
  end

  # A property is named by the arguments of the call, where `""` stands for no
  # interface. The standard interfaces are there too, and have no property.
  defp interfaces_named(module, ""), do: {:ok, module.__dbus_interfaces__()}

  defp interfaces_named(module, name) do
    case find_interface(module.__dbus_interfaces__() ++ @standard, name) do
      {:ok, interface} -> {:ok, [interface]}
      {:error, :unknown_interface} -> {:error, {:unknown_interface_named, name}}
    end
  end

  @doc """
  Finds a property in the contracts of a server module, whatever its access.

  With `""` for the interface, it is the one contract that has the property: with
  several, none is taken by accident.
  """
  @spec lookup_property(module(), interface :: String.t(), name :: String.t()) ::
          {:ok, interface :: String.t(), Property.t()} | {:error, reason :: tuple()}
  def lookup_property(module, interface, name) do
    with {:ok, interfaces} <- interfaces_named(module, interface) do
      case search(interfaces, &Interface.fetch_property(&1, name)) do
        {:ok, interface, property} -> {:ok, interface, property}
        {:error, :not_found} -> {:error, {:unknown_property, interface, name}}
        {:error, {:ambiguous, names}} -> {:error, {:ambiguous_property, name, names}}
      end
    end
  end

  defp fetch_readable(module, interface, name) do
    case lookup_property(module, interface, name) do
      {:ok, interface, %Property{access: :write}} -> {:error, {:write_only, interface, name}}
      result -> result
    end
  end

  defp fetch_writable(module, interface, name) do
    case lookup_property(module, interface, name) do
      {:ok, interface, %Property{access: :read}} -> {:error, {:read_only, interface, name}}
      result -> result
    end
  end

  # Exactly: an `int32` is refused for a `uint32`, even if the value fits.
  defp check_type(type, _interface, %Property{dbus_type: type}), do: :ok

  defp check_type(type, interface, property) do
    {:error, {:invalid_value, type, interface, property}}
  end

  # Each property is looked up as `Get` does: `GetAll` has those, and no other.
  defp readable(module, interface) do
    with {:ok, interfaces} <- interfaces_named(module, interface) do
      {:ok,
       for declared <- interfaces,
           %Property{name: name} <- declared.__dbus_interface__().properties,
           {:ok, interface, property} <- [fetch_readable(module, interface, name)] do
         {interface, property}
       end}
    end
  end

  @doc """
  Checks that the contracts of a server module are contracts, that none is named
  like a standard interface, which the library answers, and that the module has the
  callbacks they need.
  """
  @spec check_contracts(module()) ::
          :ok | {:error, {:reserved_interface, String.t()} | {:missing_callback, mfa()}}
  def check_contracts(module) do
    reserved = names(@standard)

    case Enum.filter(names(module.__dbus_interfaces__()), &(&1 in reserved)) do
      [] -> check_callbacks(module)
      [name | _] -> {:error, {:reserved_interface, name}}
    end
  end

  # The compiler cannot tell: whether the callback is needed is in the contracts.
  # `function_exported?/3` is right because the module is loaded, having been asked
  # for them.
  defp check_callbacks(module) do
    properties = Enum.flat_map(module.__dbus_interfaces__(), & &1.__dbus_interface__().properties)

    missing =
      for {name, arity, other_access} <- [{:handle_get, 3, :write}, {:handle_set, 4, :read}],
          Enum.any?(properties, &(&1.access != other_access)),
          not function_exported?(module, name, arity),
          do: {module, name, arity}

    case missing do
      [] -> :ok
      [callback | _] -> {:error, {:missing_callback, callback}}
    end
  end

  defp names(interfaces), do: Enum.map(interfaces, & &1.__dbus_interface__().name)

  @doc """
  Describes an object, for a call that `resolve/3` found to be `:introspect`.

  `children` are the names of the objects below it. The result is the values of the
  reply.
  """
  @spec introspect(module(), children :: [String.t()]) :: values :: [String.t()]
  def introspect(module, children) do
    interfaces = Enum.map(module.__dbus_interfaces__() ++ @standard, & &1.__dbus_interface__())
    [Introspection.to_xml(interfaces, children)]
  end

  @doc """
  Runs what `resolve/3` found for a call: the handler of a server module, its getters or
  its setter. Returns what to answer.

  An exception is an answer too, with the state as it was before the call. That
  of a `DBus.Error` is the error it stands for. Any other is logged, and the
  caller is told nothing of it: it may say more than a caller should read. An
  `exit` and a `throw` are not caught.

  `GetAll` leaves out a property whose getter fails, whichever way: the caller would
  otherwise get none of the others. Each getter has the state the one before returned.

  A `Set` that the setter accepted is announced here, before it is answered. The caller
  gets the error of what keeps it from being announced, though the property is written,
  and the state is the one the setter returned.
  """
  @spec run(module(), action(), Call.t(), state) ::
          {:reply, values :: [term()], state}
          | {:error, name :: String.t(), text :: String.t(), state}
          | {:noreply, state}
        when state: term()
  def run(module, {:method, args, _given}, %Call{} = call, state) do
    rescuing("handler of #{call.interface}.#{call.member}", call, state, fn ->
      call.member
      |> module.handle_method(args, call, state)
      |> check_return!(module)
    end)
  end

  def run(module, {:get, property}, %Call{} = call, state) do
    with {:reply, value, state} <- get(module, property, call, state) do
      {:reply, [variant(property, value)], state}
    end
  end

  def run(module, {:get_all, properties}, %Call{} = call, state) do
    {values, state} =
      Enum.reduce(properties, {%{}, state}, fn {interface, property}, {values, state} ->
        case get(module, property, %{call | interface: interface}, state) do
          {:reply, value, state} ->
            {Map.put(values, property.name, variant(property, value)), state}

          {:error, _name, _text, state} ->
            {values, state}
        end
      end)

    {:reply, [values], state}
  end

  def run(module, {:set, property, value}, %Call{} = call, state) do
    result =
      rescuing("setter of #{call.interface}.#{property.name}", call, state, fn ->
        property.name
        |> module.handle_set(value, call, state)
        |> check_set_return!(module)
      end)

    with {:reply, [], state} <- result, do: announce_set(module, property, call, state)
  end

  # The value is the getter's, and not the one that was given: a setter may round it,
  # and the clients are to have what `Get` gives.
  defp announce_set(module, %Property{emits_changed: true} = property, call, state) do
    with {:reply, value, state} <- get(module, property, call, state) do
      changed = %{property.name => variant(property, value)}
      announced(Emitter.announce(call.interface, changed, []), property, call, state)
    end
  end

  defp announce_set(_module, %Property{emits_changed: :invalidates} = property, call, state) do
    announced(Emitter.announce(call.interface, %{}, [property.name]), property, call, state)
  end

  defp announce_set(_module, _property, _call, state), do: {:reply, [], state}

  # The getter gave a value that does not fit the contract.
  defp announced({:error, {:marshal, reason}}, property, call, state) do
    Logger.error(
      "The new value of #{call.interface}.#{property.name} on #{call.path} could not be " <>
        "announced: #{inspect(reason)}"
    )

    {:error, @failed, "The change could not be announced.", state}
  end

  # An ended connection has nobody to tell, nor to answer.
  defp announced(_result, _property, _call, state), do: {:reply, [], state}

  defp get(module, property, call, state) do
    rescuing("getter of #{call.interface}.#{property.name}", call, state, fn ->
      property.name
      |> module.handle_get(call, state)
      |> check_get_return!(module)
    end)
  end

  defp variant(property, value) do
    Message.dbus_variant(type: property.dbus_type, value: value)
  end

  defp rescuing(what, call, state, fun) do
    fun.()
  rescue
    exception ->
      case DBus.Error.fetch(exception) do
        {:ok, name, text} ->
          {:error, name, text, state}

        :error ->
          log_exception(what, call, exception, __STACKTRACE__)
          {:error, @failed, "The method call failed.", state}
      end
  end

  @doc """
  Builds the reply to a call, whose types are the `:out` arguments of the method. The file
  descriptors of the values are those of the message.
  """
  @spec reply(Call.t(), values :: [term()]) :: Message.t()
  def reply(%Call{} = call, values) do
    types = call.method.out_types
    {values, fds} = Descriptors.take(types, values)

    call.message
    |> Message.method_return(types, values)
    |> Message.dbus_message(fds: fds)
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

  defp check_get_return!({:reply, _value, _state} = reply, _module), do: reply

  defp check_get_return!({:error, name, text, _state} = error, _module) when is_binary(text) do
    DBus.Error.check_name!(name)
    error
  end

  defp check_get_return!(other, module) do
    raise "#{inspect(module)}.handle_get/3 must return {:reply, value, state} or " <>
            "{:error, name, message, state}, got: #{inspect(other)}"
  end

  # As the result of a method that returns nothing.
  defp check_set_return!({:ok, state}, _module), do: {:reply, [], state}

  defp check_set_return!({:error, name, text, _state} = error, _module) when is_binary(text) do
    DBus.Error.check_name!(name)
    error
  end

  defp check_set_return!(other, module) do
    raise "#{inspect(module)}.handle_set/4 must return {:ok, state} or " <>
            "{:error, name, message, state}, got: #{inspect(other)}"
  end

  # `crash_reason` is the key of Logger that the tools that collect errors read.
  defp log_exception(what, call, exception, stacktrace) do
    # credo:disable-for-next-line Credo.Check.Warning.MissedMetadataKeyInLoggerConfig
    Logger.error(
      "The #{what} on #{call.path} raised\n" <>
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

  defp refusal(message, :unknown_interface), do: :dbus_error.unknown_interface(message)
  defp refusal(message, :unknown_method), do: :dbus_error.unknown_method(message)

  defp refusal(message, {:ambiguous, interfaces}) do
    Message.error(
      message,
      @unknown_method,
      "Method '#{Message.member(message)}' is in several interfaces, the call must name one: " <>
        quoted(interfaces) <> "."
    )
  end

  # The interface that the arguments name, and not that of the call.
  defp refusal(message, {:unknown_interface_named, name}) do
    Message.error(message, @unknown_interface, "Unknown interface '#{name}'.")
  end

  defp refusal(message, {:unknown_property, "", name}) do
    Message.error(message, @unknown_property, "Unknown property '#{name}'.")
  end

  defp refusal(message, {:unknown_property, interface, name}) do
    Message.error(
      message,
      @unknown_property,
      "Unknown property '#{name}' on interface '#{interface}'."
    )
  end

  defp refusal(message, {:ambiguous_property, name, interfaces}) do
    Message.error(
      message,
      @unknown_property,
      "Property '#{name}' is in several interfaces, the call must name one: " <>
        quoted(interfaces) <> "."
    )
  end

  defp refusal(message, {:write_only, interface, name}) do
    Message.error(
      message,
      @access_denied,
      "Property '#{name}' on interface '#{interface}' cannot be read."
    )
  end

  defp refusal(message, {:read_only, interface, name}) do
    Message.error(
      message,
      @property_read_only,
      "Property '#{name}' on interface '#{interface}' cannot be written."
    )
  end

  defp refusal(message, {:invalid_value, type, interface, property}) do
    Message.error(
      message,
      @invalid_args,
      "Invalid value of type '#{Message.write_types([type])}' for property " <>
        "'#{property.name}' on interface '#{interface}', expecting '#{property.type}'."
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

  # The bus lets it through.
  defp refusal(message, {:bad_fd_index, index, interface, method}) do
    Message.error(
      message,
      @invalid_args,
      "Invalid arguments to call #{interface}.#{method.name}(): " <>
        "no file descriptor of index #{index}."
    )
  end

  defp quoted(names), do: Enum.map_join(names, ", ", &"'#{&1}'")
end
