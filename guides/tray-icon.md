# An icon in the tray

This guide serves an interface that others defined: that of the icons in the tray of a desktop. The
program puts an icon there, with a menu. "Paused" is a check box that changes the icon, and "Quit"
ends the program.

```sh
mix run --no-halt examples/tray_icon.exs
```

The code below is that of
[`examples/tray_icon.exs`](https://github.com/jeanparpaillon/ex_dbus/blob/main/examples/tray_icon.exs),
all of it. The [README](../README.md) presents the three layers on a smaller service, and comes first.

## What a tray expects

Three programs take part, and speak over the session bus:

- the **watcher**, `org.kde.StatusNotifierWatcher`, keeps the list of the icons;
- the **host** draws them. It is often the same program as the watcher;
- the **item** is the icon: ours.

The item calls the watcher, once, to say that it is there. All the rest goes the other way: the host
reads the properties of the item, shows its menu, and calls it on a click. So an icon is a D-Bus
service, with two objects.

| Path | Interface | Is |
|---|---|---|
| `/StatusNotifierItem` | `org.kde.StatusNotifierItem` | the icon, its title and its tooltip |
| `/MenuBar` | `com.canonical.dbusmenu` | the menu |

## The contract of the icon

It declares what hosts read and call, and not all that the interface has.

An item does not use `PropertiesChanged`. It has signals of its own, such as `NewIcon`, after which the
host reads the properties again. The contract says so: `emits_changed: false` for a property that
changes, and `:const` for one that does not.

```elixir
defmodule Tray.ItemInterface do
  use DBus.Interface, name: "org.kde.StatusNotifierItem"

  property "Category", "s", :read, emits_changed: :const
  property "Id", "s", :read, emits_changed: :const
  property "Title", "s", :read, emits_changed: :const
  property "Status", "s", :read, emits_changed: :const
  property "Menu", "o", :read, emits_changed: :const
  property "ItemIsMenu", "b", :read, emits_changed: :const
  property "IconName", "s", :read, emits_changed: false
  property "ToolTip", "(sa(iiay)ss)", :read, emits_changed: false

  method "Activate" do
    arg "x", "i", :in
    arg "y", "i", :in
  end

  signal "NewIcon"
  signal "NewToolTip"
end
```

`ItemIsMenu` is false: a click on the icon calls `Activate`, and the menu has another button.

## The contract of the menu

The host reads the menu as a tree (`GetLayout`), then the properties of some items, and says what
happened to one of them (`Event`).

```elixir
defmodule Tray.MenuInterface do
  use DBus.Interface, name: "com.canonical.dbusmenu"

  property "Version", "u", :read, emits_changed: :const
  property "Status", "s", :read, emits_changed: :const
  property "TextDirection", "s", :read, emits_changed: :const
  property "IconThemePath", "as", :read, emits_changed: :const

  method "GetLayout" do
    arg "parentId", "i", :in
    arg "recursionDepth", "i", :in
    arg "propertyNames", "as", :in
    arg "revision", "u", :out
    arg "layout", "(ia{sv}av)", :out
  end

  method "GetGroupProperties" do
    arg "ids", "ai", :in
    arg "propertyNames", "as", :in
    arg "properties", "a(ia{sv})", :out
  end

  method "GetProperty" do
    arg "id", "i", :in
    arg "name", "s", :in
    arg "value", "v", :out
  end

  method "AboutToShow" do
    arg "id", "i", :in
    arg "needUpdate", "b", :out
  end

  method "Event" do
    arg "id", "i", :in
    arg "eventId", "s", :in
    arg "data", "v", :in
    arg "timestamp", "u", :in
  end

  signal "ItemsPropertiesUpdated" do
    arg "updatedProps", "a(ia{sv})"
    arg "removedProps", "a(ias)"
  end
end
```

The interface also has `LayoutUpdated`, for a menu whose items come and go. Those of this one stay.

## The state of the application

The icon and the menu show the same thing, and are two processes. Neither holds it for the other: it
belongs to the application, in a process that knows nothing of D-Bus.

```elixir
defmodule Tray.Status do
  use GenServer

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  # Returns the present status. The caller then gets `{:paused, paused}` at each change.
  def subscribe, do: GenServer.call(__MODULE__, :subscribe)

  def toggle, do: GenServer.cast(__MODULE__, :toggle)

  @impl true
  def init(nil), do: {:ok, %{paused: false, subscribers: []}}

  @impl true
  def handle_call(:subscribe, {pid, _tag}, state) do
    Process.monitor(pid)
    {:reply, state.paused, %{state | subscribers: [pid | state.subscribers]}}
  end

  @impl true
  def handle_cast(:toggle, state) do
    paused = not state.paused
    Enum.each(state.subscribers, &send(&1, {:paused, paused}))
    {:noreply, %{state | paused: paused}}
  end

  @impl true
  def handle_info({:DOWN, _ref, :process, pid, _reason}, state) do
    {:noreply, %{state | subscribers: List.delete(state.subscribers, pid)}}
  end
end
```

## The icon

The server subscribes when it starts, and its state is what it was last told. A change comes as a
message, and `handle_info/2` emits the signals.

`Activate` only asks for the change. The icon does not change here, but when the message comes back,
as for a click in the menu.

```elixir
defmodule Tray.Item do
  use DBus.Server, interfaces: [Tray.ItemInterface]

  @impl true
  def init(_opts), do: {:ok, Tray.Status.subscribe()}

  @impl true
  def handle_get(name, _call, paused), do: {:reply, value(name, paused), paused}

  @impl true
  def handle_method("Activate", [_x, _y], _call, paused) do
    Tray.Status.toggle()
    {:reply, [], paused}
  end

  @impl true
  def handle_info({:paused, paused}, _paused) do
    :ok = DBus.Server.emit(Tray.ItemInterface, "NewIcon", [])
    :ok = DBus.Server.emit(Tray.ItemInterface, "NewToolTip", [])
    {:noreply, paused}
  end

  defp value("Category", _paused), do: "ApplicationStatus"
  defp value("Id", _paused), do: "ex_dbus_tray_icon"
  defp value("Title", _paused), do: "ex_dbus"
  defp value("Status", _paused), do: "Active"
  defp value("Menu", _paused), do: "/MenuBar"
  defp value("ItemIsMenu", _paused), do: false
  defp value("IconName", true), do: "media-playback-pause-symbolic"
  defp value("IconName", false), do: "media-playback-start-symbolic"
  # An icon by its name, or as images, then the title and the text.
  defp value("ToolTip", true), do: {"", [], "ex_dbus", "Paused"}
  defp value("ToolTip", false), do: {"", [], "ex_dbus", "Running"}
end
```

The names of the icons are those of the theme of the desktop. The themes of GNOME have these two only
with `-symbolic`, and that of KDE has them too. A name that the theme lacks gives no error: the icon is
blank, or is another one. An application that has its own image
declares the property `IconPixmap`, of type `a(iiay)`: a list of `{width, height, pixels}`, with 4 bytes
for each pixel, in the order ARGB.

## The menu

An item of the menu is a number, with properties. The root is always 0, and is not shown.

The values of the properties are variants, whose types the contract cannot give: `variant/2` writes
them. The children of a node are variants too, each with a node inside.

```elixir
defmodule Tray.Menu do
  use DBus.Server, interfaces: [Tray.MenuInterface]

  require DBus.Message

  @root 0
  @paused 1
  @separator 2
  @quit 3

  @children [@paused, @separator, @quit]
  @items [@root | @children]

  @impl true
  def init(_opts), do: {:ok, Tray.Status.subscribe()}

  # With 3, libdbusmenu calls EventGroup in place of Event, and this menu has none.
  @impl true
  def handle_get("Version", _call, paused), do: {:reply, 2, paused}
  def handle_get("Status", _call, paused), do: {:reply, "normal", paused}
  def handle_get("TextDirection", _call, paused), do: {:reply, "ltr", paused}
  def handle_get("IconThemePath", _call, paused), do: {:reply, [], paused}

  @impl true
  def handle_method("GetLayout", [id, depth, names], _call, paused) when id in @items do
    children = if id == @root and depth != 0, do: @children, else: []
    children = for child <- children, do: variant("(ia{sv}av)", node(child, names, [], paused))
    {:reply, [1, node(id, names, children, paused)], paused}
  end

  def handle_method("GetGroupProperties", [ids, names], _call, paused) do
    ids = if ids == [], do: @items, else: ids
    {:reply, [for(id <- ids, id in @items, do: {id, properties(id, names, paused)})], paused}
  end

  def handle_method("GetProperty", [id, name], _call, paused) when id in @items do
    case item(id, paused) do
      %{^name => value} -> {:reply, [value], paused}
      _ -> invalid("the item #{id} has no property #{name}", paused)
    end
  end

  def handle_method("AboutToShow", [id], _call, paused) when id in @items do
    {:reply, [false], paused}
  end

  # The reply goes first: "Quit" closes the connection.
  def handle_method("Event", [id, event, _data, _timestamp], call, paused) when id in @items do
    :ok = DBus.Server.reply(call, [])
    if event == "clicked", do: clicked(id)
    {:noreply, paused}
  end

  def handle_method(_method, [id | _args], _call, paused) do
    invalid("there is no item #{id}", paused)
  end

  @impl true
  def handle_info({:paused, paused}, _paused) do
    updated = {@paused, properties(@paused, ["toggle-state"], paused)}
    :ok = DBus.Server.emit(Tray.MenuInterface, "ItemsPropertiesUpdated", [[updated], []])
    {:noreply, paused}
  end

  defp clicked(@paused), do: Tray.Status.toggle()
  defp clicked(@quit), do: System.stop()
  defp clicked(_id), do: :ok

  defp item(@root, _paused), do: %{"children-display" => variant("s", "submenu")}
  defp item(@separator, _paused), do: %{"type" => variant("s", "separator")}
  defp item(@quit, _paused), do: %{"label" => variant("s", "Quit")}

  defp item(@paused, paused) do
    %{
      "label" => variant("s", "Paused"),
      "toggle-type" => variant("s", "checkmark"),
      "toggle-state" => variant("i", if(paused, do: 1, else: 0))
    }
  end

  defp node(id, names, children, paused), do: {id, properties(id, names, paused), children}

  # No name is all of them.
  defp properties(id, [], paused), do: item(id, paused)
  defp properties(id, names, paused), do: Map.take(item(id, paused), names)

  defp invalid(message, paused) do
    {:error, "org.freedesktop.DBus.Error.InvalidArgs", message, paused}
  end

  defp variant("s", value), do: DBus.Message.dbus_variant(type: :string, value: value)
  defp variant("i", value), do: DBus.Message.dbus_variant(type: :int32, value: value)

  defp variant("(ia{sv}av)", value) do
    type = {:struct, [:int32, {:dict, :string, :variant}, {:array, :variant}]}
    DBus.Message.dbus_variant(type: type, value: value)
  end
end
```

Two things here are not in the description of the interface:

- **`Version` is 2.** With 3, `libdbusmenu`, by which Waybar and others read menus, calls `EventGroup`
  and not `Event`. A menu that has no `EventGroup` then opens, and nothing happens on a click.
- **The reply to `Event` goes before the click is acted on.** "Quit" stops the VM, and the connection
  with it, so `DBus.Server.reply/2` answers first.

## The service

It has no name. The watcher is given the unique name of the connection, such as `:1.42`, which is
enough for the host to call the item.

```elixir
defmodule Tray.Service do
  use DBus.Service

  object "/StatusNotifierItem", Tray.Item
  object "/MenuBar", Tray.Menu
end
```

## The registration

The last part is a client: it calls the watcher. It is a `DBus.Proxy`, a process that receives the
signals of the connection.

A watcher that restarts has forgotten its icons, and one may start after this program. The bus says
both with `NameOwnerChanged`: the proxy registers when it starts, and each time the watcher has a new
owner.

```elixir
defmodule Tray.Registration do
  use DBus.Proxy

  alias DBus.{Bus, Message, RPC}

  require Logger

  @watcher "org.kde.StatusNotifierWatcher"

  def child_spec(bus), do: %{id: __MODULE__, start: {__MODULE__, :start_link, [bus]}}

  def start_link(bus), do: DBus.Proxy.start_link(__MODULE__, bus, DBus.get_conn(bus), [])

  @impl true
  def init(conn, bus) do
    proxy = DBus.get_proxy(bus)

    :ok =
      Bus.add_match(proxy,
        type: :signal,
        sender: "org.freedesktop.DBus",
        member: "NameOwnerChanged",
        arg: {0, @watcher}
      )

    state = %{conn: conn, name: Bus.unique_name(proxy)}
    register(state)
    {:ok, state}
  end

  @impl true
  def handle_dbus_signal(signal, state) do
    case {Message.member(signal), Message.args(signal)} do
      {"NameOwnerChanged", [@watcher, _old, new]} when new != "" -> register(state)
      _ -> :ok
    end

    {:noreply, state}
  end

  # In a task: the reply comes to the process that calls, and a proxy does not wait.
  defp register(%{conn: conn, name: name}) do
    call =
      Message.method_call("/StatusNotifierWatcher", "RegisterStatusNotifierItem",
        interface: @watcher,
        destination: @watcher,
        signature: "s",
        args: [name]
      )

    Task.start(fn ->
      case RPC.call(conn, call) do
        {:error, reason} -> Logger.warning("No tray has the icon yet: #{inspect(reason)}")
        _ -> Logger.info("The icon is in the tray")
      end
    end)
  end
end
```

It is a process of its own, and not one of the two servers: the watcher may call the item before it
answers, and a server that waits for the watcher would not reply.

## All together

The order matters. The objects are there when the registration is made, and `:rest_for_one` makes it
again if one of the processes above it restarts.

```elixir
children = [
  {DBus, [:session]},
  Tray.Status,
  {Tray.Service, bus: :session},
  {Tray.Registration, :session}
]

{:ok, _supervisor} = Supervisor.start_link(children, strategy: :rest_for_one)
```

## Seeing it

| Desktop | Needs |
|---|---|
| KDE Plasma | nothing |
| GNOME | the extension [AppIndicator and KStatusNotifierItem Support](https://extensions.gnome.org/extension/615/appindicator-support/), which Ubuntu has already |
| A bar, such as Waybar | its module `tray` in the configuration |

If the icon does not show, the program says why when it starts. "No tray has the icon yet" means that
no program on the bus is the watcher. This lists the icons that the watcher knows:

```sh
busctl --user get-property org.kde.StatusNotifierWatcher /StatusNotifierWatcher \
  org.kde.StatusNotifierWatcher RegisteredStatusNotifierItems
```
