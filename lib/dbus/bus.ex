defmodule DBus.Bus do
  @moduledoc """
  What a connection asks of the bus itself: names, and match rules.

  Every function takes the proxy of the bus, `DBus.get_proxy/1`. A name and a
  rule belong to the connection of that proxy, and go with it.

  It is `:dbus_bus`, of erlang-dbus, for Elixir.
  """

  @type request_name_option ::
          :allow_replacement
          | :replace_existing
          | :do_not_queue

  @type request_name_reply ::
          :primary_owner
          | :already_owner
          | :in_queue
          | :exists

  @typedoc """
  A match rule: a list of restrictions, where a missing key matches anything, or
  the rule as D-Bus writes it, sent to the bus unchanged.

      [type: :signal, interface: "org.example.Hello", arg: {0, "value"}]
  """
  @type match_rule :: :dbus_match.rule()

  @doc """
  Ask the bus for a well-known name, with no option. See `request_name/3`.
  """
  @spec request_name(GenServer.server(), String.t()) ::
          {:ok, request_name_reply()} | {:error, term()}
  defdelegate request_name(bus, name), to: :dbus_bus

  @doc """
  Ask the bus for a well-known name.

  `{:ok, reply}` says that the bus took the request, not that the name is owned:

    * `:primary_owner` - the connection owns the name now;
    * `:already_owner` - it owned it before the call, and still does;
    * `:in_queue` - another connection owns it, and this one waits for it;
    * `:exists` - another connection owns it, and this one does not wait, as
      `:do_not_queue` asked.

  The options say what happens when two connections want one name:

    * `:allow_replacement` - a later request may take the name from this
      connection;
    * `:replace_existing` - take the name from its owner, if that owner allowed
      it;
    * `:do_not_queue` - do not wait for a name that is owned.
  """
  @spec request_name(GenServer.server(), String.t(), [request_name_option()]) ::
          {:ok, request_name_reply()} | {:error, term()}
  defdelegate request_name(bus, name, options), to: :dbus_bus

  @doc """
  Ask the bus for the messages a rule matches.

  A broadcast signal reaches a connection only through a rule. It is then
  delivered to every process that called `DBus.Connection.subscribe/1`, whichever
  process added the rule.
  """
  @spec add_match(GenServer.server(), match_rule()) :: :ok | {:error, term()}
  defdelegate add_match(bus, rule), to: :dbus_bus

  @doc """
  Take back a rule, given as it was to `add_match/2`.
  """
  @spec remove_match(GenServer.server(), match_rule()) :: :ok | {:error, term()}
  defdelegate remove_match(bus, rule), to: :dbus_bus
end
