defmodule DBus.ServerTest do
  use DBus.BusCase

  import ExUnit.CaptureLog

  require DBus.Message

  alias DBus.Message
  alias DBus.Server

  defmodule Probe.Interface do
    use DBus.Interface, name: "org.example.exdbus.Probe"

    method "Count" do
      arg "count", "u", :out
    end

    method "TooMany"

    method "WrongType" do
      arg "count", "u", :out
    end

    method "BareList" do
      arg "options", "a{sv}", :out
    end

    method "Write" do
      arg "to", "h", :in
    end

    method "Pass" do
      arg "how", "s", :in
      arg "fd", "h", :in
      arg "fds", "ah", :out
    end

    method "Disconnect"

    method "Fail" do
      arg "how", "s", :in
    end

    method "Later" do
      arg "answer", "s", :out
    end
  end

  defmodule Probe do
    use DBus.Server, interfaces: [Probe.Interface]

    @impl true
    def init({:stop, reason}), do: {:stop, reason}
    def init(test), do: {:ok, %{test: test, count: 0}}

    @impl true
    def handle_method("Count", [], _call, state) do
      state = %{state | count: state.count + 1}
      {:reply, [state.count], state}
    end

    def handle_method("TooMany", [], _call, state), do: {:reply, ["one"], state}
    def handle_method("WrongType", [], _call, state), do: {:reply, ["one"], state}

    # Nothing says that the list is an `as`. Taken for text, it would be sent as "ab".
    def handle_method("BareList", [], _call, state) do
      {:reply, [%{"tags" => ["a", "b"]}], state}
    end

    def handle_method("Write", [fd], _call, state) do
      :ok = DBus.BusCase.write(fd, "from the handler")
      {:reply, [], state}
    end

    def handle_method("Pass", [how, fd], call, state) do
      {:ok, copy} = :dbus_fd.dup(fd)
      pass(how, fd, copy, call, state)
    end

    def handle_method("Disconnect", [], call, state) do
      :ok = DBus.Connection.stop(call.conn)
      {:reply, [], state}
    end

    def handle_method("Fail", ["return"], _call, state) do
      {:error, "org.example.exdbus.Error.Returned", "returned", state}
    end

    def handle_method("Fail", ["raise"], _call, _state) do
      raise DBus.Error, name: "org.example.exdbus.Error.Raised", message: "raised"
    end

    def handle_method("Fail", ["crash"], _call, _state), do: raise("the details")

    def handle_method("Fail", ["bad name"], _call, state) do
      {:error, "too long", "text", state}
    end

    def handle_method("Later", [], call, state) do
      send(state.test, {:later, call})
      {:noreply, state}
    end

    defp pass("given", fd, copy, _call, state), do: {:reply, [[fd]], keep(state, copy)}
    defp pass("copy", _fd, copy, _call, state), do: {:reply, [[copy]], state}
    defp pass("both, twice", fd, copy, _call, state), do: {:reply, [[copy, fd, copy, fd]], state}

    defp pass("too many", _fd, copy, _call, state) do
      {:reply, [List.duplicate(copy, 17)], state}
    end

    defp pass("misfit", _fd, copy, _call, state), do: {:reply, [[copy, "a"]], state}

    defp pass("refuse", _fd, copy, _call, state) do
      {:error, "org.example.exdbus.Error.Returned", "no", keep(state, copy)}
    end

    defp pass("raise", _fd, copy, _call, state), do: raise("after #{inspect(keep(state, copy))}")
    defp pass("throw", _fd, copy, _call, state), do: throw(keep(state, copy))
    defp pass("exit", _fd, copy, _call, state), do: exit({:shutdown, keep(state, copy)})

    defp pass("later", _fd, copy, call, state) do
      send(state.test, {:later, call, copy})
      {:noreply, state}
    end

    # The copy is the test's, which closes it.
    defp keep(state, copy) do
      send(state.test, {:kept, copy})
      state
    end

    @impl true
    def handle_info({:stop, reason}, state), do: {:stop, reason, state}

    def handle_info(msg, state) do
      send(state.test, {:handled, self(), msg})
      {:noreply, state}
    end
  end

  # A contract of its own, under the name of a standard one.
  defmodule OwnPeer do
    use DBus.Interface, name: "org.freedesktop.DBus.Peer"
  end

  defmodule Readable do
    use DBus.Interface, name: "org.example.exdbus.Readable"
    property "Key", "s", :write
    property "Title", "s", :readwrite
  end

  defmodule WriteOnly do
    use DBus.Interface, name: "org.example.exdbus.WriteOnly"
    property "Key", "s", :write
  end

  # It needs no getter.
  defmodule SetterOnly do
    use DBus.Server, interfaces: [WriteOnly]

    @impl true
    def handle_method(_member, _args, _call, state), do: {:reply, [], state}

    @impl true
    def handle_set("Key", _value, _call, state), do: {:ok, state}
  end

  # It has the getter, and needs the setter too.
  defmodule GetterOnly do
    use DBus.Server, interfaces: [Readable]

    @impl true
    def init(test), do: {:ok, send(test, :started)}

    @impl true
    def handle_method(_member, _args, _call, state), do: {:reply, [], state}

    @impl true
    def handle_get("Title", _call, state), do: {:reply, "", state}
  end

  # None of them has `handle_get/3` nor `handle_set/4`.
  for {module, contract} <- [
        {Reserved, DBus.Interfaces.Introspectable},
        {ReservedProperties, DBus.Interfaces.Properties},
        {ReservedByName, OwnPeer},
        {NoGetter, Readable},
        {NoSetter, WriteOnly}
      ] do
    defmodule module do
      use DBus.Server, interfaces: [Probe.Interface, unquote(contract)]

      @impl true
      def init(test), do: {:ok, send(test, :started)}

      @impl true
      def handle_method(_member, _args, _call, state), do: {:reply, [], state}
    end
  end

  @path "/org/example/exdbus/Server"
  @probe "org.example.exdbus.Probe"
  @hello "org.example.Hello"
  @failed "org.freedesktop.DBus.Error.Failed"

  setup do
    name = "org.example.exdbus.p#{System.pid()}.Server"
    {:ok, :primary_owner} = DBus.Bus.request_name(DBus.get_proxy(:session), name)
    {:ok, name: name, conn: DBus.get_conn(:session)}
  end

  test "a client gets the reply of a method", %{client: client, name: name} do
    start_server(Hello.Server, greeting: "Hi")

    assert call(client, name, @path, @hello, "SayHello", "s", ["Ada"]) == {:ok, "Hi Ada"}
  end

  test "a call that is refused gets its error, and the next one is answered",
       %{client: client, name: name} do
    start_server(Hello.Server, [])

    assert call(client, name, @path, @hello, "SayHello", "i", [3]) ==
             {:error,
              {"org.freedesktop.DBus.Error.InvalidArgs",
               "Invalid arguments 'i' to call org.example.Hello.SayHello(), expecting 's'."}}

    assert {:error, {"org.freedesktop.DBus.Error.UnknownMethod", _text}} =
             call(client, name, @path, @hello, "SayBye")

    assert {:error, {"org.freedesktop.DBus.Error.UnknownInterface", _text}} =
             call(client, name, @path, @probe, "SayHello", "s", ["Ada"])

    assert call(client, name, @path, @hello, "SayHello", "s", ["Ada"]) == {:ok, "Hello Ada"}
  end

  test "values that do not fit the contract give Failed, and the next call is answered",
       %{client: client, name: name} do
    start_server(Probe, self())

    for member <- ["TooMany", "WrongType", "BareList"] do
      log =
        capture_log(fn ->
          assert call(client, name, @path, @probe, member) ==
                   {:error, {@failed, "The reply could not be sent."}}
        end)

      assert log =~ "#{@probe}.#{member} on #{@path}"
    end

    assert call(client, name, @path, @probe, "Count") == {:ok, 1}
  end

  # Two flagged calls, one that is handled and one that is refused, then an
  # ordinary one. The connection publishes a reply that nobody waits for to its
  # subscribers, and this process is one: the first reply it gets is that of the
  # ordinary call. Its value says that the flagged one was handled.
  test "a call that asks for no reply is handled, and gets none", %{client: client, name: name} do
    start_server(Probe, self())
    :ok = DBus.Connection.subscribe(client.conn)

    opts = [interface: @probe, destination: name]
    flagged = opts ++ [no_reply_expected: true]

    {:ok, _serial} =
      DBus.Connection.send(client.conn, Message.method_call(@path, "Count", flagged))

    {:ok, _serial} =
      DBus.Connection.send(client.conn, Message.method_call(@path, "Nope", flagged))

    {:ok, serial} = DBus.Connection.send(client.conn, Message.method_call(@path, "Count", opts))

    reply = next_reply(client.conn)
    assert Message.reply_serial(reply) == serial
    assert Message.args(reply) == [2]
  end

  # The bus closes a connection that sends an error it does not like, so the call
  # that follows each one is the point. The last name is such an error.
  test "an error reaches the client, and the next call is answered",
       %{client: client, name: name} do
    start_server(Probe, self())

    for {{how, error}, count} <-
          Enum.with_index(
            [
              {"return", {"org.example.exdbus.Error.Returned", "returned"}},
              {"raise", {"org.example.exdbus.Error.Raised", "raised"}},
              {"crash", {@failed, "The method call failed."}},
              {"bad name", {@failed, "The method call failed."}}
            ],
            1
          ) do
      assert call(client, name, @path, @probe, "Fail", "s", [how]) == {:error, error}
      assert call(client, name, @path, @probe, "Count") == {:ok, count}
    end
  end

  describe "a call that is put off" do
    setup %{client: client, name: name} do
      server = start_server(Probe, self())
      :ok = DBus.Connection.subscribe(client.conn)
      {:ok, server: server, opts: [interface: @probe, destination: name]}
    end

    test "is answered by another process, after a later call was",
         %{client: client, opts: opts, server: server} do
      first = send_call(client, "Later", opts)
      second = send_call(client, "Later", opts)
      third = send_call(client, "Count", opts)

      reply = next_reply(client.conn)
      assert {Message.reply_serial(reply), Message.args(reply)} == {third, [1]}

      assert self() != server
      assert_receive {:later, first_call}, 5_000
      assert_receive {:later, second_call}, 5_000

      assert Server.reply_error(second_call, "org.example.exdbus.Error.Late", "late") == :ok
      error = next_reply(client.conn)
      assert Message.reply_serial(error) == second
      assert Message.error_name(error) == "org.example.exdbus.Error.Late"

      assert Server.reply(first_call, ["done"]) == :ok
      reply = next_reply(client.conn)
      assert {Message.reply_serial(reply), Message.args(reply)} == {first, ["done"]}
    end

    test "can still be answered after an answer that could not be sent",
         %{client: client, opts: opts} do
      serial = send_call(client, "Later", opts)
      assert_receive {:later, call}, 5_000

      assert {:error, {:marshal, _reason}} = Server.reply(call, [])
      assert {:error, {:marshal, _reason}} = Server.reply(call, [3])

      assert Server.reply_error(call, "too long", "text") ==
               {:error, {:invalid_error_name, "too long"}}

      assert Server.reply(call, ["done"]) == :ok
      reply = next_reply(client.conn)
      assert {Message.reply_serial(reply), Message.args(reply)} == {serial, ["done"]}
    end

    test "gets nothing if it asked for no reply", %{client: client, opts: opts} do
      _serial = send_call(client, "Later", opts ++ [no_reply_expected: true])
      assert_receive {:later, call}, 5_000
      assert Server.reply(call, ["done"]) == :ok
      assert Server.reply_error(call, "org.example.exdbus.Error.Late", "late") == :ok

      serial = send_call(client, "Count", opts)
      assert Message.reply_serial(next_reply(client.conn)) == serial
    end

    test "is an error to answer once the connection has ended",
         %{client: client, opts: opts, conn: conn} do
      _serial = send_call(client, "Later", opts)
      assert_receive {:later, call}, 5_000
      :ok = DBus.Connection.stop(conn)
      assert {:error, _reason} = Server.reply(call, ["done"])
    end
  end

  describe "a server does not start" do
    setup do
      Process.flag(:trap_exit, true)
      :ok
    end

    test "on a path that another one serves", %{client: client, name: name, conn: conn} do
      first = start_server(Hello.Server, [])

      assert Server.start_link(Hello.Server, [], conn: conn, path: @path) ==
               {:error, {:already_exported, first}}

      assert call(client, name, @path, @hello, "SayHello", "s", ["Ada"]) == {:ok, "Hello Ada"}
    end

    test "on a path that is none", %{conn: conn} do
      assert Server.start_link(Hello.Server, [], conn: conn, path: "Hello") ==
               {:error, {:invalid_path, "Hello"}}
    end

    # It runs first: had the path been exported, it would be the reason.
    test "when its init/1 stops it, before the path is exported", %{conn: conn} do
      start_server(Hello.Server, [])

      assert Server.start_link(Probe, {:stop, :no_paper}, conn: conn, path: @path) ==
               {:error, :no_paper}
    end
  end

  test "a server does not start with a contract that the library answers", %{conn: conn} do
    Process.flag(:trap_exit, true)

    for {module, name} <- [
          {Reserved, "org.freedesktop.DBus.Introspectable"},
          {ReservedProperties, "org.freedesktop.DBus.Properties"},
          {ReservedByName, "org.freedesktop.DBus.Peer"}
        ] do
      assert Server.start_link(module, self(), conn: conn, path: @path) ==
               {:error, {:reserved_interface, name}}
    end

    refute_received :started
  end

  test "a server does not start without the getter or the setter that its contracts need",
       %{conn: conn} do
    Process.flag(:trap_exit, true)

    for {module, name, arity} <- [
          {NoGetter, :handle_get, 3},
          {NoSetter, :handle_set, 4},
          {GetterOnly, :handle_set, 4}
        ] do
      assert Server.start_link(module, self(), conn: conn, path: @path) ==
               {:error, {:missing_callback, {module, name, arity}}}
    end

    refute_received :started

    # `Heater` of `DBus.PropertiesTest` needs both.
    assert is_pid(start_server(SetterOnly, []))
  end

  test "other messages are for handle_info/2, which can stop the server",
       %{client: client, name: name} do
    server = start_server(Probe, self())
    ref = Process.monitor(server)

    send(server, :hello)
    assert_receive {:handled, ^server, :hello}, 5_000

    send(server, {:stop, :normal})
    assert_receive {:DOWN, ^ref, :process, ^server, :normal}, 5_000

    # The default one ignores them.
    hello = start_server(Hello.Server, [], :hello)
    send(hello, :hello)
    assert call(client, name, @path, @hello, "SayHello", "s", ["Ada"]) == {:ok, "Hello Ada"}
    assert Process.alive?(hello)
  end

  describe "when the connection ends, the server stops with the reason of a shutdown" do
    test "while it is idle", %{conn: conn} do
      ref = Process.monitor(start_server(Hello.Server, []))
      :ok = DBus.Connection.stop(conn)
      assert_receive {:DOWN, ^ref, _, _, {:shutdown, {:connection_down, _reason}}}, 5_000
    end

    test "while a handler runs", %{client: client, name: name} do
      ref = Process.monitor(start_server(Probe, self()))
      call = Message.method_call(@path, "Disconnect", interface: @probe, destination: name)
      {:ok, _serial} = DBus.Connection.send(client.conn, call)
      assert_receive {:DOWN, ^ref, _, _, {:shutdown, {:connection_down, _reason}}}, 5_000
    end
  end

  # One end of a connected pair is given away with the call, and closed here. The
  # other reads its end only once every copy is closed, the server's included.
  describe "the descriptors of a call" do
    test "are closed when it is refused", %{client: client, name: name} do
      start_server(Hello.Server, [])

      assert {{:error, {"org.freedesktop.DBus.Error.InvalidArgs", _text}}, other_end} =
               call_with_socket(client, name, @path, @hello, "SayHello",
                 signature: "h",
                 args: [0]
               )

      assert :socket.recv(other_end, 0, 5_000) == {:error, :closed}
    end

    test "are closed when the contract has none", %{client: client, name: name} do
      start_server(Hello.Server, [])

      assert {{:ok, "Hello Ada"}, other_end} =
               call_with_socket(client, name, @path, @hello, "SayHello",
                 signature: "s",
                 args: ["Ada"]
               )

      assert :socket.recv(other_end, 0, 5_000) == {:error, :closed}
    end

    test "are closed when the library answers", %{client: client, name: name} do
      start_server(Hello.Server, [])

      assert {{:ok, "<!DOCTYPE" <> _}, other_end} =
               call_with_socket(
                 client,
                 name,
                 @path,
                 "org.freedesktop.DBus.Introspectable",
                 "Introspect",
                 []
               )

      assert :socket.recv(other_end, 0, 5_000) == {:error, :closed}
    end

    test "are closed when an index has none", %{client: client, name: name} do
      start_server(Probe, self())

      assert {{:error, {"org.freedesktop.DBus.Error.InvalidArgs", _text}}, other_end} =
               call_with_socket(client, name, @path, @probe, "Write", signature: "h", args: [1])

      assert :socket.recv(other_end, 0, 5_000) == {:error, :closed}
    end

    test "are for the handler to use, and closed after it", %{client: client, name: name} do
      start_server(Probe, self())

      assert {{:ok, :undefined}, other_end} =
               call_with_socket(client, name, @path, @probe, "Write", signature: "h", args: [0])

      assert :socket.recv(other_end, 16, 5_000) == {:ok, "from the handler"}
      assert :socket.recv(other_end, 0, 5_000) == {:error, :closed}
    end
  end

  # The handler makes a copy of what it is given. It returns it, for the library to close,
  # or gives it to the test.
  describe "the descriptors that a handler has" do
    setup do
      start_server(Probe, self())
      :ok
    end

    test "are closed once it has returned them", %{client: client, name: name} do
      for {how, count} <- [{"given", 1}, {"copy", 1}, {"both, twice", 4}] do
        {{:ok, reply}, other_end} = pass(client, name, how)
        fds = Message.dbus_message(reply, :fds)
        assert Message.args(reply) == [Enum.to_list(0..(count - 1))]
        assert length(Enum.uniq(fds)) == count

        close_kept(how == "given")

        # What the client has is its own.
        for fd <- fds do
          assert :ok = write(fd, "from the client")
          assert :ok = :dbus_fd.close(fd)
          assert :socket.recv(other_end, 15, 5_000) == {:ok, "from the client"}
        end

        assert :socket.recv(other_end, 0, 5_000) == {:error, :closed}
      end
    end

    test "are closed when its reply cannot be sent", %{client: client, name: name} do
      for how <- ["too many", "misfit"] do
        assert {{:error, {"org.freedesktop.DBus.Error.Failed", _}}, other_end} =
                 pass(client, name, how)

        assert :socket.recv(other_end, 0, 5_000) == {:error, :closed}
      end
    end

    test "are closed when it refuses or raises", %{client: client, name: name} do
      for how <- ["refuse", "raise"] do
        assert {{:error, {_name, _text}}, other_end} = pass(client, name, how)
        close_kept()
        assert :socket.recv(other_end, 0, 5_000) == {:error, :closed}
      end
    end

    test "are closed when no reply is asked for", %{client: client, name: name} do
      for how <- ["given", "copy"] do
        other_end = send_with_socket(client, pass_message(name, how, no_reply_expected: true))
        close_kept(how == "given")
        assert :socket.recv(other_end, 0, 5_000) == {:error, :closed}
      end
    end

    test "are still open in a copy, for who answers later", %{client: client, name: name} do
      other_end = send_with_socket(client, pass_message(name, "later", []))
      assert_receive {:later, call, copy}, 5_000

      assert :ok = Server.reply(call, [[copy]])
      assert_receive {:dbus, _conn, :method_return, _serial, reply}, 5_000
      assert [fd] = Message.dbus_message(reply, :fds)
      assert :ok = :dbus_fd.close(fd)

      # `reply/2` closes nothing.
      assert :ok = write(copy, "afterwards")
      assert :socket.recv(other_end, 10, 5_000) == {:ok, "afterwards"}
      assert :ok = :dbus_fd.close(copy)
      assert :socket.recv(other_end, 0, 5_000) == {:error, :closed}

      assert Server.reply(call, [[copy]]) == {:error, :ebadf}
    end
  end

  for how <- ["throw", "exit"] do
    test "the descriptors of a handler are closed when it stops with #{how}", context do
      ref = Process.monitor(start_server(Probe, self()))
      message = pass_message(context.name, unquote(how), no_reply_expected: true)
      other_end = send_with_socket(context.client, message)
      close_kept()
      assert_receive {:DOWN, ^ref, _, _, _reason}, 5_000
      assert :socket.recv(other_end, 0, 5_000) == {:error, :closed}
    end
  end

  # As `call_with_socket/6`, with the whole reply.
  defp pass(client, name, how) do
    {given, other_end} = socket_pair()
    {:ok, fd} = :socket.getopt(given, {:otp, :fd})
    message = name |> pass_message(how, []) |> Message.dbus_message(fds: [fd])
    result = DBus.RPC.call_message(client.conn, message, 5_000)
    :ok = :socket.close(given)
    {result, other_end}
  end

  defp pass_message(name, how, opts) do
    call = [interface: @probe, destination: name, signature: "sh", args: [how, 0]]
    Message.method_call(@path, "Pass", call ++ opts)
  end

  defp close_kept(kept? \\ true) do
    if kept? do
      assert_receive {:kept, copy}, 5_000
      assert :ok = :dbus_fd.close(copy)
    end
  end

  defp start_server(module, args, id \\ :server) do
    opts = [conn: DBus.get_conn(:session), path: @path]

    start_supervised!(%{
      id: id,
      start: {Server, :start_link, [module, args, opts]},
      restart: :temporary
    })
  end

  defp send_call(client, member, opts) do
    {:ok, serial} = DBus.Connection.send(client.conn, Message.method_call(@path, member, opts))
    serial
  end

  defp next_reply(conn) do
    assert_receive {:dbus, ^conn, type, _serial, message}
                   when type in [:method_return, :error],
                   5_000

    message
  end
end
