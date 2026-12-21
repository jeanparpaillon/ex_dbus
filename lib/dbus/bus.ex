defmodule DBus.Bus do
  @moduledoc """
  What a connection asks of the bus itself: names, and match rules.

  Every function takes the proxy of the bus, `DBus.get_proxy/1`. A name and a
  rule belong to the connection of that proxy, and go with it.

  What the bus knows of the other programs, such as who has a name, is asked through its
  contract, `DBus.Interfaces.Bus`.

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

  @type release_name_reply :: :released | :non_existent | :not_owner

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
  Give a well-known name back, or stop waiting for it.

  The next connection that waits for the name gets it. `{:ok, reply}` is one of:

    * `:released` - the connection owned the name, or waited for it;
    * `:not_owner` - it did neither, and another connection owns the name;
    * `:non_existent` - nobody owns the name.

  The name is the connection's: it is taken from all that is served under it. A
  `DBus.Service` releases its own when it stops.
  """
  @spec release_name(GenServer.server(), String.t()) ::
          {:ok, release_name_reply()} | {:error, term()}
  defdelegate release_name(bus, name), to: :dbus_bus

  @doc """
  The unique name of the connection, such as `":1.42"`.

  The bus gives it when the connection is made, and the next connection has another
  one. The objects of the connection are reached by it, whether they have a well-known
  name or not.
  """
  @spec unique_name(GenServer.server()) :: String.t()
  defdelegate unique_name(bus), to: :dbus_bus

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

  @doc false
  # "Bus names" of the specification: the elements of a unique name may begin with a
  # digit. The bus closes the connection that writes another one in a message.
  @spec valid_name?(term()) :: boolean()
  def valid_name?(name) when is_binary(name) and byte_size(name) <= 255 do
    name =~ ~r/\A(:[\w-]+(\.[\w-]+)+|[A-Za-z_-][\w-]*(\.[A-Za-z_-][\w-]*)+)\z/
  end

  def valid_name?(_name), do: false
end
