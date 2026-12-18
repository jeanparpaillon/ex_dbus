defmodule DBus.ServerDispatchTest do
  use ExUnit.Case, async: true

  alias DBus.Call
  alias DBus.Message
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

    method "Wrong"
    method "Shared"
  end

  defmodule Other do
    use DBus.Interface, name: "org.example.exdbus.Other"

    method "Shared"
  end

  # It answers with what it was given, whatever the contract says.
  defmodule Mirror do
    use DBus.Server, interfaces: [Shapes, Other]

    @impl true
    def handle_method("Wrong", [], _call, state), do: {:reply, "not a list", state}
    def handle_method(member, args, call, state), do: {:reply, [member, args, call], state + 1}
  end

  @shapes "org.example.exdbus.Shapes"
  @other "org.example.exdbus.Other"
  @unknown_interface "org.freedesktop.DBus.Error.UnknownInterface"
  @unknown_method "org.freedesktop.DBus.Error.UnknownMethod"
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
        assert {:ok, %Call{interface: ^interface}, []} = Dispatch.resolve(Mirror, self(), message)
      end
    end

    test "when it names no interface and exactly one has the method" do
      message = received("None", [])
      assert {:ok, %Call{} = call, []} = Dispatch.resolve(Mirror, self(), message)

      assert call.interface == @shapes
      assert call.member == "None"
      assert call.path == "/org/example/exdbus"
      assert call.sender == nil
      assert call.message == message
      assert call.conn == self()
      assert call.method.name == "None"
    end
  end

  test "the arguments are a list, one element per argument" do
    assert {:reply, ["None", [], _call], 2} = Testing.call(Mirror, 1, "None", [])

    assert {:reply, ["One", [{"a", "b"}], _call], 2} =
             Testing.call(Mirror, 1, "One", [{"a", "b"}])

    assert {:reply, ["Several", ["a", options], _call], 2} =
             Testing.call(Mirror, 1, "Several", ["a", %{"k" => 3}])

    assert Enum.to_list(options) == [{"k", 3}]
  end

  test "the reply has the types of the contract, and answers the call" do
    message = received("Several", signature: "sa{sv}", args: ["a", %{}])
    {:ok, call, []} = Dispatch.resolve(Mirror, nil, message)
    reply = Dispatch.reply(call, ["a", 3])

    assert Message.type(reply) == :method_return
    assert Message.reply_serial(reply) == 7
    assert Message.signature(reply) == "su"
    assert Message.args(reply) == ["a", 3]
  end

  test "a handler that returns no list of values is told so" do
    assert_raise RuntimeError, ~r/must return \{:reply, values, state\}.*"not a list"/, fn ->
      Testing.call(Mirror, 1, "Wrong", [])
    end
  end

  describe "the descriptors of a call" do
    test "are the handler's when the contract has some, at any depth" do
      message = received("Descriptors", signature: "a{sh}", args: [%{"a" => 0}], fds: [11, 12])
      assert {:ok, call, []} = Dispatch.resolve(Mirror, nil, message)
      assert Message.fd(0, call.message) == {:ok, 11}
    end

    test "are to be closed, and out of the handler's reach, when it has none" do
      assert {:ok, call, [11, 12]} =
               Dispatch.resolve(Mirror, nil, received("None", fds: [11, 12]))

      assert Message.fd(0, call.message) == {:error, {:bad_fd_index, 0}}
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

  describe "DBus.Server.Testing.call/5" do
    test "returns what the handler did" do
      state = %{greeting: "Hi"}
      assert Testing.call(Hello.Server, state, "SayHello", ["Ada"]) == {:reply, ["Hi Ada"], state}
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

    test "refuses arguments that no caller could send" do
      for args <- [[3], [], ["Ada", "Bob"]] do
        assert_raise ArgumentError, ~r/do not fit the signature "s"/, fn ->
          Testing.call(Hello.Server, %{}, "SayHello", args)
        end
      end
    end
  end

  test "use DBus.Server without contracts does not compile" do
    assert_raise ArgumentError, ~r/interfaces:/, fn ->
      Code.compile_string("defmodule DBus.ServerDispatchTest.None do\nuse DBus.Server\nend")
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

    binary =
      "/org/example/exdbus"
      |> Message.method_call(member, opts)
      |> Message.dbus_message(fds: fds)
      |> then(&:dbus_message.set_serial(7, &1))
      |> :dbus_marshaller.marshal_message()

    {:ok, [received], "", []} = :dbus_marshaller.unmarshal_data(binary, fds)
    received
  end
end
