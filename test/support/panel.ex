# A contract with each shape of call, its server, and a client that calls the functions of
# the contract. They are compiled with the library, so that Dialyzer reads the specs.

defmodule Panel.Interface do
  @moduledoc false
  use DBus.Interface, name: "org.example.exdbus.Panel"

  property "Level", "d", :readwrite
  property "status-text", "s", :readwrite
  property "Key", "ay", :write

  method "Reset"

  method "GetLayout" do
    arg "parentId", "i", :in
    arg "propertyNames", "as", :in
    arg "revision", "u", :out
    arg "layout", "(ia{sv})", :out
  end

  method "Paint" do
    arg "pixels", "ay", :in
    arg "gamma", "d", :in
    arg "painted", "ay", :out
  end

  method "Attach" do
    arg "files", "a{sh}", :in
    arg "first", "h", :out
    arg "others", "ah", :out
  end
end

defmodule Panel.Server do
  @moduledoc false
  use DBus.Server, interfaces: [Panel.Interface]

  @impl true
  def init(_args), do: {:ok, %{"Level" => 0.5, "status-text" => "ready"}}

  @impl true
  def handle_method("Reset", [], _call, _state) do
    {:ok, state} = init([])
    {:reply, [], state}
  end

  def handle_method("GetLayout", [id, names], _call, state) do
    {:reply, [3, {id, Map.new(names, &{&1, String.length(&1)})}], state}
  end

  def handle_method("Paint", [pixels, _gamma], _call, state), do: {:reply, [pixels], state}

  def handle_method("Attach", [files], _call, state) do
    [first | others] = Map.values(files)
    {:reply, [first, others], state}
  end

  @impl true
  def handle_get(name, _call, state), do: {:reply, Map.fetch!(state, name), state}

  @impl true
  def handle_set(name, value, _call, state), do: {:ok, Map.put(state, name, value)}
end

defmodule Panel.Client do
  @moduledoc false
  alias DBus.RemoteObject

  @spec layout(RemoteObject.t()) :: {non_neg_integer(), integer(), [String.t()]}
  def layout(panel) do
    {:ok, {revision, {id, properties}}} = Panel.Interface.get_layout(panel, -1, ["label"])
    {revision, id, Map.keys(properties)}
  end

  @spec paint(RemoteObject.t()) :: {binary(), binary()}
  def paint(panel) do
    {:ok, from_binary} = Panel.Interface.paint(panel, <<1, 2>>, 1)
    {:ok, from_list} = Panel.Interface.paint(panel, [1, 2], 1.5)
    {from_binary, from_list}
  end

  # Those that are returned are copies.
  @spec attach(RemoteObject.t(), :dbus_fd.fd()) :: [:ok]
  def attach(panel, fd) do
    {:ok, {first, others}} = Panel.Interface.attach(panel, %{"a" => fd, "b" => fd})
    for copy <- [first | others], do: :ok = :dbus_fd.close(copy)
  end

  # The clause of the atoms is for Dialyzer too: it refuses one that a spec leaves no value for.
  @spec brighten(RemoteObject.t()) :: {:ok, float()} | {:error, String.t()}
  def brighten(panel) do
    with {:ok, level} when is_float(level) <- Panel.Interface.level(panel),
         :ok <- Panel.Interface.set_level(panel, level * 2),
         {:ok, level} when is_float(level) <- Panel.Interface.level(panel) do
      {:ok, level}
    else
      {:ok, level} when level in [:nan, :infinity, :neg_infinity] -> {:error, "no number"}
      {:error, %DBus.Error{name: name}} -> {:error, name}
      {:error, :timeout} -> {:error, "too slow"}
      {:error, _reason} -> {:error, "not reached"}
    end
  end

  @spec reset(RemoteObject.t()) :: :ok
  def reset(panel) do
    :ok = Panel.Interface.set_key(panel, "key")
    :ok = Panel.Interface.set_status_text(panel, "busy")
    {:ok, "busy"} = Panel.Interface.status_text(panel)
    :ok = Panel.Interface.reset(panel)
  end
end
