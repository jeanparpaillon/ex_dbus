defmodule DBus.MessageTest do
  use ExUnit.Case, async: true
  doctest DBus.Message

  alias DBus.Message

  require Message

  @path "/org/example/exdbus"
  @interface "org.example.exdbus"
  @destination "org.example.exdbus.Destination"
  @error "org.example.exdbus.Error.OutOfPaper"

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

    # `no_auto_start` has no reader: what the bus makes of it is in `DBus.MessageBusTest`.
    test "says that it wants no reply" do
      quiet = received(Message.method_call(@path, "Frob", no_reply_expected: true))
      assert Message.no_reply_expected?(quiet)

      no_start = received(Message.method_call(@path, "Frob", no_auto_start: true))
      refute Message.no_reply_expected?(no_start)
    end

    test "says that the caller can wait while the service asks the user" do
      allowed = Message.method_call(@path, "Frob", allow_interactive_authorization: true)
      assert Message.allow_interactive_authorization?(received(allowed))
      refute Message.no_reply_expected?(received(allowed))

      for opts <- [[], [allow_interactive_authorization: false], [no_reply_expected: true]] do
        refute Message.allow_interactive_authorization?(
                 received(Message.method_call(@path, "Frob", opts))
               )
      end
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
    test "reads back" do
      return = Message.method_return(received_call(7), "sa{sv}", ["a", %{}])

      for message <- [return, received(return)] do
        assert Message.type(message) == :method_return
        assert Message.reply_serial(message) == 7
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
    test "reads back" do
      error = Message.error(received_call(7), @error, "Tray 2 is empty")

      for message <- [error, received(error)] do
        assert Message.type(message) == :error
        assert Message.error_name(message) == @error
        assert Message.reply_serial(message) == 7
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

  test "a double that is no number is an atom, and a string in a variant without a type" do
    for atom <- [:nan, :infinity, :neg_infinity] do
      typed = Message.dbus_variant(type: :double, value: atom)
      call = Message.method_call(@path, "Frob", signature: "dvv", args: [atom, typed, atom])

      assert Message.args(received(call)) == [atom, atom, Atom.to_string(atom)]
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
    # The parser is erlang-dbus's, so what it read and `write_types/1` wrote again
    # is the same only if every code is the right one.
    test "is written back as it was given, for every type" do
      for signature <-
            ~w[y b n q i u x t d h s o g v as aay (su) a(s(iv)) a{sv} a{ua{s(xt)}}] ++
              ["", "ssa{sv}(ii)"] do
        call = Message.method_call(@path, "Frob", signature: signature)
        assert Message.signature(call) == signature
        assert signature |> Message.parse_signature!() |> Message.write_types() == signature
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
    {:ok, received} = :dbus_message.as_received(message, serial)
    received
  end

  # It has no `SENDER`, which is the bus's to write: see `DBus.MessageBusTest`.
  defp received_call(serial) do
    received(Message.method_call(@path, "Frob", interface: @interface), serial)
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

  # The bus writes the `SENDER` of the call, and that is where the replies go.
  test "a reply is addressed to the caller", %{client: client} do
    conn = DBus.get_conn(:session)
    :ok = Connection.export(conn, @path)

    call =
      Message.method_call(@path, "Frob",
        interface: @interface,
        destination: DBus.Bus.unique_name(DBus.get_proxy(:session))
      )

    {:ok, serial} = Connection.send(client.conn, call)
    assert_receive {:dbus, ^conn, :method_call, ^serial, call}, 5_000
    caller = DBus.Bus.unique_name(client.bus)
    assert Message.sender(call) == caller

    for reply <- [Message.method_return(call, "s", ["a"]), Message.error(call, @error, "b")] do
      {:ok, received} = :dbus_message.as_received(reply, 1)

      for message <- [reply, received] do
        assert Message.destination(message) == caller
        assert Message.reply_serial(message) == serial
      end
    end
  end

  # Nobody has the name, and no service is declared for it. The bus says which of the two it
  # went by: it looks for a service to start, unless the flag tells it not to.
  test "no_auto_start: starts no service", %{client: client} do
    call = fn opts ->
      opts = [interface: @interface, destination: "org.example.exdbus.Nobody"] ++ opts
      {:error, {name, _text}} = DBus.RPC.call(client.conn, Message.method_call(@path, "M", opts))
      name
    end

    assert call.([]) == "org.freedesktop.DBus.Error.ServiceUnknown"
    assert call.(no_auto_start: true) == "org.freedesktop.DBus.Error.NameHasNoOwner"
  end

  defp answer(conn, build) do
    assert_receive {:dbus, ^conn, :method_call, _serial, call}, 5_000
    :ok = Connection.reply(conn, call, build.(call))
  end
end
