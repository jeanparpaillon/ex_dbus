defmodule DBus.ServerDispatchTest do
  use ExUnit.Case, async: true

  import DBus.IntrospectionXml
  import ExUnit.CaptureLog

  alias DBus.Call
  alias DBus.Error.AccessDenied
  alias DBus.Message
  alias DBus.Server
  alias DBus.Server.Dispatch
  alias DBus.Server.Testing

  require Message

  defmodule Shapes do
    use DBus.Interface, name: "org.example.exdbus.Shapes"

    method "None"

    method "One" do
      arg "pair", "(ss)", :in
    end

    method "Several" do
      arg "first", "s", :in
      arg "options", "a{sv}", :in
      arg "first", "s", :out
      arg "count", "u", :out
    end

    method "Descriptors" do
      arg "named", "a{sh}", :in
    end

    method "Open" do
      arg "opened", "a{sh}", :out
    end

    method "Shared"
  end

  defmodule Other do
    use DBus.Interface, name: "org.example.exdbus.Other"

    method "Shared"
  end

  defmodule TooLong do
    use DBus.Error, name: "org.example.Error.TooLong"
  end

  # It does what the state says.
  defmodule Refuser do
    use DBus.Server, interfaces: [Other]

    @impl true
    def handle_method("Shared", [], _call, {:before, what}) do
      case what do
        :values -> {:reply, [], :changed}
        {:error, name, text} -> {:error, name, text, :changed}
        :later -> {:noreply, :changed}
        {:return, term} -> term
        {:raise, exception} -> raise exception
        {:exit, reason} -> exit(reason)
        {:throw, value} -> throw(value)
      end
    end
  end

  # It answers with what it was given, whatever the contract says.
  defmodule Mirror do
    use DBus.Server, interfaces: [Shapes, Other]

    @impl true
    def handle_method(member, args, call, state), do: {:reply, [member, args, call], state + 1}
  end

  # It has a method of the name that the library answers.
  defmodule OwnIntrospect do
    use DBus.Interface, name: "org.example.exdbus.OwnIntrospect"

    method "Introspect"
  end

  defmodule OwnMirror do
    use DBus.Server, interfaces: [OwnIntrospect]

    @impl true
    def handle_method(member, args, call, state), do: {:reply, [member, args, call], state + 1}
  end

  defmodule Player do
    use DBus.Interface, name: "org.example.exdbus.Player"

    property "Title", "s", :read
    property "Volume", "d", :readwrite, emits_changed: false
    property "Key", "s", :write
    property "Shared", "u", :read
    property "Mixed", "s", :read
  end

  defmodule Again do
    use DBus.Interface, name: "org.example.exdbus.Again"

    property "Count", "u", :readwrite, emits_changed: false
    property "Any", "v", :readwrite, emits_changed: false
  end

  defmodule Radio do
    use DBus.Interface, name: "org.example.exdbus.Radio"

    property "Shared", "s", :read
    property "Mixed", "s", :write
    property "Station", "s", :read

    method "Get"
  end

  # Each getter answers with its rank, the interface and the member of its call, and the
  # setter keeps what it was given, unless the state says what they do instead.
  defmodule Device do
    use DBus.Server, interfaces: [Player, Radio, Other, Again]

    @impl true
    def handle_method(member, args, _call, state), do: {:reply, [member, args], state}

    @impl true
    def handle_get(name, call, state) do
      state = %{state | count: state.count + 1}

      case state.does[name] do
        nil -> {:reply, {state.count, call.interface, call.member}, state}
        {:error, name, text} -> {:error, name, text, state}
        {:return, term} -> term
        {:raise, exception} -> raise exception
      end
    end

    @impl true
    def handle_set(name, value, call, state) do
      state = %{state | count: state.count + 1}

      case state.does[name] do
        nil -> {:ok, Map.put(state, :set, {name, value, call.interface, call.member})}
        {:error, name, text} -> {:error, name, text, state}
        {:return, term} -> term
        {:raise, exception} -> raise exception
      end
    end
  end

  defmodule Mover do
    use DBus.Interface, name: "org.example.exdbus.Mover"

    signal "Stopped"

    signal "Moved" do
      arg "to", "(ii)"
      arg "options", "a{sv}"
    end

    method "Run"
  end

  # It runs the function that is its state, and answers with the result.
  defmodule Runner do
    use DBus.Server, interfaces: [Mover, Other]

    @impl true
    def handle_method("Run", [], call, fun), do: {:reply, [fun.(call)], fun}

    @impl true
    def handle_info(msg, fun), do: {:noreply, fun.(msg)}
  end

  defmodule Lamp do
    use DBus.Interface, name: "org.example.exdbus.Lamp"

    property "Model", "s", :read, emits_changed: :const
    property "Level", "u", :readwrite
    property "Color", "s", :readwrite, emits_changed: :invalidates
    property "Uptime", "u", :readwrite, emits_changed: false
    property "Code", "s", :write
    property "Name", "s", :read
    property "Size", "u", :read, emits_changed: :invalidates
  end

  # The setter bounds the level. What `get` gives is the state's to say, when it says it.
  defmodule Light do
    use DBus.Server, interfaces: [Lamp]

    @impl true
    def handle_method(_member, _args, _call, state), do: {:reply, [], state}

    @impl true
    def handle_get("Level", call, %{get: get}), do: get.(call)

    def handle_get("Level", call, state) do
      {:reply, state.level, Map.put(state, :read_for, {call.interface, call.member})}
    end

    @impl true
    def handle_set("Level", 13, _call, state) do
      {:error, "org.example.Error.Unlucky", "Not this one", %{state | level: 12}}
    end

    def handle_set("Level", level, _call, state), do: {:ok, %{state | level: min(level, 100)}}
    def handle_set(_name, _value, _call, state), do: {:ok, state}

    @impl true
    def handle_info({interface, values}, _state) do
      {:noreply, Server.properties_changed(interface, values)}
    end
  end

  @introspectable "org.freedesktop.DBus.Introspectable"
  @lamp "org.example.exdbus.Lamp"
  @properties "org.freedesktop.DBus.Properties"
  @player "org.example.exdbus.Player"
  @radio "org.example.exdbus.Radio"
  @again "org.example.exdbus.Again"
  @unknown_property "org.freedesktop.DBus.Error.UnknownProperty"
  @property_read_only "org.freedesktop.DBus.Error.PropertyReadOnly"
  @access_denied "org.freedesktop.DBus.Error.AccessDenied"
  @shapes "org.example.exdbus.Shapes"
  @other "org.example.exdbus.Other"
  @unknown_interface "org.freedesktop.DBus.Error.UnknownInterface"
  @unknown_method "org.freedesktop.DBus.Error.UnknownMethod"
  @failed "org.freedesktop.DBus.Error.Failed"
  @invalid_args "org.freedesktop.DBus.Error.InvalidArgs"

  describe "a call is refused" do
    test "when it names an interface that is not declared" do
      assert refused("None", interface: "org.example.exdbus.Nope") ==
               {@unknown_interface, "Unknown interface 'org.example.exdbus.Nope'."}
    end

    # `None` is a method of the other interface.
    test "when the interface it names has no such method" do
      assert refused("None", interface: @other) ==
               {@unknown_method, "Unknown method 'None' on interface '#{@other}'."}
    end

    test "when it names no interface and none has the method" do
      assert refused("Nope", []) == {@unknown_method, "Unknown method 'Nope'."}
    end

    test "when it names no interface and several have the method" do
      assert {@unknown_method, text} = refused("Shared", [])
      assert text =~ "must name one"
      assert text =~ "'#{@shapes}', '#{@other}'"
    end

    test "when its arguments are not of the types of the contract" do
      assert refused("One", interface: @shapes, signature: "i", args: [1]) ==
               {@invalid_args,
                "Invalid arguments 'i' to call #{@shapes}.One(), expecting '(ss)'."}

      # The same body as `(ss)` once it is decoded.
      assert {@invalid_args, _text} = refused("One", signature: "ss", args: ["a", "b"])
      assert {@invalid_args, _text} = refused("One", [])
      assert {@invalid_args, _text} = refused("None", signature: "s", args: ["a"])
    end

    test "and the error answers it" do
      {:refused, error, []} = Dispatch.resolve(Mirror, nil, received("Nope", []))

      assert Message.type(error) == :error
      assert Message.reply_serial(error) == 7
    end
  end

  describe "a call is for the handler" do
    test "when it names the interface of the method" do
      for interface <- [@shapes, @other] do
        message = received("Shared", interface: interface)

        assert {{:method, [], []}, %Call{interface: ^interface}, []} =
                 Dispatch.resolve(Mirror, self(), message)
      end
    end

    test "when it names no interface and exactly one has the method" do
      message = received("None", [])
      assert {{:method, [], []}, %Call{} = call, []} = Dispatch.resolve(Mirror, self(), message)

      assert call.interface == @shapes
      assert call.member == "None"
      assert call.path == "/org/example/exdbus"
      assert call.sender == nil
      assert call.message == message
      assert call.conn == self()
      assert call.method.name == "None"
    end
  end

  describe "the library answers Introspect" do
    test "when the call names its interface, whatever the application has" do
      for module <- [Mirror, OwnMirror] do
        message = received("Introspect", interface: @introspectable)

        assert {:introspect, %Call{interface: @introspectable} = call, []} =
                 Dispatch.resolve(module, self(), message)

        assert call.method.out_signature == "s"
      end
    end

    test "when it names no interface and the application has no such method" do
      assert {:introspect, %Call{interface: @introspectable}, []} =
               Dispatch.resolve(Mirror, self(), received("Introspect", []))
    end

    test "but not when it names none and the application has one" do
      assert {{:method, [], []}, %Call{interface: "org.example.exdbus.OwnIntrospect"}, []} =
               Dispatch.resolve(OwnMirror, self(), received("Introspect", []))
    end

    test "and refuses another method, or arguments" do
      assert refused("Nope", interface: @introspectable) ==
               {@unknown_method, "Unknown method 'Nope' on interface '#{@introspectable}'."}

      assert refused("Introspect", interface: @introspectable, signature: "s", args: ["a"]) ==
               {@invalid_args,
                "Invalid arguments 's' to call #{@introspectable}.Introspect(), expecting ''."}
    end

    test "with the contracts of the application, the standard ones, then the children" do
      assert [xml] = Dispatch.introspect(Mirror, ["b", "a"])

      assert parse(xml) ==
               {"node", [],
                Enum.map(
                  [Shapes, Other] ++
                    [
                      DBus.Interfaces.Introspectable,
                      DBus.Interfaces.Properties,
                      DBus.Interfaces.Peer
                    ],
                  &expected/1
                ) ++ [{"node", [{"name", "a"}], []}, {"node", [{"name", "b"}], []}]}
    end
  end

  describe "Get gives" do
    test "the value of the getter, whose call names the interface of the property" do
      for {interface, name} <- [{@player, "Title"}, {@player, "Shared"}, {@radio, "Shared"}] do
        assert get(name, interface: interface) == {:reply, {1, interface, "Get"}, 1}
      end
    end

    test "that of the one interface that has the property, when the call names none" do
      assert get("Station", []) == {:reply, {1, @radio, "Get"}, 1}
    end

    test "InvalidArgs for other arguments than two strings" do
      for {signature, args} <- [{"s", ["Title"]}, {"", []}, {"so", [@player, "/a"]}] do
        opts = [interface: @properties, signature: signature]

        assert {:error, @invalid_args, text, _state} =
                 Testing.call(Device, device(), "Get", args, opts)

        assert text ==
                 "Invalid arguments '#{signature}' to call #{@properties}.Get(), expecting 'ss'."
      end
    end

    test "UnknownInterface for one that the object does not have" do
      assert get("Title", interface: "org.example.exdbus.Nope") ==
               {:error, @unknown_interface, "Unknown interface 'org.example.exdbus.Nope'.", 0}
    end

    test "UnknownProperty for one that the interface does not have" do
      assert get("Station", interface: @player) ==
               {:error, @unknown_property,
                "Unknown property 'Station' on interface '#{@player}'.", 0}

      assert get("Nope", []) == {:error, @unknown_property, "Unknown property 'Nope'.", 0}
    end

    test "UnknownProperty for a standard interface" do
      for interface <- [@introspectable, @properties, "org.freedesktop.DBus.Peer"] do
        assert {:error, @unknown_property, _text, 0} = get("Title", interface: interface)
      end
    end

    test "UnknownProperty, when the call names no interface and several have it" do
      # One of the two `Mixed` cannot be read: it is not for the library to pick.
      for name <- ["Shared", "Mixed"] do
        assert {:error, @unknown_property, text, 0} = get(name, [])
        assert text =~ "must name one"
        assert text =~ "'#{@player}', '#{@radio}'"
      end
    end

    test "AccessDenied for one that can only be written" do
      for opts <- [[], [interface: @player]] do
        assert get("Key", opts) ==
                 {:error, @access_denied,
                  "Property 'Key' on interface '#{@player}' cannot be read.", 0}
      end
    end

    test "the error of the getter" do
      busy = {:error, "org.example.Error.Busy", "Come back"}
      assert get("Title", [], %{"Title" => busy}) == Tuple.insert_at(busy, 3, 1)

      raised = {:raise, TooLong.exception(message: "One name")}

      assert get("Title", [], %{"Title" => raised}) ==
               {:error, "org.example.Error.TooLong", "One name", 0}
    end

    test "Failed for any other exception, whose details are only in the log" do
      raised = {:raise, RuntimeError.exception("the password is hunter2")}

      log =
        capture_log(fn ->
          assert get("Title", [], %{"Title" => raised}) ==
                   {:error, @failed, "The method call failed.", 0}
        end)

      assert log =~ "The getter of #{@player}.Title on / raised"
      assert log =~ "the password is hunter2"
      assert log =~ "server_dispatch_test.exs"
    end

    test "Failed when the getter returns something else" do
      for wrong <- [{:noreply, 1}, {:error, "org.example.Error.Busy", :no_text, 1}, "Title"] do
        log =
          capture_log(fn ->
            assert {:error, @failed, _, 0} = get("Title", [], %{"Title" => {:return, wrong}})
          end)

        assert log =~ "handle_get/3 must return {:reply, value, state}"
        assert log =~ inspect(wrong)
      end

      log =
        capture_log(fn ->
          wrong = {:error, "too long", "text"}
          assert {:error, @failed, _, 0} = get("Title", [], %{"Title" => wrong})
        end)

      assert log =~ "a D-Bus error needs a name"
    end
  end

  describe "GetAll gives" do
    test "what can be read of a contract, each getter after the one before" do
      assert get_all(interface: @player) ==
               {:reply,
                %{
                  "Title" => {1, @player, "GetAll"},
                  "Volume" => {2, @player, "GetAll"},
                  "Shared" => {3, @player, "GetAll"},
                  "Mixed" => {4, @player, "GetAll"}
                }, 4}
    end

    test "nothing for a standard interface, or a contract without properties" do
      for interface <- [@introspectable, @properties, "org.freedesktop.DBus.Peer", @other] do
        assert get_all(interface: interface) == {:reply, %{}, 0}
      end
    end

    test "the properties of every contract when the call names none, but for shared names" do
      assert get_all([]) ==
               {:reply,
                %{
                  "Title" => {1, @player, "GetAll"},
                  "Volume" => {2, @player, "GetAll"},
                  "Station" => {3, @radio, "GetAll"},
                  "Count" => {4, @again, "GetAll"},
                  "Any" => {5, @again, "GetAll"}
                }, 5}
    end

    test "UnknownInterface for any other" do
      assert get_all(interface: "org.example.exdbus.Nope") ==
               {:error, @unknown_interface, "Unknown interface 'org.example.exdbus.Nope'.", 0}
    end

    test "the others when a getter returns an error, and keeps the state it returned" do
      busy = {:error, "org.example.Error.Busy", "Come back"}

      assert {:reply, values, 4} = get_all([interface: @player], %{"Title" => busy})
      assert Map.keys(values) == ["Mixed", "Shared", "Volume"]
      assert {2, _, _} = values["Volume"]
    end

    test "the others when a getter raises, with the state before it, and logs it" do
      raised = {:raise, RuntimeError.exception("no paper")}

      log =
        capture_log(fn ->
          assert {:reply, values, 3} = get_all([interface: @player], %{"Volume" => raised})
          assert Map.keys(values) == ["Mixed", "Shared", "Title"]
          assert {2, _, _} = values["Shared"]
        end)

      assert log =~ "The getter of #{@player}.Volume on / raised"
      assert log =~ "no paper"
    end
  end

  describe "a call to Properties" do
    test "that names no interface is first for a method of the application" do
      assert {{:method, [], []}, %Call{interface: @radio, member: "Get"}, []} =
               Dispatch.resolve(Device, nil, received("Get", []))

      opts = [signature: "s", args: [""]]

      assert {{:get_all, [_ | _]}, %Call{interface: @properties}, []} =
               Dispatch.resolve(Device, nil, received("GetAll", opts))
    end

    test "is answered with variants of the types of the contract" do
      opts = [interface: @properties, signature: "ss", args: [@player, "Shared"]]
      {action, call, []} = Dispatch.resolve(Device, nil, received("Get", opts))

      assert {:reply, [value] = values, _state} =
               Dispatch.run(
                 Device,
                 action,
                 call,
                 device(%{"Shared" => {:return, {:reply, 3, 0}}})
               )

      assert value == Message.dbus_variant(type: :uint32, value: 3)
      assert Message.signature(Dispatch.reply(call, values)) == "v"

      opts = [interface: @properties, signature: "s", args: [@player]]
      {_action, call, []} = Dispatch.resolve(Device, nil, received("GetAll", opts))
      assert Message.signature(Dispatch.reply(call, [%{}])) == "a{sv}"
    end

    test "has its descriptors closed" do
      for args <- [[@player, "Title"], [@player, "Nope"]] do
        opts = [interface: @properties, signature: "ss", args: args, fds: [11]]
        assert {_action, _call, [11]} = Dispatch.resolve(Device, nil, received("Get", opts))
      end
    end
  end

  describe "Set gives the setter" do
    test "the value, with a call that names the interface of the property" do
      assert set("Volume", 0.5, interface: @player) ==
               {:ok, {"Volume", 0.5, @player, "Set"}}

      assert set("Key", "secret", interface: @player) ==
               {:ok, {"Key", "secret", @player, "Set"}}
    end

    test "that of the one interface that has the property, when the call names none" do
      assert set("Key", "secret", []) == {:ok, {"Key", "secret", @player, "Set"}}
    end

    test "the bare value of a variant, whose type is in the typed arguments" do
      value = Message.dbus_variant(type: :int16, value: 3)
      assert set("Any", value, []) == {:ok, {"Any", 3, @again, "Set"}}

      typed = Message.dbus_variant(type: :variant, value: value)
      opts = [interface: @properties, signature: "ssv", args: ["", "Any", typed]]
      {{:set, _property, 3}, call, []} = Dispatch.resolve(Device, nil, received("Set", opts))
      assert Message.typed_args(call.message) == ["", "Any", typed]
    end

    test "and answers with nothing" do
      args = [@player, "Volume", Message.dbus_variant(type: :double, value: 0.5)]
      assert {:reply, [], %{count: 1}} = Testing.call(Device, device(), "Set", args)
    end
  end

  describe "Set is refused, and the state is as it was:" do
    test "InvalidArgs for other arguments than two strings and a variant" do
      for {signature, args} <- [{"ss", [@player, "Key"]}, {"sss", [@player, "Key", "a"]}] do
        opts = [interface: @properties, signature: signature]
        state = device()

        assert Testing.call(Device, state, "Set", args, opts) ==
                 {:error, @invalid_args,
                  "Invalid arguments '#{signature}' to call #{@properties}.Set(), " <>
                    "expecting 'ssv'.", state}
      end
    end

    test "UnknownInterface for one that the object does not have" do
      assert set("Volume", 0.5, interface: "org.example.exdbus.Nope") ==
               {:error, @unknown_interface, "Unknown interface 'org.example.exdbus.Nope'.", 0}
    end

    test "UnknownProperty for one that the interface does not have" do
      assert set("Station", "a", interface: @player) ==
               {:error, @unknown_property,
                "Unknown property 'Station' on interface '#{@player}'.", 0}

      assert set("Nope", "a", []) == {:error, @unknown_property, "Unknown property 'Nope'.", 0}
    end

    test "UnknownProperty for a standard interface" do
      for interface <- [@introspectable, @properties, "org.freedesktop.DBus.Peer"] do
        assert {:error, @unknown_property, _text, 0} = set("Volume", 0.5, interface: interface)
      end
    end

    # Only one of the two `Mixed` can be written: it is not for the library to pick.
    test "UnknownProperty, when the call names no interface and several have it" do
      assert {:error, @unknown_property, text, 0} = set("Mixed", "a", [])
      assert text =~ "must name one"
      assert text =~ "'#{@player}', '#{@radio}'"
    end

    test "PropertyReadOnly for one that can only be read, whatever the value" do
      for {value, signature} <- [{"a", "s"}, {3, "i"}] do
        assert set("Title", value, interface: @player, signature: signature) ==
                 {:error, @property_read_only,
                  "Property 'Title' on interface '#{@player}' cannot be written.", 0}
      end
    end

    test "InvalidArgs for a value of another type, even if it fits" do
      for {name, interface, value, signature, expected} <- [
            {"Count", @again, 5, "i", "u"},
            {"Key", @player, "/a", "o", "s"},
            {"Key", @player, ["a"], "as", "s"},
            {"Any", @again, "a", "s", "v"}
          ] do
        assert set(name, value, interface: interface, signature: signature) ==
                 {:error, @invalid_args,
                  "Invalid value of type '#{signature}' for property '#{name}' on interface " <>
                    "'#{interface}', expecting '#{expected}'.", 0}
      end

      assert {:ok, _} = set("Count", 5, signature: "u")
    end
  end

  describe "what a setter does is" do
    test "the error it raises, with the state before the call" do
      raised = {:raise, TooLong.exception(message: "One name")}

      assert set("Key", "a", [], %{"Key" => raised}) ==
               {:error, "org.example.Error.TooLong", "One name", 0}
    end

    test "the error it returns, with the state it returns" do
      busy = {:error, "org.example.Error.Busy", "Come back"}
      assert set("Key", "a", [], %{"Key" => busy}) == Tuple.insert_at(busy, 3, 1)
    end

    test "Failed for any other exception, or for another result" do
      for {does, logged} <- [
            {{:raise, RuntimeError.exception("the password is hunter2")}, "hunter2"},
            {{:return, {:noreply, 1}}, "handle_set/4 must return {:ok, state}"},
            {{:return, {:reply, [], 1}}, "handle_set/4 must return {:ok, state}"},
            {{:error, "too long", "text"}, "a D-Bus error needs a name"}
          ] do
        log =
          capture_log(fn ->
            assert set("Key", "a", [], %{"Key" => does}) ==
                     {:error, @failed, "The method call failed.", 0}
          end)

        assert log =~ "The setter of #{@player}.Key on / raised"
        assert log =~ logged
      end
    end
  end

  test "DBus.Server.Testing.set/5 refuses a value that no caller could send" do
    assert_raise ArgumentError, fn -> set("Key", 3, []) end
    assert_raise ArgumentError, ~r/one complete type/, fn -> set("Key", "a", signature: "ss") end
  end

  test "the arguments are a list, one element per argument" do
    assert {:reply, ["None", [], _call], 2} = Testing.call(Mirror, 1, "None", [])

    assert {:reply, ["One", [{"a", "b"}], _call], 2} =
             Testing.call(Mirror, 1, "One", [{"a", "b"}])

    assert {:reply, ["Several", ["a", options], _call], 2} =
             Testing.call(Mirror, 1, "Several", ["a", %{"k" => 3}])

    assert Enum.to_list(options) == [{"k", 3}]
  end

  test "bytes are given to a handler as a binary, sent as one or as a list" do
    for bytes <- [<<1, 2>>, [1, 2]] do
      assert Testing.call(Panel.Server, %{}, "Paint", [bytes, 1.0]) == {:reply, [<<1, 2>>], %{}}
      assert Testing.set(Panel.Server, %{}, "Key", bytes) == {:ok, %{"Key" => <<1, 2>>}}
    end
  end

  test "the reply has the types of the contract, and answers the call" do
    message = received("Several", signature: "sa{sv}", args: ["a", %{}])
    {{:method, _args, []}, call, []} = Dispatch.resolve(Mirror, nil, message)
    reply = Dispatch.reply(call, ["a", 3])

    assert Message.type(reply) == :method_return
    assert Message.reply_serial(reply) == 7
    assert Message.signature(reply) == "su"
    assert Message.args(reply) == ["a", 3]
  end

  # The handler of `Refuser` changes the state before it does anything else.
  describe "what a handler does is" do
    test "a reply, when it returns values" do
      assert run(:values) == {:reply, [], :changed}
    end

    test "an error, when it returns one" do
      assert run({:error, "org.example.Error.Busy", "Come back"}) ==
               {:error, "org.example.Error.Busy", "Come back", :changed}
    end

    test "nothing for now, when it returns no reply" do
      assert run(:later) == {:noreply, :changed}
    end

    test "the error it raises, with the state before the call" do
      for {exception, name, text} <- [
            {DBus.Error.exception(name: "org.example.Error.Busy", message: "Come back"),
             "org.example.Error.Busy", "Come back"},
            {TooLong.exception(message: "One name"), "org.example.Error.TooLong", "One name"},
            {TooLong.exception([]), "org.example.Error.TooLong", "org.example.Error.TooLong"},
            {AccessDenied.exception(message: "No"), "org.freedesktop.DBus.Error.AccessDenied",
             "No"}
          ] do
        assert run({:raise, exception}) == {:error, name, text, :before}
      end
    end

    test "Failed for any other exception, whose details are only in the log" do
      log =
        capture_log(fn ->
          assert run({:raise, RuntimeError.exception("the password is hunter2")}) ==
                   {:error, @failed, "The method call failed.", :before}
        end)

      assert log =~ "the password is hunter2"
      assert log =~ "#{@other}.Shared on /"
      # The stack trace.
      assert log =~ "server_dispatch_test.exs"
    end

    test "Failed when it returns something else" do
      for wrong <- [
            {:reply, "not a list", :changed},
            {:error, "org.example.Error.Busy", :no_text, :changed},
            :ok
          ] do
        log = capture_log(fn -> assert {:error, @failed, _, :before} = run({:return, wrong}) end)
        assert log =~ "must return {:reply, values, state}"
        assert log =~ inspect(wrong)
      end
    end

    # A bus closes the connection that sends such a name.
    test "Failed when the name of its error is not one" do
      for name <- ["too long", "TooLong", ""], how <- [:return, :raise] do
        wrong =
          case how do
            :return -> {:error, name, "text"}
            :raise -> {:raise, %DBus.Error{name: name, message: "text"}}
          end

        log = capture_log(fn -> assert {:error, @failed, _, :before} = run(wrong) end)
        assert log =~ "DBus.Error" or log =~ "a D-Bus error needs a name"
      end
    end

    test "not caught, when it exits or throws" do
      assert catch_exit(run({:exit, :no_paper})) == :no_paper
      assert catch_throw(run({:throw, :no_paper})) == :no_paper
    end
  end

  describe "the descriptors of a call" do
    test "are in the arguments of the handler, and those that are not are to be closed" do
      message = received("Descriptors", signature: "a{sh}", args: [%{"a" => 1}], fds: [11, 12])
      assert {{:method, args, [12]} = action, call, [11]} = Dispatch.resolve(Mirror, nil, message)
      assert args == [%{"a" => 12}]

      # Where it would find the numbers of descriptors that are closed.
      assert Message.fd(0, call.message) == {:error, {:bad_fd_index, 0}}

      assert {:reply, ["Descriptors", ^args, ^call], 1} = Dispatch.run(Mirror, action, call, 0)
    end

    test "are to be closed, and out of the handler's reach, when the contract has none" do
      assert {{:method, [], []}, call, [11, 12]} =
               Dispatch.resolve(Mirror, nil, received("None", fds: [11, 12]))

      assert Message.fd(0, call.message) == {:error, {:bad_fd_index, 0}}
    end

    test "are to be closed when an index has none, and no handler sees the call" do
      message = received("Descriptors", signature: "a{sh}", args: [%{"a" => 2}], fds: [11, 12])
      assert {:refused, error, [11, 12]} = Dispatch.resolve(Mirror, nil, message)
      assert Message.error_name(error) == @invalid_args

      assert Message.args(error) == [
               "Invalid arguments to call org.example.exdbus.Shapes.Descriptors(): " <>
                 "no file descriptor of index 2."
             ]
    end

    test "are to be closed when the call is refused" do
      for {member, opts} <- [
            {"Nope", []},
            {"None", [interface: "org.example.exdbus.Nope"]},
            {"Shared", []},
            {"Descriptors", [signature: "h", args: [0]]}
          ] do
        message = received(member, [fds: [11]] ++ opts)
        assert {:refused, _error, [11]} = Dispatch.resolve(Mirror, nil, message)
      end
    end
  end

  test "the descriptors of a reply go with it" do
    {{:method, [], []}, call, []} = Dispatch.resolve(Mirror, nil, received("Open", []))
    reply = Dispatch.reply(call, [%{"a" => 11}])
    assert Message.args(reply) == [%{"a" => 0}]
    assert Message.dbus_message(reply, :fds) == [11]
  end

  describe "DBus.Server.Testing.call/5" do
    test "gives descriptors to the handler as they are, and returns them so" do
      assert {:reply, ["Descriptors", [%{"a" => 11, "b" => 11}], _call], 2} =
               Testing.call(Mirror, 1, "Descriptors", [%{"a" => 11, "b" => 11}])

      echo = {:return, {:reply, [11], :state}}
      assert Testing.call(Refuser, {:before, echo}, "Shared", []) == {:reply, [11], :state}
    end

    test "returns what the handler did" do
      state = %{greeting: "Hi"}
      assert Testing.call(Hello.Server, state, "SayHello", ["Ada"]) == {:reply, ["Hi Ada"], state}
    end

    test "gives the signals of the handler to the process of the test" do
      Testing.call(Hello.Server, %{greeting: "Hi"}, "SayHello", ["Ada"])
      assert_received {:dbus_signal, Hello.Interface, "Greeted", ["Ada"]}
    end

    test "returns the error of a call that is refused, and the state as it was" do
      assert Testing.call(Hello.Server, :state, "SayHello", [3], signature: "i") ==
               {:error, @invalid_args,
                "Invalid arguments 'i' to call org.example.Hello.SayHello(), expecting 's'.",
                :state}

      # Arguments that nothing gives a type to do not hide the reason.
      assert {:error, @unknown_method, _text, :state} =
               Testing.call(Hello.Server, :state, "SayBye", ["Ada"])
    end

    test "says where the call comes from" do
      assert {:reply, [_, _, %Call{sender: ":1.0", path: "/"}], 2} =
               Testing.call(Mirror, 1, "None", [])

      opts = [interface: @other, sender: ":1.7", path: "/a"]

      assert {:reply, [_, _, %Call{sender: ":1.7", path: "/a", interface: @other}], 2} =
               Testing.call(Mirror, 1, "Shared", [], opts)
    end

    test "answers Introspect, as an object with none below it" do
      assert {:reply, values, :state} = Testing.call(Mirror, :state, "Introspect", [])
      assert values == Dispatch.introspect(Mirror, [])
    end

    test "refuses arguments that no caller could send" do
      for args <- [[3], [], ["Ada", "Bob"]] do
        assert_raise ArgumentError, ~r/do not fit the signature "s"/, fn ->
          Testing.call(Hello.Server, %{}, "SayHello", args)
        end
      end
    end
  end

  describe "DBus.Server.emit sends" do
    test "a signal of the contract, in its types" do
      assert emit([Mover, "Stopped", []]) == :ok
      assert_received {:dbus_signal, Mover, "Stopped", []}

      options = %{"speed" => Message.dbus_variant(type: :double, value: 0.5)}
      assert emit([Mover, "Moved", [{1, -2}, options]]) == :ok
      assert_received {:dbus_signal, Mover, "Moved", [{1, -2}, %{"speed" => 0.5}]}
    end

    test "to one connection, when it is given a destination" do
      for name <- [":1.42", "org.example.a-b"] do
        assert emit([Mover, "Stopped", [], [destination: name]]) == :ok
        assert_received {:dbus_signal, Mover, "Stopped", [], ^name}
      end
    end

    test "from handle_info/2 too" do
      emit = fn :go -> Server.emit(Mover, "Stopped", []) end
      assert Testing.info(Runner, emit, :go) == {:noreply, :ok}
      assert_received {:dbus_signal, Mover, "Stopped", []}
    end
  end

  describe "DBus.Server.emit sends nothing, and says why:" do
    test "an interface that the server does not have" do
      for interface <- [Shapes, DBus.Interfaces.Properties, Other.Nope] do
        assert emit([interface, "Stopped", []]) == {:error, {:unknown_interface, interface}}
      end
    end

    test "a signal that the interface does not have" do
      for {interface, name} <- [{Mover, "Run"}, {Mover, "stopped"}, {Other, "Stopped"}] do
        assert emit([interface, name, []]) == {:error, {:unknown_signal, name}}
      end
    end

    test "arguments that do not fit the contract" do
      for args <- [[], [{1, 2}], [{1, "b"}, %{}], [{1, 2}, %{}, 3]] do
        assert emit([Mover, "Moved", args]) ==
                 {:error,
                  {:marshal,
                   {:invalid_parameters,
                    [{:struct, [:int32, :int32]}, {:dict, :string, :variant}]}}}
      end

      assert {:error, {:marshal, _reason}} = emit([Mover, "Stopped", ["a"]])
    end

    # `nil` above all: the signal would go to everybody.
    test "a destination that is not the name of a connection" do
      for name <- [nil, "", "Hello", "two words.a", "org.1st", ":1", "org..a", :"org.example.A"] do
        assert emit([Mover, "Stopped", [], [destination: name]]) ==
                 {:error, {:invalid_destination, name}}
      end
    end

    test "a process that serves nothing" do
      assert Server.emit(Mover, "Stopped", []) == {:error, :not_serving}

      in_a_task = fn _call ->
        Task.await(Task.async(fn -> Server.emit(Mover, "Stopped", []) end))
      end

      assert {:reply, [{:error, :not_serving}], _state} =
               Testing.call(Runner, in_a_task, "Run", [])

      # Nor does this one, once the handler has returned.
      assert Server.emit(Mover, "Stopped", []) == {:error, :not_serving}
    end

    test "and the test process gets nothing" do
      emit([Mover, "Moved", []])
      emit([Mover, "Stopped", []])
      assert {:messages, [{:dbus_signal, Mover, "Stopped", []}]} = Process.info(self(), :messages)
    end
  end

  describe "a Set that the setter accepts" do
    test "is announced with the value of the getter, which keeps the state" do
      assert {:ok, %{level: 100, read_for: {@lamp, "Set"}}} = light("Level", 250)
      assert announced() == [[@lamp, %{"Level" => 100}, []]]
    end

    test "is announced without its value, or not at all, if the contract says so" do
      assert light("Color", "red") == {:ok, %{level: 1}}
      assert announced() == [[@lamp, %{}, ["Color"]]]

      for {name, value} <- [{"Uptime", 3}, {"Code", "a"}] do
        assert light(name, value) == {:ok, %{level: 1}}
        assert announced() == []
      end
    end

    test "gives the error of the getter, with the state of the setter, and is not announced" do
      returned = fn _call -> {:error, "org.example.Error.Broken", "No light", :broken} end

      assert light("Level", 2, %{level: 1, get: returned}) ==
               {:error, "org.example.Error.Broken", "No light", :broken}

      raised = fn _call -> raise "the bulb" end

      log =
        capture_log(fn ->
          assert {:error, @failed, "The method call failed.", %{level: 2}} =
                   light("Level", 2, %{level: 1, get: raised})
        end)

      assert log =~ "The getter of #{@lamp}.Level on / raised"
      assert log =~ "the bulb"
      assert announced() == []
    end

    test "is Failed when the value of the getter does not fit the contract" do
      wrong = fn _call -> {:reply, "two", %{level: 2}} end

      log =
        capture_log(fn ->
          assert light("Level", 2, %{level: 1, get: wrong}) ==
                   {:error, @failed, "The change could not be announced.", %{level: 2}}
        end)

      assert log =~ "The new value of #{@lamp}.Level on / could not be announced"
      assert announced() == []
    end
  end

  test "a Set that the setter refuses is not announced" do
    assert {:error, "org.example.Error.Unlucky", _text, %{level: 12}} = light("Level", 13)
    assert announced() == []
  end

  describe "DBus.Server.properties_changed" do
    test "sends what the contract says of each, in one signal" do
      values = %{"Size" => 3, "Name" => "é", "Level" => 2, "Uptime" => 1, "Color" => "red"}
      assert changed(Lamp, Map.put(values, "Code", "a")) == :ok
      assert announced() == [[@lamp, %{"Level" => 2, "Name" => "é"}, ["Color", "Size"]]]
    end

    test "sends nothing when there is nothing to say" do
      for values <- [%{}, %{"Uptime" => 1}, %{"Uptime" => 1, "Code" => "a"}] do
        assert changed(Lamp, values) == :ok
        assert announced() == []
      end
    end

    test "sends nothing when one of them cannot be announced, and says why" do
      for {interface, values, reason} <- [
            {Player, %{"Title" => "a"}, {:unknown_interface, Player}},
            {Lamp, %{"Nope" => 1}, {:unknown_property, "Nope"}},
            {Lamp, %{Level: 1}, {:unknown_property, :Level}},
            {Lamp, %{"Model" => "b"}, {:constant_property, "Model"}}
          ] do
        assert changed(interface, Map.put(values, "Level", 2)) == {:error, reason}
      end

      assert {:error, {:marshal, _reason}} = changed(Lamp, %{"Level" => "two", "Color" => "red"})
      assert Server.properties_changed(Lamp, %{"Level" => 2}) == {:error, :not_serving}
      assert announced() == []
    end
  end

  test "use DBus.Server without contracts does not compile" do
    assert_raise ArgumentError, ~r/interfaces:/, fn ->
      Code.compile_string("defmodule DBus.ServerDispatchTest.None do\nuse DBus.Server\nend")
    end
  end

  defp light(name, value, state \\ %{level: 1}), do: Testing.set(Light, state, name, value)

  defp changed(interface, values) do
    {:noreply, result} = Testing.info(Light, nil, {interface, values})
    result
  end

  # The arguments of each `PropertiesChanged` so far.
  defp announced do
    receive do
      {:dbus_signal, DBus.Interfaces.Properties, "PropertiesChanged", args} ->
        [args | announced()]
    after
      0 -> []
    end
  end

  # What `emit` returns in a handler.
  defp emit(args) do
    {:reply, [result], _state} =
      Testing.call(Runner, fn _call -> apply(Server, :emit, args) end, "Run", [])

    result
  end

  defp device(does \\ %{}), do: %{count: 0, does: does}

  # With the count for the state.
  defp get(name, opts, does \\ %{}) do
    count(Testing.get(Device, device(does), name, opts))
  end

  # With what the setter was given for the state.
  defp set(name, value, opts, does \\ %{}) do
    case Testing.set(Device, device(does), name, value, opts) do
      {:ok, state} -> {:ok, state.set}
      error -> count(error)
    end
  end

  defp get_all(opts, does \\ %{}), do: count(Testing.get_all(Device, device(does), opts))

  defp count({:reply, value, state}) when is_map(state), do: {:reply, value, state.count}
  defp count({:error, name, text, state}), do: {:error, name, text, state.count}

  # `:before` stands for the state before the call, when that is what comes back.
  defp run(what) do
    state = {:before, what}

    case Testing.call(Refuser, state, "Shared", []) do
      {:error, name, text, ^state} -> {:error, name, text, :before}
      result -> result
    end
  end

  defp refused(member, opts) do
    assert {:refused, error, []} = Dispatch.resolve(Mirror, nil, received(member, opts))
    [text] = Message.args(error)
    {Message.error_name(error), text}
  end

  # A call as a server gets it, marshalled and read back.
  defp received(member, opts) do
    {fds, opts} = Keyword.pop(opts, :fds, [])

    {:ok, received} =
      "/org/example/exdbus"
      |> Message.method_call(member, opts)
      |> Message.dbus_message(fds: fds)
      |> :dbus_message.as_received(7)

    received
  end
end
