defmodule DBus.RemoteObjectTest do
  use DBus.BusCase

  import ExUnit.CaptureLog

  alias DBus.Connection
  alias DBus.Message
  alias DBus.RemoteObject

  require Message

  @timeout 5_000

  defmodule Probe.Interface do
    use DBus.Interface, name: "org.example.exdbus.Probe"

    method "Count" do
      arg "count", "u", :out
    end

    method "Split" do
      arg "pair", "(su)", :in
      arg "text", "s", :out
      arg "number", "u", :out
    end

    method "Fail" do
      arg "how", "s", :in
    end

    method "Hold" do
      arg "answer", "s", :out
    end

    method "Quiet" do
      annotation "org.freedesktop.DBus.Method.NoReply", "true"
    end

    # The annotation and the argument contradict each other.
    method "Loud" do
      annotation "org.freedesktop.DBus.Method.NoReply", "true"
      arg "answer", "s", :out
    end

    method "Take" do
      arg "from", "h", :in
    end

    method "Give" do
      arg "to", "a(sh)", :out
    end
  end

  # What a client may believe of the same interface.
  defmodule Probe.Other do
    use DBus.Interface, name: "org.example.exdbus.Probe"

    method "Count" do
      arg "count", "s", :out
    end

    method "Split" do
      arg "pair", "(su)", :in
      arg "both", "(su)", :out
    end

    method "Missing"
  end

  # It counts the calls, whatever they are.
  defmodule Probe do
    use DBus.Server, interfaces: [Probe.Interface]

    @impl true
    def init(test), do: {:ok, %{test: test, count: 0}}

    @impl true
    def handle_method(method, args, call, state) do
      state = %{state | count: state.count + 1}
      handle(method, args, call, state)
    end

    defp handle("Count", [], _call, state), do: {:reply, [state.count], state}
    defp handle("Split", [{text, number}], _call, state), do: {:reply, [text, number], state}
    defp handle("Loud", [], _call, state), do: {:reply, ["loud"], state}

    defp handle("Fail", ["return"], _call, state) do
      {:error, "org.example.exdbus.Error.Returned", "returned", state}
    end

    defp handle("Fail", ["raise"], _call, _state) do
      raise DBus.Error, name: "org.example.exdbus.Error.Raised", message: "raised"
    end

    # `Hold` and `Quiet`.
    defp handle(_method, [], call, state) do
      send(state.test, {:held, call})
      {:noreply, state}
    end
  end

  # The service is the connection under test, by its unique name, and the caller is
  # another program, unless a test says otherwise.
  setup %{client: client} do
    start_server("/hello", Hello.Server, greeting: "Hi")
    start_server("/probe", Probe, self())

    service = DBus.Bus.unique_name(DBus.get_proxy(:session))

    {:ok,
     hello: RemoteObject.new(client.conn, service, "/hello"),
     probe: RemoteObject.new(client.conn, service, "/probe")}
  end

  test "a method is called with the contract that its server uses", %{hello: hello} do
    assert RemoteObject.call(hello, Hello.Interface, "SayHello", ["Ada"]) == {:ok, ["Hi Ada"]}
  end

  test "the values are a list, with one element for each argument", %{probe: probe} do
    assert RemoteObject.call(probe, Probe.Interface, "Split", [{"a", 2}]) == {:ok, ["a", 2]}
    assert RemoteObject.call(probe, DBus.Interfaces.Peer, "Ping", []) == {:ok, []}
  end

  test "the connection that serves an object can call it", %{hello: hello} do
    assert RemoteObject.call(%{hello | bus: :session}, Hello.Interface, "SayHello", ["Ada"]) ==
             {:ok, ["Hi Ada"]}
  end

  describe "an error" do
    test "that the handler returns or raises has its name and its text", %{probe: probe} do
      assert fail(probe, "return") ==
               {:error,
                %DBus.Error{name: "org.example.exdbus.Error.Returned", message: "returned"}}

      assert {:error, error} = fail(probe, "raise")
      assert error == %DBus.Error{name: "org.example.exdbus.Error.Raised", message: "raised"}
      assert_raise DBus.Error, "raised", fn -> raise error end
    end

    test "of the library or of the bus too", %{hello: hello, probe: probe} do
      assert {:error, %DBus.Error{name: "org.freedesktop.DBus.Error.UnknownMethod"}} =
               RemoteObject.call(probe, Probe.Other, "Missing", [])

      assert {:error, %DBus.Error{name: "org.freedesktop.DBus.Error.ServiceUnknown"}} =
               RemoteObject.call(
                 %{hello | destination: "org.example.exdbus.Nobody"},
                 Hello.Interface,
                 "SayHello",
                 ["Ada"]
               )
    end

    test "that has no text has its name for one", %{probe: probe} do
      no_text = fn call ->
        call
        |> Message.error("org.example.exdbus.Error.Mute", "")
        |> Message.dbus_message(body_sig: [], body: [])
      end

      assert {{:error, error}, _log} = answered(probe, no_text)

      assert error == %DBus.Error{
               name: "org.example.exdbus.Error.Mute",
               message: "org.example.exdbus.Error.Mute"
             }
    end
  end

  # The next call is answered, so the connection was not closed, and is the first that
  # the server sees.
  test "what cannot be called is not sent", %{probe: probe} do
    contract = Probe.Interface
    too_long = "a." <> String.duplicate("b", 254)

    for {name, args} <- [{"Fail", [1]}, {"Fail", []}, {"Fail", ["a", "b"]}, {"Fail", [<<255>>]}] do
      assert {:error, {:marshal, _reason}} = RemoteObject.call(probe, contract, name, args)
    end

    assert {:error, {:marshal, _reason}} =
             RemoteObject.call(%{probe | path: "probe"}, contract, "Count", [])

    for name <- ["", "nodots", "two words.a", "a..b", "a.1b", ":", too_long, nil, :session] do
      assert RemoteObject.call(%{probe | destination: name}, contract, "Count", []) ==
               {:error, {:invalid_destination, name}}
    end

    assert RemoteObject.call(probe, contract, "Missing", []) ==
             {:error, {:unknown_method, "Missing"}}

    assert RemoteObject.call(probe, contract, "Take", [0]) == {:error, {:unix_fd, "Take"}}
    assert RemoteObject.call(probe, contract, "Give", []) == {:error, {:unix_fd, "Give"}}

    assert RemoteObject.call(probe, contract, "Count", []) == {:ok, [1]}
  end

  test "a reply of other types than the contract is an error", %{probe: probe} do
    assert RemoteObject.call(probe, Probe.Other, "Count", []) == {:error, {:bad_reply, "u"}}

    # One structure, and two arguments, have the same body.
    assert RemoteObject.call(probe, Probe.Other, "Split", [{"a", 2}]) ==
             {:error, {:bad_reply, "su"}}
  end

  test "the descriptors that come with a reply are closed", %{probe: probe} do
    {given, other_end} = socket_pair()
    {:ok, fd} = :socket.getopt(given, {:otp, :fd})

    with_fd = fn call ->
      call |> Message.method_return("u", [1]) |> Message.dbus_message(fds: [fd])
    end

    assert {{:ok, [1]}, log} = answered(probe, with_fd)
    assert log =~ "Closing 1 file descriptor(s) of a reply"

    :ok = :socket.close(given)
    assert :socket.recv(other_end, 0, @timeout) == {:error, :closed}
  end

  # The second call goes after the late reply on the same way, so that one has arrived.
  test "a reply that is late is not left in the mailbox", %{probe: probe} do
    assert RemoteObject.call(%{probe | timeout: 0}, Probe.Interface, "Hold", []) ==
             {:error, :timeout}

    assert_receive {:held, call}, @timeout
    :ok = DBus.Server.reply(call, ["late"])

    assert RemoteObject.call(probe, Probe.Interface, "Count", []) == {:ok, [2]}
    assert Process.info(self(), :messages) == {:messages, []}
  end

  test "a method annotated NoReply is not waited for, unless it returns something", context do
    probe = %{context.probe | timeout: :infinity}

    assert RemoteObject.call(probe, Probe.Interface, "Quiet", []) == {:ok, []}
    assert_receive {:held, call}, @timeout
    assert Message.no_reply_expected?(call.message)

    assert RemoteObject.call(probe, Probe.Interface, "Loud", []) == {:ok, ["loud"]}
  end

  # `:session` is called from the connection that is lost, and the service is the client.
  test "the same struct works on the connection that follows one that is lost", %{
    client: client
  } do
    start_server("/hello", Hello.Server, [greeting: "Hi"], client.conn, :other_hello)
    hello = RemoteObject.new(:session, DBus.Bus.unique_name(client.bus), "/hello")
    assert RemoteObject.call(hello, Hello.Interface, "SayHello", ["Ada"]) == {:ok, ["Hi Ada"]}

    lost = DBus.Bus.unique_name(DBus.get_proxy(:session))
    :ok = Connection.subscribe(client.conn)
    :ok = DBus.Bus.add_match(client.bus, type: :signal, member: "NameOwnerChanged")

    Process.exit(DBus.get_conn(:session), :kill)
    assert ":" <> _ = await_new_connection(client, lost)

    assert RemoteObject.call(hello, Hello.Interface, "SayHello", ["Ada"]) == {:ok, ["Hi Ada"]}
  end

  test "a connection that ends during a call, or that there is not, is an error", context do
    start_server("/hold", Probe, self(), context.client.conn, :holder)
    holder = RemoteObject.new(:session, DBus.Bus.unique_name(context.client.bus), "/hold")

    waiting =
      Task.async(fn ->
        RemoteObject.call(%{holder | timeout: :infinity}, Probe.Interface, "Hold", [])
      end)

    assert_receive {:held, _call}, @timeout
    Process.exit(DBus.get_conn(:session), :kill)
    assert Task.await(waiting) == {:error, {:connection_down, :killed}}

    # No test starts this one.
    assert RemoteObject.call(%{holder | bus: "unix:path=/none"}, Probe.Interface, "Count", []) ==
             {:error, {:connection_down, :noproc}}
  end

  test "an option that does not exist is refused" do
    assert %RemoteObject{timeout: 10} = RemoteObject.new(:session, "a.b", "/", timeout: 10)
    assert_raise ArgumentError, fn -> RemoteObject.new(:session, "a.b", "/", time: 10) end
  end

  defp fail(probe, how), do: RemoteObject.call(probe, Probe.Interface, "Fail", [how])

  # Calls an object that this process serves by hand, with the reply that `reply` makes of
  # the call. Returns the result, and what was logged.
  defp answered(probe, reply) do
    conn = DBus.get_conn(:session)
    :ok = Connection.export(conn, "/by_hand")

    with_log(fn ->
      object = %{probe | path: "/by_hand"}
      calling = Task.async(fn -> RemoteObject.call(object, Probe.Interface, "Count", []) end)

      assert_receive {:dbus, ^conn, :method_call, _serial, call}, @timeout
      :ok = Connection.reply(conn, call, reply.(call))
      Task.await(calling)
    end)
  end

  defp start_server(path, module, args, conn \\ DBus.get_conn(:session), id \\ nil) do
    start_supervised!(%{
      id: id || module,
      start: {DBus.Server, :start_link, [module, args, [conn: conn, path: path]]},
      # A connection that is lost stops it, and it would not find the next one.
      restart: :temporary
    })
  end

  # The unique name of the connection that says `Hello` once `lost` is gone.
  defp await_new_connection(%{conn: conn} = client, lost) do
    assert_receive {:dbus, ^conn, :signal, _serial, message}, @timeout

    case Message.args(message) do
      [":" <> _ = new, "", new] when new != lost -> new
      _other -> await_new_connection(client, lost)
    end
  end
end
