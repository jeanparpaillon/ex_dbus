defmodule DBus.ServerDispatchTest do
  use ExUnit.Case, async: true

  import DBus.IntrospectionXml
  import ExUnit.CaptureLog

  alias DBus.Call
  alias DBus.Error.AccessDenied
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

  @introspectable "org.freedesktop.DBus.Introspectable"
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
      assert {:ok, %Call{interface: "org.example.exdbus.OwnIntrospect"}, []} =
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
                  [Shapes, Other, DBus.Interfaces.Introspectable, DBus.Interfaces.Peer],
                  &expected/1
                ) ++ [{"node", [{"name", "a"}], []}, {"node", [{"name", "b"}], []}]}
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

  test "use DBus.Server without contracts does not compile" do
    assert_raise ArgumentError, ~r/interfaces:/, fn ->
      Code.compile_string("defmodule DBus.ServerDispatchTest.None do\nuse DBus.Server\nend")
    end
  end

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
