defmodule DBus.Server.Emitter do
  @moduledoc false
  # The signals of an object, which its own process emits.
  #
  # The process dictionary holds the module, the path and the connection of the object:
  # a callback has none of them, and `c:DBus.Server.handle_info/2` not even a call. In
  # `DBus.Server.Testing` there is no connection, and a signal goes to the process that
  # runs the test.

  alias DBus.Connection
  alias DBus.Interface
  alias DBus.Interfaces.Properties
  alias DBus.Message
  alias DBus.Server.Dispatch

  @object :__dbus_server_object__

  @doc """
  Says that the calling process serves an object from now on.
  """
  @spec serve(module(), Connection.connection(), path :: String.t()) :: :ok
  def serve(module, conn, path) do
    Process.put(@object, {module, conn, path})
    :ok
  end

  @doc """
  Runs `fun` as a callback of a server that is not on a bus.
  """
  @spec testing(module(), path :: String.t(), (-> result)) :: result when result: term()
  def testing(module, path, fun) do
    before = Process.put(@object, {module, :testing, path})

    try do
      fun.()
    after
      if before, do: Process.put(@object, before), else: Process.delete(@object)
    end
  end

  @doc """
  Emits a signal of a contract of the object, as `DBus.Server.emit/4` says.
  """
  @spec emit(interface :: module(), name :: String.t(), args :: [term()], opts :: keyword()) ::
          :ok | {:error, reason :: term()}
  def emit(interface, name, args, opts) do
    with {:ok, {module, conn, path}} <- object(),
         {:ok, signal} <- Dispatch.fetch_signal(module, interface, name),
         :ok <- check_destination(opts) do
      send_signal(conn, path, interface, signal, args, opts)
    end
  end

  @doc """
  Tells the clients that properties have new values, as
  `DBus.Server.properties_changed/2` says.
  """
  @spec properties_changed(interface :: module(), values :: %{String.t() => term()}) ::
          :ok | {:error, reason :: term()}
  def properties_changed(interface, values) do
    with {:ok, {module, _conn, _path}} <- object(),
         {:ok, changed, invalidated} <- Dispatch.changes(module, interface, values) do
      announce(interface.__dbus_interface__().name, changed, invalidated)
    end
  end

  @doc """
  Sends `PropertiesChanged` for an interface: the new values, as variants, and the names
  of the properties whose value is not sent. With neither, it sends nothing.
  """
  @spec announce(
          interface :: String.t(),
          changed :: %{String.t() => term()},
          invalidated :: [String.t()]
        ) :: :ok | {:error, reason :: term()}
  def announce(_interface, changed, []) when changed == %{}, do: :ok

  def announce(interface, changed, invalidated) do
    {:ok, signal} = Interface.fetch_signal(Properties, "PropertiesChanged")

    with {:ok, {_module, conn, path}} <- object() do
      send_signal(conn, path, Properties, signal, [interface, changed, invalidated], [])
    end
  end

  defp object do
    case Process.get(@object) do
      nil -> {:error, :not_serving}
      object -> {:ok, object}
    end
  end

  defp send_signal(conn, path, interface, signal, args, opts) do
    message =
      Message.signal(
        path,
        interface.__dbus_interface__().name,
        signal.name,
        [signature: signal.types, args: args] ++ opts
      )

    deliver(conn, message, interface)
  end

  defp deliver(:testing, message, interface) do
    with {:ok, delivered} <- over_the_wire(message) do
      signal = {:dbus_signal, interface, Message.member(delivered), Message.args(delivered)}

      case Message.destination(delivered) do
        nil -> send(self(), signal)
        destination -> send(self(), Tuple.insert_at(signal, 4, destination))
      end

      :ok
    end
  end

  # The connection may end at any moment. The server stops then, and need not stop here.
  defp deliver(conn, message, _interface) do
    with {:ok, _serial} <- Connection.send(conn, message), do: :ok
  catch
    :exit, reason -> {:error, reason}
  end

  # What `Connection.send/2` refuses is refused here, with the same reason.
  defp over_the_wire(message) do
    binary = :dbus_marshaller.marshal_message(:dbus_message.set_serial(1, message))
    {:ok, [delivered], ""} = :dbus_marshaller.unmarshal_data(binary)
    {:ok, delivered}
  catch
    :error, reason -> {:error, {:marshal, reason}}
  end

  # The bus closes the connection that names another one wrongly. `nil` is refused too:
  # a signal that was meant for one client would go to all of them.
  defp check_destination(opts) do
    case Keyword.fetch(opts, :destination) do
      :error ->
        :ok

      {:ok, name} ->
        if valid_bus_name?(name), do: :ok, else: {:error, {:invalid_destination, name}}
    end
  end

  # "Bus names" of the specification: the elements of a unique name may begin with a
  # digit.
  defp valid_bus_name?(name) when is_binary(name) and byte_size(name) <= 255 do
    name =~ ~r/\A(:[\w-]+(\.[\w-]+)+|[A-Za-z_-][\w-]*(\.[A-Za-z_-][\w-]*)+)\z/
  end

  defp valid_bus_name?(_name), do: false
end
