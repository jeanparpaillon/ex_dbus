defmodule DBus.PropertiesTest do
  use DBus.BusCase

  import ExUnit.CaptureLog

  alias DBus.Connection
  alias DBus.Message
  alias DBus.Server

  require Message

  defmodule Heater.Interface do
    use DBus.Interface, name: "org.example.exdbus.Heater"

    property "Model", "s", :read, emits_changed: :const
    property "Target", "d", :readwrite, emits_changed: :invalidates
    property "Reads", "u", :read, emits_changed: false
    property "Rooms", "as", :read
    property "Extra", "v", :read
    property "Key", "s", :write
    property "Limit", "u", :readwrite
  end

  defmodule Broken.Interface do
    use DBus.Interface, name: "org.example.exdbus.Broken"

    property "Good", "s", :readwrite
    property "Raises", "s", :read
  end

  defmodule Wrong.Interface do
    use DBus.Interface, name: "org.example.exdbus.Wrong"

    property "NotANumber", "u", :read
    property "Good", "s", :read
  end

  defmodule Heater do
    use DBus.Server, interfaces: [Heater.Interface, Broken.Interface, Wrong.Interface]

    @impl true
    def init(_args), do: {:ok, %{reads: 0, target: 19.5, limit: 25}}

    @impl true
    def handle_method(_member, _args, _call, state), do: {:reply, [], state}

    @impl true
    def handle_get("Model", _call, state), do: {:reply, "H-1", state}
    def handle_get("Target", _call, state), do: {:reply, state.target, state}
    def handle_get("Limit", _call, state), do: {:reply, state.limit, state}

    def handle_get("Reads", _call, state) do
      state = %{state | reads: state.reads + 1}
      {:reply, state.reads, state}
    end

    def handle_get("Rooms", _call, state), do: {:reply, ["hall", "attic"], state}

    def handle_get("Extra", _call, state) do
      {:reply, Message.dbus_variant(type: :int16, value: -3), state}
    end

    def handle_get("Good", _call, state), do: {:reply, "good", state}
    def handle_get("Raises", _call, _state), do: raise("no paper")
    def handle_get("NotANumber", _call, state), do: {:reply, "one", state}

    @impl true
    def handle_set("Target", value, _call, _state) when value > 30.0 do
      raise DBus.Error.InvalidArgs, message: "Too hot"
    end

    def handle_set("Target", value, _call, state), do: {:ok, %{state | target: value}}
    def handle_set("Limit", value, _call, state), do: {:ok, %{state | limit: value}}
    def handle_set(_name, _value, _call, state), do: {:ok, state}
  end

  @path "/org/example/exdbus/Properties"
  @properties "org.freedesktop.DBus.Properties"
  @heater "org.example.exdbus.Heater"
  @broken "org.example.exdbus.Broken"
  @wrong "org.example.exdbus.Wrong"
  @failed "org.freedesktop.DBus.Error.Failed"
  @invalid_args "org.freedesktop.DBus.Error.InvalidArgs"

  setup do
    name = "org.example.exdbus.p#{System.pid()}.Properties"
    {:ok, :primary_owner} = DBus.Bus.request_name(DBus.get_proxy(:session), name)

    start_supervised!(%{
      id: :heater,
      start: {Server, :start_link, [Heater, [], [conn: DBus.get_conn(:session), path: @path]]},
      restart: :temporary
    })

    {:ok, name: name}
  end

  describe "dbus-send" do
    @describetag :dbus_send

    test "reads a property with Get, in its type", %{name: name} do
      for {property, value} <- [
            {"Model", ~s(variant string "H-1")},
            {"Target", "variant double 19.5"},
            {"Reads", "variant uint32 1"},
            {"Extra", "variant variant int16 -3"}
          ] do
        assert {output, 0} = dbus_send(name, "Get", [@heater, property])
        assert squeeze(output) =~ value
      end
    end

    test "reads them all with GetAll, but for the one that cannot be read", %{name: name} do
      assert {output, 0} = dbus_send(name, "GetAll", [@heater])
      output = squeeze(output)

      for entry <- [
            ~s(string "Model" variant string "H-1"),
            ~s(string "Target" variant double 19.5),
            ~s(string "Reads" variant uint32 1),
            ~s(string "Rooms" variant array [ string "hall" string "attic" ])
          ] do
        assert output =~ "dict entry( #{entry} )"
      end

      refute output =~ "Key"
    end

    test "gets UnknownProperty for one that is not there", %{name: name} do
      assert {output, 1} = dbus_send(name, "Get", [@heater, "Nope"])

      assert output =~
               "Error org.freedesktop.DBus.Error.UnknownProperty: " <>
                 "Unknown property 'Nope' on interface '#{@heater}'."
    end
  end

  test "each read has the state that the one before left", %{client: client, name: name} do
    assert get(client, name, @heater, "Reads") == {:ok, 1}
    assert {:ok, %{"Reads" => 2}} = get_all(client, name, @heater)
    assert get(client, name, "", "Reads") == {:ok, 3}
  end

  test "a getter that raises fails its Get, and GetAll gives the others",
       %{client: client, name: name} do
    assert get(client, name, @broken, "Raises") ==
             {:error, {@failed, "The method call failed."}}

    assert get_all(client, name, @broken) == {:ok, %{"Good" => "good"}}
  end

  describe "Set" do
    test "changes a property, which the next Get shows", %{client: client, name: name} do
      assert set(client, name, "Target", :double, 21.0) == {:ok, :undefined}
      assert get(client, name, @heater, "Target") == {:ok, 21.0}
    end

    test "is refused on a property that can only be read", %{client: client, name: name} do
      assert set(client, name, "Model", :string, "H-2") ==
               {:error,
                {"org.freedesktop.DBus.Error.PropertyReadOnly",
                 "Property 'Model' on interface '#{@heater}' cannot be written."}}

      assert get(client, name, @heater, "Model") == {:ok, "H-1"}
    end

    test "is refused with an i for a u, and the value is as it was",
         %{client: client, name: name} do
      assert set(client, name, "Limit", :int32, 5) ==
               {:error,
                {@invalid_args,
                 "Invalid value of type 'i' for property 'Limit' on interface '#{@heater}', " <>
                   "expecting 'u'."}}

      assert get(client, name, @heater, "Limit") == {:ok, 25}
      assert set(client, name, "Limit", :uint32, 5) == {:ok, :undefined}
      assert get(client, name, @heater, "Limit") == {:ok, 5}
    end

    test "gives the error of the setter, and the value is as it was",
         %{client: client, name: name} do
      assert set(client, name, "Target", :double, 90.0) == {:error, {@invalid_args, "Too hot"}}
      assert get(client, name, @heater, "Target") == {:ok, 19.5}
    end

    # The connection publishes a reply that nobody waits for to its subscribers, and this
    # process is one: the first reply it gets is that of the `Get`.
    test "that asks for no reply is done, and gets none", %{client: client, name: name} do
      :ok = Connection.subscribe(client.conn)
      opts = [interface: @properties, destination: name]

      args = [@heater, "Target", Message.dbus_variant(type: :double, value: 21.0)]
      quiet = opts ++ [signature: "ssv", args: args, no_reply_expected: true]
      {:ok, _serial} = Connection.send(client.conn, Message.method_call(@path, "Set", quiet))

      ask = opts ++ [signature: "ss", args: [@heater, "Target"]]
      {:ok, serial} = Connection.send(client.conn, Message.method_call(@path, "Get", ask))

      conn = client.conn

      assert_receive {:dbus, ^conn, type, _serial, reply}
                     when type in [:method_return, :error],
                     5_000

      assert {Message.reply_serial(reply), Message.args(reply)} == {serial, [21.0]}
    end
  end

  # The library sees it when it writes the reply.
  test "a value that does not fit the contract gives Failed, and the next call is answered",
       %{client: client, name: name} do
    for read <- [
          fn -> get(client, name, @wrong, "NotANumber") end,
          fn -> get_all(client, name, @wrong) end
        ] do
      log =
        capture_log(fn ->
          assert read.() == {:error, {@failed, "The reply could not be sent."}}
        end)

      assert log =~ "could not be sent"
      assert get(client, name, @wrong, "Good") == {:ok, "good"}
    end
  end

  test "above an object, there is no property", %{client: client, name: name} do
    for interface <- ["", @properties, "org.freedesktop.DBus.Introspectable"] do
      assert get_all(client, name, interface, "/org/example") == {:ok, %{}}
    end

    assert {:error, {"org.freedesktop.DBus.Error.UnknownInterface", _text}} =
             get_all(client, name, @heater, "/org/example")

    assert {:error, {"org.freedesktop.DBus.Error.UnknownProperty", _text}} =
             call(client, name, "/org/example", @properties, "Get", "ss", ["", "Model"])

    # It goes on serving, `Introspect` included.
    assert {:ok, "<!DOCTYPE" <> _} =
             call(
               client,
               name,
               "/org/example",
               "org.freedesktop.DBus.Introspectable",
               "Introspect"
             )
  end

  # `busctl` asks for `GetAll`, and shows nothing at all when it fails.
  @tag :busctl
  test "busctl introspect shows the values and the flags", %{name: name} do
    {reads, others} = Map.pop!(introspect(name, @heater), ".Reads")

    # How many times it reads is its own affair.
    assert reads =~ ~r/^property u \d+ -$/

    assert others == %{
             ".Model" => ~s(property s "H-1" const),
             ".Target" => "property d 19.5 emits-invalidation writable",
             ".Rooms" => ~s(property as 2 "hall" "attic" emits-change),
             ".Extra" => "property v n -3 emits-change",
             ".Key" => "property s - writable",
             ".Limit" => "property u 25 emits-change writable"
           }

    # A getter that raises hides none of the others.
    assert introspect(name, @broken) == %{
             ".Good" => ~s(property s "good" emits-change writable),
             ".Raises" => "property s - emits-change"
           }
  end

  # The line of each member, without the alignment.
  defp introspect(name, interface) do
    {output, status} =
      System.cmd("busctl", ["--user", "introspect", name, @path, interface],
        stderr_to_stdout: true
      )

    assert status == 0, output

    for "." <> _ = line <- String.split(output, "\n"), into: %{} do
      [member, rest] = line |> squeeze() |> String.split(" ", parts: 2)
      {member, rest}
    end
  end

  defp dbus_send(name, member, args) do
    System.cmd(
      "dbus-send",
      ["--session", "--print-reply", "--dest=#{name}", @path, "#{@properties}.#{member}"] ++
        Enum.map(args, &"string:#{&1}"),
      stderr_to_stdout: true
    )
  end

  defp squeeze(output), do: output |> String.split() |> Enum.join(" ")

  defp get(client, name, interface, property) do
    call(client, name, @path, @properties, "Get", "ss", [interface, property])
  end

  defp set(client, name, property, type, value) do
    args = [@heater, property, Message.dbus_variant(type: type, value: value)]
    call(client, name, @path, @properties, "Set", "ssv", args)
  end

  # A dictionary is read as a list of pairs or as a map.
  defp get_all(client, name, interface, path \\ @path) do
    with {:ok, values} <- call(client, name, path, @properties, "GetAll", "s", [interface]) do
      {:ok, Map.new(values)}
    end
  end
end
