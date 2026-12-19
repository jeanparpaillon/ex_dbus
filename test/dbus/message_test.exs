defmodule DBus.MessageTest do
  use ExUnit.Case, async: true
  doctest DBus.Message

  alias DBus.Message

  require Message

  @path "/org/example/exdbus"
  @interface "org.example.exdbus"
  @destination "org.example.exdbus.Destination"
  @error "org.example.exdbus.Error.OutOfPaper"
  @sender ":1.42"

  describe "method_call/3" do
    test "reads back, built and received" do
      call =
        Message.method_call(@path, "Frob",
          interface: @interface,
          destination: @destination,
          signature: "su",
          args: ["a", 3]
        )

      for message <- [call, received(call)] do
        assert Message.type(message) == :method_call
        assert Message.path(message) == @path
        assert Message.interface(message) == @interface
        assert Message.member(message) == "Frob"
        assert Message.destination(message) == @destination
        assert Message.signature(message) == "su"
        assert Message.args(message) == ["a", 3]
        assert Message.sender(message) == nil
        assert Message.error_name(message) == nil
        assert Message.reply_serial(message) == nil
        refute Message.no_reply_expected?(message)
      end

      assert Message.serial(call) == 0
      assert Message.serial(received(call, 7)) == 7
      assert Message.body(received(call)) == {"a", 3}
    end

    test "has no field and no argument that was not given" do
      absent = Message.method_call(@path, "Frob")
      # What a caller that forwards an optional name writes.
      given_nil = Message.method_call(@path, "Frob", interface: nil, destination: nil)

      for call <- [absent, given_nil], message <- [call, received(call)] do
        assert Message.interface(message) == nil
        assert Message.destination(message) == nil
        assert Message.signature(message) == ""
        assert Message.args(message) == []
      end
    end

    test "carries its flags" do
      quiet = received(Message.method_call(@path, "Frob", no_reply_expected: true))
      assert Message.no_reply_expected?(quiet)

      # 2 is `NO_AUTO_START`, "Message Format" in the specification.
      no_start = received(Message.method_call(@path, "Frob", no_auto_start: true))
      refute Message.no_reply_expected?(no_start)
      assert no_start |> Message.dbus_message(:header) |> Message.dbus_header(:flags) == 2
    end

    test "refuses an option it does not know" do
      assert_raise ArgumentError, fn -> Message.method_call(@path, "Frob", interfaces: "x") end
    end
  end

  describe "signal/4" do
    test "reads back, built and received" do
      signal = Message.signal(@path, @interface, "Moved", signature: "su", args: ["a", 3])

      for message <- [signal, received(signal)] do
        assert Message.type(message) == :signal
        assert Message.path(message) == @path
        assert Message.interface(message) == @interface
        assert Message.member(message) == "Moved"
        assert Message.destination(message) == nil
        assert Message.signature(message) == "su"
        assert Message.args(message) == ["a", 3]
      end
    end

    test "is for one connection, when it has a destination" do
      signal = received(Message.signal(@path, @interface, "Moved", destination: @destination))
      assert Message.destination(signal) == @destination
      assert Message.args(signal) == []

      for opts <- [[], [destination: nil]] do
        assert Message.destination(Message.signal(@path, @interface, "Moved", opts)) == nil
      end
    end

    test "refuses an option it does not know" do
      assert_raise ArgumentError, fn ->
        Message.signal(@path, @interface, "Moved", interface: "x")
      end
    end
  end

  describe "method_return/3" do
    test "reads back, addressed to the caller" do
      return = Message.method_return(received_call(7), "sa{sv}", ["a", %{}])

      for message <- [return, received(return)] do
        assert Message.type(message) == :method_return
        assert Message.reply_serial(message) == 7
        assert Message.destination(message) == @sender
        assert Message.signature(message) == "sa{sv}"
        assert ["a", empty] = Message.args(message)
        assert Enum.empty?(empty)
      end
    end

    test "returns nothing, which is still a reply" do
      return = received(Message.method_return(received_call(7), "", []))

      assert Message.reply_serial(return) == 7
      assert Message.args(return) == []
    end
  end

  describe "error/3" do
    # Without `REPLY_SERIAL` the bus closes the connection that sends it.
    test "reads back, addressed to the caller" do
      error = Message.error(received_call(7), @error, "Tray 2 is empty")

      for message <- [error, received(error)] do
        assert Message.type(message) == :error
        assert Message.error_name(message) == @error
        assert Message.reply_serial(message) == 7
        assert Message.destination(message) == @sender
        assert Message.signature(message) == "s"
        assert Message.args(message) == ["Tray 2 is empty"]
      end
    end
  end

  test "typed_args/1 says the type of each variant, which args/1 does not" do
    five = Message.dbus_variant(type: :uint32, value: 5)

    call =
      Message.method_call(@path, "Frob", signature: "sva{sv}", args: ["a", five, %{"k" => five}])

    assert Message.args(received(call)) == ["a", 5, %{"k" => 5}]
    assert Message.typed_args(received(call)) == ["a", five, %{"k" => five}]
    assert Message.typed_args(call) == Message.args(call)
  end

  test "args/1 is a list, whatever the shape of the body" do
    for {signature, args, body} <- [
          {"", [], :undefined},
          {"s", ["a"], "a"},
          {"(ss)", [{"a", "b"}], {"a", "b"}},
          {"ss", ["a", "b"], {"a", "b"}}
        ] do
      call = Message.method_call(@path, "Frob", signature: signature, args: args)

      assert {signature, Message.args(call)} == {signature, args}
      assert {signature, Message.args(received(call))} == {signature, args}
      assert {signature, Message.body(received(call))} == {signature, body}
    end
  end

  test "fd/2 resolves an index in the descriptors of the message" do
    message =
      @path
      |> Message.method_call("Frob", signature: "h", args: [0])
      |> Message.dbus_message(fds: [11])

    assert Message.fd(0, message) == {:ok, 11}
    assert Message.fd(1, message) == {:error, {:bad_fd_index, 1}}
  end

  describe "a signature" do
    # The parser is erlang-dbus's, so what it read and `signature/1` wrote again
    # is the same only if every code is the right one.
    test "is written back as it was given, for every type" do
      for signature <-
            ~w[y b n q i u x t d h s o g v as aay (su) a(s(iv)) a{sv} a{ua{s(xt)}}] ++
              ["", "ssa{sv}(ii)"] do
        call = Message.method_call(@path, "Frob", signature: signature)
        assert Message.signature(call) == signature
      end
    end

    test "is accepted parsed" do
      types = [:string, {:array, {:struct, [:int32, :variant]}}]
      call = Message.method_call(@path, "Frob", signature: types, args: ["a", []])

      assert Message.signature(call) == "sa(iv)"
      assert Message.signature(received(call)) == "sa(iv)"
    end

    test "that does not parse raises" do
      # Cut short, unbalanced, not a type, and a dictionary keyed by a variant.
      for signature <- ["a", "(s", "s)", "z", "a{vs}"] do
        assert_raise ArgumentError, ~r/invalid D-Bus signature/, fn ->
          Message.parse_signature!(signature)
        end

        assert_raise ArgumentError, fn ->
          Message.method_call(@path, "Frob", signature: signature)
        end

        assert_raise ArgumentError, fn ->
          Message.method_return(received_call(7), signature, [])
        end
      end
    end
  end

  # A message as the process it is delivered to gets it: the fields of a built
  # one are held in another form.
  defp received(message, serial \\ 1) do
    binary = :dbus_marshaller.marshal_message(:dbus_message.set_serial(serial, message))
    {:ok, [received], ""} = :dbus_marshaller.unmarshal_data(binary)
    received
  end

  # `SENDER` is the bus's to write, and no builder sets it. 7 is its code.
  defp received_call(serial) do
    call = Message.method_call(@path, "Frob", interface: @interface)
    header = Message.dbus_message(call, :header)
    sender = {7, Message.dbus_variant(type: :string, value: @sender)}
    fields = [sender | Message.dbus_header(header, :fields)]

    received(
      Message.dbus_message(call, header: Message.dbus_header(header, fields: fields)),
      serial
    )
  end
end

defmodule DBus.MessageBusTest do
  use DBus.BusCase

  alias DBus.Connection
  alias DBus.Message

  @path "/org/example/exdbus"
  @interface "org.example.exdbus"
  @error "org.example.exdbus.Error.OutOfPaper"

  # The bus closes a connection that sends an error it does not like, and tells
  # nobody why. So the second call is the point: the same connection answers it.
  test "an error reply reaches the caller, and the connection still answers", %{client: client} do
    name = "org.example.exdbus.p#{System.pid()}.Message"
    conn = DBus.get_conn(:session)
    test = self()

    # The test waits for the replies in `call/7`, so another process serves.
    start_supervised!(
      {Task,
       fn ->
         :ok = Connection.export(conn, @path)
         send(test, :exported)
         answer(conn, &Message.error(&1, @error, "Tray 2 is empty"))
         answer(conn, &Message.method_return(&1, "s", Message.args(&1)))
       end}
    )

    assert_receive :exported
    {:ok, :primary_owner} = DBus.Bus.request_name(DBus.get_proxy(:session), name)

    assert call(client, name, @path, @interface, "Print", "s", ["a"]) ==
             {:error, {@error, "Tray 2 is empty"}}

    assert call(client, name, @path, @interface, "Print", "s", ["b"]) == {:ok, "b"}
    assert DBus.get_conn(:session) == conn
  end

  defp answer(conn, build) do
    assert_receive {:dbus, ^conn, :method_call, _serial, call}, 5_000
    :ok = Connection.reply(conn, call, build.(call))
  end
end
