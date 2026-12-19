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
  end

  @path "/org/example/exdbus/Introspect"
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

  defp send_call(client, name, member, opts) do
    message = Message.method_call(@path, member, [destination: name] ++ opts)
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
