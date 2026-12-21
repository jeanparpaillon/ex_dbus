defmodule DBus.TrayIconTest.WatcherInterface do
  @moduledoc false
  use DBus.Interface, name: "org.kde.StatusNotifierWatcher"

  method "RegisterStatusNotifierItem" do
    arg "service", "s", :in
  end
end

defmodule DBus.TrayIconTest.Watcher do
  @moduledoc false
  use DBus.Server, interfaces: [DBus.TrayIconTest.WatcherInterface]

  @impl true
  def init(tell: name), do: {:ok, name}

  @impl true
  def handle_method("RegisterStatusNotifierItem", [item], call, name) do
    send(name, {:registered, item, call.sender})
    {:reply, [], name}
  end
end

defmodule DBus.TrayIconTest.Host do
  @moduledoc false
  use DBus.Service, name: "org.kde.StatusNotifierWatcher"

  object "/StatusNotifierWatcher", DBus.TrayIconTest.Watcher, tell: DBus.TrayIconTest
end

defmodule DBus.TrayIconTest do
  # Runs `examples/tray_icon.exs` in another VM. The test is the host that shows the icon:
  # it has the name of the watcher, and calls the item as Waybar and GNOME do.
  use DBus.BusCase

  alias DBus.{Bus, Connection, Message}
  alias DBus.TrayIconTest.Host

  require DBus.Message

  @moduletag timeout: 120_000

  # The first command of the guide.
  @external_resource "guides/tray-icon.md"
  @command "guides/tray-icon.md"
           |> File.read!()
           |> DBus.CodeBlocks.blocks("sh")
           |> hd()
           |> String.trim()
  # It starts a VM, and may compile.
  @started 60_000
  @timeout 5_000

  @item "org.kde.StatusNotifierItem"
  @menu "com.canonical.dbusmenu"
  @properties "org.freedesktop.DBus.Properties"

  setup do
    Process.register(self(), DBus.TrayIconTest)
    :ok
  end

  test "the icon registers, and its menu changes it", %{client: client} do
    start_watcher()
    start_program(@command)
    item = registered()

    assert {:ok, properties} =
             call(client, item, "/StatusNotifierItem", @properties, "GetAll", "s", [@item])

    assert %{
             "Category" => "ApplicationStatus",
             "Id" => "ex_dbus_tray_icon",
             "Status" => "Active",
             "Menu" => "/MenuBar",
             "IconName" => "media-playback-start-symbolic",
             "ToolTip" => {"", [], "ex_dbus", "Running"}
           } = properties

    assert {:ok, 2} = property(client, item, "/MenuBar", @menu, "Version")

    # As GNOME asks, for two properties, and then for all those of each item.
    names = ["type", "children-display"]

    assert menu(client, item, "GetLayout", "iias", [0, -1, names]) ==
             {:ok,
              {1,
               {0, %{"children-display" => "submenu"},
                [{1, %{}, []}, {2, %{"type" => "separator"}, []}, {3, %{}, []}]}}}

    assert menu(client, item, "GetGroupProperties", "aias", [[1, 3], []]) ==
             {:ok,
              [
                {1, %{"label" => "Paused", "toggle-type" => "checkmark", "toggle-state" => 0}},
                {3, %{"label" => "Quit"}}
              ]}

    assert menu(client, item, "GetProperty", "is", [3, "label"]) == {:ok, "Quit"}
    assert menu(client, item, "AboutToShow", "i", [0]) == {:ok, false}

    assert {:error, {"org.freedesktop.DBus.Error.InvalidArgs", "there is no item 9"}} =
             menu(client, item, "AboutToShow", "i", [9])

    :ok = Connection.subscribe(client.conn)
    :ok = Bus.add_match(client.bus, type: :signal, sender: item)

    click(client, item, 1)

    assert signals(client, 3) == %{
             "NewIcon" => [],
             "NewToolTip" => [],
             "ItemsPropertiesUpdated" => [[{1, %{"toggle-state" => 1}}], []]
           }

    assert property(client, item, "/StatusNotifierItem", @item, "IconName") ==
             {:ok, "media-playback-pause-symbolic"}

    assert property(client, item, "/StatusNotifierItem", @item, "ToolTip") ==
             {:ok, {"", [], "ex_dbus", "Paused"}}

    # A click on the icon itself does the same.
    assert {:ok, _} = activate(client, item)

    assert signals(client, 3) == %{
             "NewIcon" => [],
             "NewToolTip" => [],
             "ItemsPropertiesUpdated" => [[{1, %{"toggle-state" => 0}}], []]
           }

    assert property(client, item, "/StatusNotifierItem", @item, "IconName") ==
             {:ok, "media-playback-start-symbolic"}
  end

  test "the icon waits for a tray, and is in the next one too" do
    port = start_program(@command)
    await_output(port, "No tray has the icon yet")

    start_watcher()
    item = registered()

    stop_supervised!(Host)
    start_watcher()
    assert registered() == item
  end

  test "Quit ends the program", %{client: client} do
    start_watcher()
    port = start_program(@command)
    item = registered()

    click(client, item, 3)
    assert await_exit(port) == 0
  end

  defp start_watcher, do: start_supervised!({Host, bus: :session})

  # The item registers the unique name of its connection, the one that the bus saw call.
  defp registered do
    assert_receive {:registered, item, sender}, @started
    assert ":" <> _ = item
    assert item == sender
    item
  end

  defp menu(client, item, method, signature, args) do
    call(client, item, "/MenuBar", @menu, method, signature, args)
  end

  defp click(client, item, id) do
    data = Message.dbus_variant(type: :int32, value: 0)
    assert {:ok, _} = menu(client, item, "Event", "isvu", [id, "clicked", data, 0])
  end

  defp activate(client, item) do
    call(client, item, "/StatusNotifierItem", @item, "Activate", "ii", [0, 0])
  end

  defp property(client, item, path, interface, name) do
    call(client, item, path, @properties, "Get", "ss", [interface, name])
  end

  # The arguments of the next signals by their names: the two objects are two processes,
  # and either may be the first.
  defp signals(%{conn: conn}, count) do
    for _signal <- 1..count, into: %{} do
      assert_receive {:dbus, ^conn, :signal, _serial, message}, @timeout
      {Message.member(message), Message.args(message)}
    end
  end

  defp await_output(port, text, output \\ "") do
    if output =~ text do
      output
    else
      receive do
        {^port, {:data, data}} -> await_output(port, text, output <> data)
        {^port, {:exit_status, status}} -> flunk("ended with the status #{status}:\n#{output}")
      after
        @started -> flunk("did not print #{text}:\n#{output}")
      end
    end
  end

  defp await_exit(port) do
    receive do
      {^port, {:exit_status, status}} -> status
    after
      @timeout -> flunk("the program did not end")
    end
  end
end
