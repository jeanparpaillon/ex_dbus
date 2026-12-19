defmodule DBus.IntrospectTest do
  use DBus.BusCase

  import DBus.IntrospectionXml
  import ExUnit.CaptureLog

  alias DBus.Connection
  alias DBus.Interfaces
  alias DBus.Message
  alias DBus.Server

  defmodule Holder.Interface do
    use DBus.Interface, name: "org.example.exdbus.Holder"

    annotation "org.example.exdbus.Since", "1.2"

    method "Hold" do
      arg "options", "a{sv}", :in
      arg "released", "b", :out
      annotation "org.freedesktop.DBus.Deprecated", "true"
    end
  end

  defmodule Holder do
    use DBus.Server, interfaces: [Holder.Interface, Hello.Interface]

    @impl true
    def handle_method("Hold", [_options], _call, test) do
      send(test, {:held, self()})

      receive do
        :release -> {:reply, [true], test}
      end
    end

    def handle_method("SayHello", [name], _call, test), do: {:reply, ["Hello #{name}"], test}

    @impl true
    def handle_get("Greeting", _call, test), do: {:reply, "Hello", test}

    @impl true
    def handle_set("Greeting", _value, _call, test), do: {:ok, test}
  end

  defmodule Here do
    use DBus.Service, name: "org.example.exdbus.p#{System.pid()}.Here"

    object "/org/example/exdbus/Introspect", Hello.Server
  end

  defmodule There do
    use DBus.Service, name: "org.example.exdbus.p#{System.pid()}.There"

    object "/net/example/There", Hello.Server
  end

  @path "/org/example/exdbus/Introspect"
  @unknown_object "org.freedesktop.DBus.Error.UnknownObject"
  @introspectable "org.freedesktop.DBus.Introspectable"

  setup do
    name = "org.example.exdbus.p#{System.pid()}.Introspect"
    {:ok, :primary_owner} = DBus.Bus.request_name(DBus.get_proxy(:session), name)
    {:ok, name: name, conn: DBus.get_conn(:session)}
  end

  test "an object describes its contracts, which a client reads", %{client: client, name: name} do
    start_server(Holder, self(), @path)

    assert introspect(client, name, @path) ==
             {"node", [],
              [
                expected(Holder.Interface),
                expected(Hello.Interface),
                expected(Interfaces.Introspectable),
                expected(Interfaces.Properties),
                expected(Interfaces.Peer)
              ]}

    # It goes on serving.
    assert call(client, name, @path, "org.example.Hello", "SayHello", "s", ["Ada"]) ==
             {:ok, "Hello Ada"}
  end

  # The connection has heard that a server is gone once it answers for its path.
  test "an object lists those below it, as long as they are there", %{client: client, name: name} do
    start_server(Hello.Server, [], @path)
    start_server(Hello.Server, [], @path <> "/Near")
    start_server(Hello.Server, [], @path <> "/Some/Where")

    assert children(introspect(client, name, @path)) == ["Near", "Some"]
    assert children(introspect(client, name, @path <> "/Near")) == []

    :ok = stop_supervised(@path <> "/Near")

    assert {:error, {"org.freedesktop.DBus.Error.UnknownObject", _text}} =
             call(client, name, @path <> "/Near", @introspectable, "Introspect")

    assert children(introspect(client, name, @path)) == ["Some"]
  end

  test "an object held in its handler answers after it, and delays no other",
       %{client: client, name: name} do
    start_server(Holder, self(), @path)
    start_server(Hello.Server, [], @path <> "/Other")

    held = send_call(client, name, "Hold", signature: "a{sv}", args: [%{}])
    assert_receive {:held, server}, 5_000
    introspected = send_call(client, name, "Introspect", [])

    assert children(introspect(client, name, @path <> "/Other")) == []
    assert children(introspect(client, name, "/org/example/exdbus")) == ["Introspect"]

    # Its first reply is that of the handler, though the client has one more since.
    send(server, :release)
    assert {^held, reply} = next_reply(client.conn)
    assert Message.args(reply) == [true]
    assert {^introspected, reply} = next_reply(client.conn)
    assert [xml] = Message.args(reply)
    assert children(parse(xml)) == ["Other"]
  end

  # The call is ahead of the end of the connection in the queue of the server.
  test "a connection that has ended is no crash", %{conn: conn} do
    server = start_server(Hello.Server, [], @path)
    ref = Process.monitor(server)
    :ok = :sys.suspend(server)
    send(server, {:dbus, conn, :method_call, 1, received("Introspect")})
    :ok = Connection.stop(conn)

    log =
      capture_log(fn ->
        :ok = :sys.resume(server)
        assert_receive {:DOWN, ^ref, _, _, {:shutdown, {:connection_down, _reason}}}, 5_000
      end)

    assert log =~ "#{@introspectable}.Introspect on #{@path} could not be sent"
  end

  describe "the paths above the objects" do
    test "lead from / down to each, again after the connection is lost", %{client: client} do
      name = Here.__dbus_options__()[:name]
      :ok = Connection.subscribe(client.conn)
      rule = [type: :signal, member: "NameOwnerChanged", arg: {0, name}]
      :ok = DBus.Bus.add_match(client.bus, rule)

      start_supervised!({Here, bus: :session})
      await_owner(client, name)
      first = walk(client, name, "/")

      above =
        for module <- [Interfaces.Introspectable, Interfaces.Properties, Interfaces.Peer],
            do: expected(module)

      assert [{"/", root}, {"/org", org}, {"/org/example", example}, {_, exdbus}, {@path, node}] =
               first

      assert root == {"node", [], above ++ [{"node", [{"name", "org"}], []}]}
      assert children(org) == ["example"]
      assert children(example) == ["exdbus"]
      assert children(exdbus) == ["Introspect"]
      assert node == {"node", [], [expected(Hello.Interface) | above]}

      # The name is requested last, so its new owner has everything back.
      Process.exit(DBus.get_conn(:session), :kill)
      await_owner(client, name)
      assert walk(client, name, "/") == first
    end

    test "are those of every service of the connection", %{client: client, name: name} do
      start_supervised!({Here, bus: :session})
      start_supervised!({There, bus: :session})

      assert children(introspect(client, name, "/")) == ["net", "org"]
      assert {"/net/example/There", _} = client |> walk(name, "/net") |> List.last()

      :ok = stop_supervised(There)

      assert {:error, {@unknown_object, _text}} =
               call(client, name, "/net/example/There", @introspectable, "Introspect")

      assert children(introspect(client, name, "/")) == ["org"]
      assert {@path, _} = client |> walk(name, "/") |> List.last()
    end

    test "answer nothing else", %{client: client, name: name} do
      start_server(Hello.Server, [], @path)

      assert call(client, name, "/org", "org.example.Hello", "SayHello", "s", ["Ada"]) ==
               {:error,
                {"org.freedesktop.DBus.Error.UnknownInterface",
                 "Unknown interface 'org.example.Hello'."}}

      assert call(client, name, "/org", @introspectable, "Nope") ==
               {:error,
                {"org.freedesktop.DBus.Error.UnknownMethod",
                 "Unknown method 'Nope' on interface '#{@introspectable}'."}}
    end

    # The first reply would be that of the first call.
    test "answer no call that asks for no reply", %{client: client, name: name} do
      start_server(Hello.Server, [], @path)

      for path <- ["/org", "/nowhere"] do
        _quiet = send_call(client, name, "Introspect", [no_reply_expected: true], path)
        serial = send_call(client, name, "Introspect", [], path)
        assert {^serial, _reply} = next_reply(client.conn)
      end
    end

    test "close the descriptors of a call", %{client: client, name: name} do
      start_server(Hello.Server, [], @path)

      for {path, interface} <- [
            {"/org", @introspectable},
            {"/org", "org.example.Hello"},
            {"/nowhere", @introspectable}
          ] do
        {_result, other_end} =
          call_with_socket(client, name, path, interface, "Introspect", [])

        assert :socket.recv(other_end, 0, 5_000) == {:error, :closed}
      end
    end
  end

  test "a path that leads to no object is unknown, / included", %{client: client, name: name} do
    assert call(client, name, "/", @introspectable, "Introspect") ==
             {:error, {@unknown_object, "Unknown object '/'."}}

    start_server(Hello.Server, [], @path)
    assert children(introspect(client, name, "/")) == ["org"]

    for path <- ["/net", "/org/exam", @path <> "/Below"] do
      assert call(client, name, path, @introspectable, "Introspect") ==
               {:error, {@unknown_object, "Unknown object '#{path}'."}}
    end
  end

  test "an application has no subtree at /, but can have an object there",
       %{client: client, name: name, conn: conn} do
    assert {:error, {:already_exported, _pid}} = Connection.export(conn, "/", [:subtree])

    start_server(Hello.Server, [], "/")
    start_server(Hello.Server, [], @path)

    assert {"node", [], [hello | _]} = root = introspect(client, name, "/")
    assert hello == expected(Hello.Interface)
    assert children(root) == ["org"]
  end

  # The connection is registered before it has said anything to the bus, so a process
  # that looks for it can be first to take the subtree.
  test "DBus does not start when / is taken, and leaves nothing behind" do
    :ok = stop_supervised(DBus)
    thief = spawn_link(&take_root/0)

    assert DBus.start_link(:session) ==
             {:error,
              {:shutdown, {:failed_to_start_child, DBus.Tree, {:already_exported, thief}}}}

    assert DBus.get_conn(:session) == nil

    start_supervised!({DBus, [:session]})
  end

  describe "busctl" do
    @describetag :busctl

    setup do
      start_supervised!({Here, bus: :session})
      :ok
    end

    test "introspect lists the method of the contract" do
      output = busctl(["introspect", Here.__dbus_options__()[:name], @path])
      assert output =~ ~r/^org\.example\.Hello +interface /m
      assert output =~ ~r/^\.SayHello +method +s +s /m
    end

    test "tree finds the object" do
      assert String.split(busctl(["tree", "--list", Here.__dbus_options__()[:name]])) ==
               ["/", "/org", "/org/example", "/org/example/exdbus", @path]
    end
  end

  defp busctl(args) do
    {output, status} = System.cmd("busctl", ["--user" | args], stderr_to_stdout: true)
    assert status == 0, output
    output
  end

  defp take_root do
    case Process.whereis(:dbus_session_conn) do
      nil ->
        take_root()

      conn ->
        :ok = Connection.export(conn, "/", [:subtree])
        Process.sleep(:infinity)
    end
  end

  # Every node from a path down, the parents first, with one call for each.
  defp walk(client, name, path) do
    node = introspect(client, name, path)
    below = for child <- children(node), do: walk(client, name, Path.join(path, child))
    [{path, node} | Enum.concat(below)]
  end

  # The client also hears of its own name, and of the names that are lost.
  defp await_owner(%{conn: conn} = client, name) do
    assert_receive {:dbus, ^conn, :signal, _serial, message}, 5_000

    case Message.args(message) do
      [^name, _old, new] when new != "" -> :ok
      _other -> await_owner(client, name)
    end
  end

  defp start_server(module, args, path) do
    opts = [conn: DBus.get_conn(:session), path: path]

    start_supervised!(%{
      id: path,
      start: {Server, :start_link, [module, args, opts]},
      restart: :temporary
    })
  end

  defp introspect(client, name, path) do
    assert {:ok, xml} = call(client, name, path, @introspectable, "Introspect")
    parse(xml)
  end

  defp children({"node", [], elements}) do
    for {"node", [{"name", name}], []} <- elements, do: name
  end

  defp send_call(client, name, member, opts, path \\ @path) do
    message = Message.method_call(path, member, [destination: name] ++ opts)
    {:ok, serial} = Connection.send(client.conn, message)
    serial
  end

  defp next_reply(conn) do
    assert_receive {:dbus, ^conn, type, _serial, message}
                   when type in [:method_return, :error],
                   5_000

    {Message.reply_serial(message), message}
  end

  # A call as a connection delivers it.
  defp received(member) do
    message = Message.method_call(@path, member, interface: @introspectable)
    binary = :dbus_marshaller.marshal_message(:dbus_message.set_serial(1, message))
    {:ok, [message], ""} = :dbus_marshaller.unmarshal_data(binary)
    message
  end
end
