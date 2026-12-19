defmodule DBus.SignalsTest do
  use DBus.BusCase

  alias DBus.Connection
  alias DBus.Message
  alias DBus.Server

  require Message

  defmodule Printer.Interface do
    use DBus.Interface, name: "org.example.exdbus.Printer"

    signal "Printed" do
      arg "file", "s"
      arg "pages", "u"
    end

    signal "Idle"

    # What it emits is given by the test.
    method "Run" do
      arg "result", "s", :out
    end

    method "Say" do
      arg "what", "s", :out
    end
  end

  defmodule Printer do
    use DBus.Server, interfaces: [Printer.Interface]

    @impl true
    def init(fun), do: {:ok, fun}

    @impl true
    def handle_method("Run", [], call, fun), do: {:reply, [inspect(fun.(call))], fun}
    def handle_method("Say", [], _call, fun), do: {:reply, [<<255>>], fun}

    @impl true
    def handle_info({:printed, file, pages}, fun) do
      :ok = Server.emit(Printer.Interface, "Printed", [file, pages])
      {:noreply, fun}
    end
  end

  defmodule Lamp.Interface do
    use DBus.Interface, name: "org.example.exdbus.Lamp"

    property "Level", "u", :readwrite
    property "Color", "s", :readwrite, emits_changed: :invalidates
    property "Uptime", "u", :readwrite, emits_changed: false
    property "Broken", "s", :readwrite
  end

  # The level is bounded.
  defmodule Lamp do
    use DBus.Server, interfaces: [Lamp.Interface]

    @impl true
    def init(_args), do: {:ok, %{"Level" => 1, "Color" => "red", "Uptime" => 0}}

    @impl true
    def handle_method(_member, _args, _call, state), do: {:reply, [], state}

    @impl true
    def handle_get("Broken", _call, _state), do: raise("no light")
    def handle_get(name, _call, state), do: {:reply, state[name], state}

    @impl true
    def handle_set("Level", level, _call, state), do: {:ok, %{state | "Level" => min(level, 9)}}
    def handle_set(name, value, _call, state), do: {:ok, Map.put(state, name, value)}

    @impl true
    def handle_info({:changed, values}, state) do
      :ok = Server.properties_changed(Lamp.Interface, values)
      {:noreply, Map.merge(state, values)}
    end
  end

  @lamp "org.example.exdbus.Lamp"
  @properties "org.freedesktop.DBus.Properties"
  @path "/org/example/exdbus/Signals"
  @printer "org.example.exdbus.Printer"

  setup %{client: client} do
    name = "org.example.exdbus.p#{System.pid()}.Signals"
    {:ok, :primary_owner} = DBus.Bus.request_name(DBus.get_proxy(:session), name)
    :ok = Connection.subscribe(client.conn)
    :ok = DBus.Bus.add_match(client.bus, type: :signal, path: @path)
    {:ok, name: name}
  end

  test "a client with a match rule receives a signal, with its arguments", %{client: client} do
    server = start_server(Printer, nil)
    send(server, {:printed, "é.txt", 3})

    signal = next_signal(client)
    assert Message.path(signal) == @path
    assert Message.interface(signal) == @printer
    assert Message.member(signal) == "Printed"
    assert Message.signature(signal) == "su"
    assert Message.args(signal) == ["é.txt", 3]
    assert Message.destination(signal) == nil
  end

  test "a signal is received before the reply of the handler that emits it",
       %{client: client, name: name} do
    start_server(Printer, fn _call -> Server.emit(Printer.Interface, "Idle", []) end)

    message = Message.method_call(@path, "Run", interface: @printer, destination: name)
    {:ok, serial} = Connection.send(client.conn, message)

    conn = client.conn
    assert_receive {:dbus, ^conn, type, _serial, first} when type != :error, 5_000
    assert {type, Message.member(first)} == {:signal, "Idle"}
    assert_receive {:dbus, ^conn, :method_return, _serial, reply}, 5_000
    assert {Message.reply_serial(reply), Message.args(reply)} == {serial, [":ok"]}
  end

  # What is refused is emitted first: the first signal to arrive is the one after it.
  test "a signal that the contract does not have, or with other arguments, is not sent",
       %{client: client, name: name} do
    start_server(Printer, fn _call ->
      refused =
        for {signal, args} <- [
              {"Jammed", []},
              {"Printed", ["a"]},
              {"Printed", ["a", "b"]},
              {"Idle", [1]},
              # The bus would close the connection for these.
              {"Printed", [<<255>>, 1]},
              {"Printed", ["a\0b", 1]}
            ] do
          {:error, reason} = Server.emit(Printer.Interface, signal, args)
          if is_tuple(reason), do: elem(reason, 0), else: reason
        end

      :ok = Server.emit(Printer.Interface, "Idle", [])
      refused
    end)

    assert call(client, name, @path, @printer, "Run") ==
             {:ok, inspect([:unknown_signal] ++ List.duplicate(:marshal, 5))}

    assert client |> next_signal() |> Message.member() == "Idle"
  end

  test "a reply that the bus would refuse is Failed, and the connection goes on",
       %{client: client, name: name} do
    start_server(Printer, fn _call -> :here end)

    assert {:error, {"org.freedesktop.DBus.Error.Failed", _text}} =
             call(client, name, @path, @printer, "Say")

    assert call(client, name, @path, @printer, "Run") == {:ok, ":here"}
  end

  # The client has a rule for it, and is not the one it is for. The other has none.
  test "a signal with a destination goes to that connection alone", %{client: client, name: name} do
    other = start_client(:other)
    :ok = Connection.subscribe(other.conn)

    start_server(Printer, fn call ->
      :ok = Server.emit(Printer.Interface, "Printed", ["yours", 1], destination: call.sender)
      :ok = Server.emit(Printer.Interface, "Printed", ["all", 1])
    end)

    assert call(other, name, @path, @printer, "Run") == {:ok, ":ok"}
    assert other |> next_signal() |> Message.args() == ["yours", 1]
    assert client |> next_signal() |> Message.args() == ["all", 1]
  end

  test "a server cannot emit before it is served" do
    test = self()

    defmodule Early do
      use DBus.Server, interfaces: [Printer.Interface]

      @impl true
      def init(test) do
        send(test, {:early, Server.emit(Printer.Interface, "Idle", [])})
        {:ok, nil}
      end

      @impl true
      def handle_method(_member, _args, _call, state), do: {:reply, [], state}
    end

    start_server(Early, test)
    assert_received {:early, {:error, :not_serving}}
  end

  test "a connection that has ended is an error", %{client: client, name: name} do
    test = self()

    server =
      start_server(Printer, fn call ->
        :ok = Connection.stop(call.conn)
        send(test, {:emitted, Server.emit(Printer.Interface, "Idle", [])})
      end)

    ref = Process.monitor(server)

    {:ok, _serial} =
      Connection.send(
        client.conn,
        Message.method_call(@path, "Run", interface: @printer, destination: name)
      )

    assert_receive {:emitted, {:error, _reason}}, 5_000
    assert_receive {:DOWN, ^ref, :process, _pid, {:shutdown, {:connection_down, _}}}, 5_000
  end

  describe "PropertiesChanged" do
    setup do
      {:ok, server: start_server(Lamp, nil)}
    end

    test "follows a Set with the value that Get gives, before the reply",
         %{client: client, name: name} do
      args = [@lamp, "Level", Message.dbus_variant(type: :uint32, value: 12)]
      opts = [interface: @properties, destination: name, signature: "ssv", args: args]
      {:ok, serial} = Connection.send(client.conn, Message.method_call(@path, "Set", opts))

      conn = client.conn
      assert_receive {:dbus, ^conn, type, _serial, first}, 5_000
      assert {type, Message.path(first)} == {:signal, @path}

      assert {Message.interface(first), Message.member(first)} ==
               {@properties, "PropertiesChanged"}

      assert Message.signature(first) == "sa{sv}as"
      level = Message.dbus_variant(type: :uint32, value: 9)
      assert Message.typed_args(first) == [@lamp, %{"Level" => level}, []]

      assert_receive {:dbus, ^conn, :method_return, _serial, reply}, 5_000
      assert {Message.reply_serial(reply), Message.args(reply)} == {serial, []}
    end

    # The property that says nothing is set first, and the first signal is the next one's.
    test "has the name alone for :invalidates, and is not sent for false",
         %{client: client, name: name} do
      assert set(client, name, "Uptime", :uint32, 3) == {:ok, :undefined}
      assert set(client, name, "Color", :string, "blue") == {:ok, :undefined}

      assert client |> next_signal() |> Message.args() == [@lamp, %{}, ["Color"]]
    end

    test "is not sent when the getter fails, whose error the client gets",
         %{client: client, name: name} do
      assert {:error, {"org.freedesktop.DBus.Error.Failed", _text}} =
               set(client, name, "Broken", :string, "a")

      assert set(client, name, "Level", :uint32, 2) == {:ok, :undefined}
      assert client |> next_signal() |> Message.args() == [@lamp, %{"Level" => 2}, []]
    end

    test "is sent for a change that starts in the application",
         %{client: client, name: name, server: server} do
      send(server, {:changed, %{"Level" => 5, "Color" => "blue", "Uptime" => 1}})
      assert client |> next_signal() |> Message.args() == [@lamp, %{"Level" => 5}, ["Color"]]

      assert call(client, name, @path, @properties, "Get", "ss", [@lamp, "Level"]) == {:ok, 5}
    end

    @tag :busctl
    test "is in the introspection data", %{name: name} do
      assert introspect(name, @properties) =~ ~r/^\.PropertiesChanged +signal +sa\{sv\}as +- +-$/m
    end
  end

  @tag :busctl
  test "busctl introspect lists the signals", %{name: name} do
    start_server(Printer, nil)
    output = introspect(name, @printer)

    assert output =~ ~r/^\.Printed +signal +su +- +-$/m
    assert output =~ ~r/^\.Idle +signal +- +- +-$/m
  end

  defp start_server(module, args) do
    start_supervised!(%{
      id: :server,
      start: {Server, :start_link, [module, args, [conn: DBus.get_conn(:session), path: @path]]},
      restart: :temporary
    })
  end

  defp set(client, name, property, type, value) do
    args = [@lamp, property, Message.dbus_variant(type: type, value: value)]
    call(client, name, @path, @properties, "Set", "ssv", args)
  end

  defp introspect(name, interface) do
    {output, status} =
      System.cmd("busctl", ["--user", "introspect", name, @path, interface],
        stderr_to_stdout: true
      )

    assert status == 0, output
    output
  end

  # The bus sends a connection the signal of its own name, whatever its rules.
  defp next_signal(client) do
    conn = client.conn
    assert_receive {:dbus, ^conn, :signal, _serial, message}, 5_000
    if Message.path(message) == @path, do: message, else: next_signal(client)
  end
end
