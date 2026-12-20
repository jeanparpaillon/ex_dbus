defmodule DBus.Signals do
  @moduledoc false
  # Passes the signals of a connection to the processes that asked for them, through
  # `DBus.RemoteObject.subscribe/3` and `watch/2`.
  #
  # A connection gives every signal to every process that subscribes to it, and a match rule
  # belongs to the connection. So there is one of these per connection, which `DBus.start_link/2`
  # starts: it is the subscriber, holds the rules, and gives each process its own signals only.
  #
  # As `DBus.Tree`, it does not watch the connection: it is started after it under a
  # `:rest_for_one` supervisor, which stops it and starts it again with the connection. The rules
  # went with the connection, and the subscribers are told by the monitor that each has on this
  # process. As it too, it is not started while there is no connection.

  use GenServer

  alias DBus.{Connection, Interface, Interfaces, Message, RemoteObject}
  alias DBus.Interface.{Property, Signal}
  alias DBus.Server.Reply

  require Logger
  require Message

  @bus "org.freedesktop.DBus"
  @bus_path "/org/freedesktop/DBus"

  # `rules` has how many subscriptions need each rule. Those are named as `wanted_rules/1` does.
  #
  # `owners` has the unique name behind each well-known name that a subscription is for, or `nil`.
  defstruct [
    :conn,
    :bus,
    listens?: false,
    subscriptions: %{},
    monitors: %{},
    rules: %{},
    owners: %{}
  ]

  # `watch` is the contract whose properties are watched, when the signal is `PropertiesChanged`
  # and its subscriber wants what it says, and not its arguments.
  @type wanted() :: %{
          destination: String.t(),
          path: String.t(),
          interface: String.t(),
          signal: Signal.t(),
          watch: module() | nil
        }

  @doc """
  Starts it on a connection, given by its registered name: the pid is not the same once the
  supervisor has started both again.
  """
  @spec start_link(conn :: atom()) :: GenServer.on_start()
  def start_link(conn), do: GenServer.start_link(__MODULE__, conn, name: name(conn))

  @doc """
  Subscribes the process that calls. The reference is also that of its monitor on this process.
  """
  @spec subscribe(pid() | nil, wanted()) :: {:ok, reference()} | {:error, term()}
  def subscribe(conn, wanted) do
    with {:ok, server} <- find(conn) do
      ref = Process.monitor(server)

      case request(server, {:subscribe, ref, wanted}) do
        :ok ->
          {:ok, ref}

        {:error, reason} ->
          Process.demonitor(ref, [:flush])
          {:error, reason}
      end
    end
  end

  @doc """
  Ends a subscription of the process that calls, and takes what came of it out of its mailbox.
  """
  @spec unsubscribe(pid() | nil, reference()) :: :ok | {:error, term()}
  def unsubscribe(conn, ref) do
    result = with {:ok, server} <- find(conn), do: request(server, {:unsubscribe, ref})

    case result do
      {:error, :not_subscriber} ->
        result

      # Without a connection, the subscription has ended already.
      _ended ->
        Process.demonitor(ref, [:flush])
        flush(ref)
    end
  end

  defp flush(ref) do
    receive do
      {:dbus_signal, ^ref, _name, _args} -> flush(ref)
      {:dbus_properties, ^ref, _changed, _invalidated} -> flush(ref)
    after
      0 -> :ok
    end
  end

  defp find(conn) do
    case Connection.registered_name(conn) do
      {:ok, nil} -> {:error, :no_supervisor}
      {:ok, name} -> name |> name() |> Process.whereis() |> found()
      :error -> {:error, {:connection_down, :noproc}}
    end
  end

  defp found(nil), do: {:error, :no_supervisor}
  defp found(server), do: {:ok, server}

  # This process waits for the bus, for a time that has a limit, and answers.
  defp request(server, request) do
    GenServer.call(server, request, :infinity)
  catch
    :exit, {reason, {GenServer, :call, _args}} -> {:error, {:connection_down, reason}}
  end

  # As long as the name that it is made from: an address may fill the 255 characters of an atom.
  defp name(conn) do
    :"#{conn |> Atom.to_string() |> String.replace_suffix("_conn", "")}_subs"
  end

  @impl GenServer
  def init(conn) do
    case Process.whereis(conn) do
      nil -> :ignore
      pid -> {:ok, %__MODULE__{conn: pid, bus: RemoteObject.bus(pid)}}
    end
  end

  @impl GenServer
  def handle_call({:subscribe, ref, wanted}, {pid, _tag}, state) do
    case hold(wanted_rules(wanted), listen(state)) do
      {:ok, state} ->
        monitor = Process.monitor(pid)
        subscription = Map.merge(wanted, %{pid: pid, monitor: monitor})
        state = put_in(state.subscriptions[ref], subscription)
        {:reply, :ok, put_in(state.monitors[monitor], ref)}

      {:error, reason, state} ->
        {:reply, {:error, reason}, state}
    end
  end

  def handle_call({:unsubscribe, ref}, {pid, _tag}, state) do
    case state.subscriptions do
      %{^ref => %{pid: ^pid}} -> {:reply, :ok, remove(ref, state)}
      %{^ref => _of_another} -> {:reply, {:error, :not_subscriber}, state}
      _none -> {:reply, :ok, state}
    end
  end

  @impl GenServer
  def handle_info({:dbus, _conn, :signal, _serial, message}, state) do
    {:noreply, signal(message, state)}
  end

  def handle_info({:dbus, _conn, _type, _serial, message}, state) do
    Reply.close(Message.dbus_message(message, :fds))
    {:noreply, state}
  end

  def handle_info({:DOWN, monitor, :process, _pid, _reason}, state) do
    case state.monitors do
      %{^monitor => ref} -> {:noreply, remove(ref, state)}
      _unknown -> {:noreply, state}
    end
  end

  def handle_info(_msg, state), do: {:noreply, state}

  # Not before it is of use: a connection copies the file descriptors of a signal for each of its
  # subscribers, and most of those that serve objects want no signal.
  defp listen(%{listens?: true} = state), do: state

  defp listen(state) do
    :ok = Connection.subscribe(state.conn)
    %{state | listens?: true}
  end

  defp remove(ref, state) do
    {subscription, subscriptions} = Map.pop!(state.subscriptions, ref)
    Process.demonitor(subscription.monitor, [:flush])
    monitors = Map.delete(state.monitors, subscription.monitor)

    subscription
    |> wanted_rules()
    |> Enum.reduce(%{state | subscriptions: subscriptions, monitors: monitors}, &release/2)
  end

  # Rules

  # The owner comes first: it is to be known when the first signal comes.
  defp wanted_rules(%{destination: name} = wanted) do
    # The first argument of `PropertiesChanged` is the interface of the properties.
    arg = if wanted.watch, do: [arg: {0, wanted.watch.__dbus_interface__().name}], else: []
    signal = {:signal, name, wanted.path, wanted.interface, wanted.signal.name, arg}
    if well_known?(name), do: [{:owner, name}, signal], else: [signal]
  end

  # The bus signs with its own name, which has no owner.
  defp well_known?(@bus), do: false
  defp well_known?(":" <> _unique), do: false
  defp well_known?(_name), do: true

  defp write({:owner, name}) do
    write({:signal, @bus, @bus_path, @bus, "NameOwnerChanged", arg: {0, name}})
  end

  defp write({:signal, sender, path, interface, member, arg}) do
    rule = [type: :signal, sender: sender, path: path, interface: interface, member: member]
    with {:error, reason} <- :dbus_match.to_binary(rule ++ arg), do: {:error, {:marshal, reason}}
  end

  # All of them or none.
  defp hold([], state), do: {:ok, state}

  defp hold([rule | rules], state) do
    with {:ok, state} <- hold_one(rule, state),
         {:error, reason, state} <- hold(rules, state) do
      {:error, reason, release(rule, state)}
    end
  end

  defp hold_one(rule, state) when is_map_key(state.rules, rule) do
    {:ok, update_in(state.rules[rule], &(&1 + 1))}
  end

  defp hold_one(rule, state) do
    with {:ok, text} <- write(rule),
         :ok <- Interfaces.Bus.add_match(state.bus, text) do
      learn_owner(rule, put_in(state.rules[rule], 1))
    else
      {:error, reason} -> {:error, reason, state}
    end
  end

  # Asked once the rule is there, or a change in between would be missed.
  defp learn_owner({:owner, name} = rule, state) do
    case Interfaces.Bus.get_name_owner(state.bus, name) do
      {:ok, owner} ->
        {:ok, put_in(state.owners[name], owner)}

      {:error, %DBus.Error{name: "org.freedesktop.DBus.Error.NameHasNoOwner"}} ->
        {:ok, put_in(state.owners[name], nil)}

      {:error, reason} ->
        {:error, reason, release(rule, state)}
    end
  end

  defp learn_owner(_rule, state), do: {:ok, state}

  defp release(rule, %{rules: rules} = state) do
    case Map.fetch!(rules, rule) do
      1 ->
        remove_match(rule, state)
        forget_owner(rule, %{state | rules: Map.delete(rules, rule)})

      count ->
        %{state | rules: %{rules | rule => count - 1}}
    end
  end

  # Nothing depends on the result: without the rule, or without the connection, it is done.
  defp remove_match(rule, state) do
    {:ok, text} = write(rule)

    with {:error, reason} <- Interfaces.Bus.remove_match(state.bus, text) do
      Logger.debug("A match rule was not removed: #{inspect(reason)}")
    end
  end

  # What the rule let in is in the mailbox by now. A change of owner that stayed there would be
  # taken for a new one, if the same name was asked for again.
  defp forget_owner({:owner, name}, state) do
    state = take_signals(state)
    %{state | owners: Map.delete(state.owners, name)}
  end

  defp forget_owner(_rule, state), do: state

  defp take_signals(state) do
    receive do
      {:dbus, _conn, :signal, _serial, message} -> message |> signal(state) |> take_signals()
    after
      0 -> state
    end
  end

  # Signals

  # A contract has no file descriptor in a signal, so no subscriber is given one.
  defp signal(message, state) do
    Reply.close(Message.dbus_message(message, :fds))
    state = change_owner(message, state)

    # The bus writes the sender, and nothing else tells a signal from a forged one: one that is
    # sent to this connection alone comes without any rule.
    from = {
      Message.sender(message),
      Message.path(message),
      Message.interface(message),
      Message.member(message)
    }

    for {ref, wanted} <- state.subscriptions, from == source(wanted, state) do
      pass(ref, wanted, message)
    end

    state
  end

  defp source(%{destination: name} = wanted, state) do
    {Map.get(state.owners, name, name), wanted.path, wanted.interface, wanted.signal.name}
  end

  defp change_owner(message, state) do
    with @bus <- Message.sender(message),
         @bus_path <- Message.path(message),
         @bus <- Message.interface(message),
         "NameOwnerChanged" <- Message.member(message),
         [name, _old, new] when is_map_key(state.owners, name) <- Message.args(message) do
      put_in(state.owners[name], if(new != "", do: new))
    else
      _other -> state
    end
  end

  defp pass(ref, %{signal: %Signal{signature: signature} = signal} = wanted, message) do
    case Message.signature(message) do
      ^signature ->
        pass_checked(ref, wanted, message)

      other ->
        Logger.warning(
          "Ignoring the signal #{signal.name} of #{wanted.interface}, from #{wanted.destination}: " <>
            "it has the types #{inspect(other)}, and the contract #{inspect(signature)}"
        )
    end
  end

  defp pass_checked(ref, %{watch: nil} = wanted, message) do
    send(wanted.pid, {:dbus_signal, ref, wanted.signal.name, Message.args(message)})
  end

  # The rule of another subscription may let in the properties of another interface.
  defp pass_checked(ref, %{watch: contract} = wanted, message) do
    [interface, values, invalidated] = Message.args(message)

    if interface == contract.__dbus_interface__().name do
      [_interface, typed, _invalidated] = Message.typed_args(message)
      {changed, refused} = check_values(contract, values, typed)
      invalidated = Enum.uniq(refused ++ Enum.filter(invalidated, &declared?(contract, &1)))

      if changed != %{} or invalidated != [],
        do: send(wanted.pid, {:dbus_properties, ref, changed, invalidated})
    end
  end

  # The values of the types of the contract, and the names of the others. These did change: who
  # asks for the value is told what is wrong with it.
  defp check_values(contract, values, typed) do
    {changed, refused} =
      values
      |> Map.filter(fn {name, _value} -> declared?(contract, name) end)
      |> Map.split_with(fn {name, _value} ->
        {:ok, %Property{dbus_type: type}} = Interface.fetch_property(contract, name)
        Message.dbus_variant(typed[name], :type) == type
      end)

    {changed, Map.keys(refused)}
  end

  defp declared?(contract, name), do: Interface.fetch_property(contract, name) != :error
end
