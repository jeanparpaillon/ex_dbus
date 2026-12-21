defmodule DBus.ExampleTest.Readme do
  @moduledoc false

  # The blocks of code of a language, in the section on serving an object and
  # before its subsections: they are those of the example.
  def blocks(language) do
    [_before, section] = "README.md" |> File.read!() |> String.split("\n## Serving an object\n")
    [example | _subsections] = String.split(section, "\n### ", parts: 2)
    DBus.CodeBlocks.blocks(example, language)
  end

  # The code of the section on calling an object: before its subsections, or in the one
  # that has this title. The second module of tests runs it.
  def calling(title \\ nil), do: section("Calling an object", title)

  # That of a subsection on serving an object.
  def serving(title), do: section("Serving an object", title)

  defp section(name, title) do
    [_before, section] = "README.md" |> File.read!() |> String.split("\n## #{name}\n")
    [section | _next] = String.split(section, "\n## ", parts: 2)
    parts = String.split(section, "\n### ")

    part =
      if title, do: Enum.find(parts, &String.starts_with?(&1, title <> "\n")), else: hd(parts)

    DBus.CodeBlocks.blocks(part, "elixir")
  end
end

defmodule DBus.ExampleTest do
  use ExUnit.Case, async: true

  alias DBus.CodeBlocks
  alias DBus.ExampleTest.Readme

  test "the README shows examples/hello.exs" do
    assert Enum.join(Readme.blocks("elixir"), "\n") == CodeBlocks.script("examples/hello.exs")
  end

  test "the rules for coding agents show a call of the README, and examples/hello.exs" do
    calling = Readme.calling() ++ Readme.calling("When a call fails")
    blocks = "usage-rules.md" |> File.read!() |> CodeBlocks.blocks("elixir")
    assert blocks == [Enum.join(calling, "\n"), CodeBlocks.script("examples/hello.exs")]
  end

  test "the guide of the tray icon shows examples/tray_icon.exs" do
    blocks = "guides/tray-icon.md" |> File.read!() |> CodeBlocks.blocks("elixir")
    assert Enum.join(blocks, "\n") == CodeBlocks.script("examples/tray_icon.exs")
  end
end

defmodule DBus.ExampleTest.Bus do
  use DBus.BusCase

  import ExUnit.CaptureIO

  alias DBus.Connection
  alias DBus.ExampleTest.Readme
  alias DBus.Message

  require Message

  # It starts another VM.
  @moduletag timeout: 120_000
  @moduletag :dbus_send
  @moduletag :busctl

  test "the commands of the README start the example, call it, change its property, and " <>
         "show its signals",
       %{client: client} do
    [run, call, introspect, get, set, monitor] = Readme.blocks("sh")

    :ok = Connection.subscribe(client.conn)
    rule = [type: :signal, member: "NameOwnerChanged", arg: {0, "org.example.Hello"}]
    :ok = DBus.Bus.add_match(client.bus, rule)

    run |> start_program() |> await_name(client.conn, "")

    # Again once the service has started: the script must not end behind it.
    for _call <- 1..3 do
      assert sh(call) =~ ~s(string "Hi Ada")
    end

    output = sh(introspect)
    assert output =~ ~r/^\.SayHello +method /m
    assert output =~ ~r/^\.Greeted +signal +s /m
    assert output =~ ~r/^\.Greeting +property +s +"Hi" +emits-change writable/m

    assert sh(get) == ~s(s "Hi"\n)

    # `Hello.Interface` is here that of `test/support`, as another program would have it.
    {_result, bindings} = Readme.calling() |> Enum.join("\n") |> Code.eval_string()
    [failing] = Readme.calling("When a call fails")
    assert {"Hey Ada", _bindings} = Code.eval_string(failing, bindings)
    nobody = %{bindings[:hello] | destination: "org.example.exdbus.Nobody"}
    assert {"Nobody is there", _bindings} = Code.eval_string(failing, hello: nobody)
    assert Hello.Interface.set_greeting(bindings[:hello], "Hi") == :ok

    assert sh(get) == ~s(s "Hi"\n)
    assert sh(set) == ""
    assert sh(get) == ~s(s "Hey"\n)
    assert sh(call) =~ ~s(string "Hey Ada")

    # Nothing says that the monitor listens, but a signal that it prints.
    port = start_program(monitor)
    printed = monitored(port, "member=Greeted", fn -> sh(call) end)
    assert printed =~ ~r/member=Greeted\n +string "Ada"/

    assert sh(set) == ""
    printed = monitored(port, ~s(string "Hey"), fn -> :ok end)
    assert printed =~ ~r/member=PropertiesChanged\n +string "org.example.Hello"/

    watches_the_example(bindings[:hello])
  end

  # The client of the README that receives signals, with the example in the other program.
  defp watches_the_example(hello) do
    [watcher] = Readme.calling("Receiving its signals")
    {{:module, module, _beam, _result}, _bindings} = Code.eval_string(watcher)

    printed =
      capture_io(fn ->
        {:ok, pid} = module.start_link(hello)
        assert :sys.get_state(pid).values == %{"Greeting" => "Hey"}

        {:ok, "Hey Ada"} = Hello.Interface.say_hello(hello, "Ada")
        :ok = Hello.Interface.set_greeting(hello, "Hello")
        # The signals come in their order.
        await_values(pid, %{"Greeting" => "Hello"})

        ref = Process.monitor(pid)
        Process.unlink(pid)
        Process.exit(DBus.get_conn(:session), :kill)
        assert_receive {:DOWN, ^ref, :process, ^pid, {:connection_down, _reason}}, 5_000
      end)

    assert printed == "Ada was greeted\n"
  end

  defp await_values(pid, values, tries \\ 500) do
    cond do
      :sys.get_state(pid).values == values ->
        :ok

      tries == 0 ->
        flunk("the values are still #{inspect(:sys.get_state(pid).values)}")

      true ->
        Process.sleep(10)
        await_values(pid, values, tries - 1)
    end
  end

  # The service is played here, by its unique name: the bus may be that of a desktop.
  test "the README calls the service of another program, and the bus", %{client: client} do
    [contract, call] = Readme.calling("A service written by others")
    {{:module, interface, _beam, _result}, _bindings} = Code.eval_string(contract)

    start_supervised!(%{
      id: :notifications,
      start:
        {DBus.Server, :start_link,
         [
           notifications(interface),
           self(),
           [conn: client.conn, path: "/org/freedesktop/Notifications"]
         ]}
    })

    here = ~s(:session, "#{DBus.Bus.unique_name(client.bus)}")
    to_here = String.replace(call, ~s(:session, "org.freedesktop.Notifications"), here)
    assert to_here != call
    Code.eval_string(to_here)

    assert_receive {:notified, [_app, 0, "", "Done", "42 files", [], hints, -1]}, 5_000

    assert hints == %{
             "category" => Message.dbus_variant(type: :string, value: "transfer.complete"),
             "urgency" => Message.dbus_variant(type: :byte, value: 1)
           }

    [bus] = Readme.calling("The bus")
    {_result, bindings} = Code.eval_string(bus)
    assert DBus.Bus.unique_name(client.bus) in bindings[:names]
  end

  # Both sides are the README's: its handler gives the descriptor that its client closes.
  # `open_fd/0` says how the other end tells that nothing holds it any more.
  test "the README closes the descriptors that it receives, and leaves none open", context do
    [contract, inhibit, close] = Readme.calling("A call that returns a file descriptor")
    Code.eval_string(contract)
    [handler] = Readme.serving("File descriptors")
    {served, other_end} = DBus.BusCase.socket_pair()

    # `Inhibit` is the method `Open` of the README, with arguments.
    inhibitor = String.replace(handler, ~s("Open", []), ~s("Inhibit", [_, _, _, "delay"]))
    assert inhibitor != handler

    {{:module, module, _beam, _result}, _bindings} =
      Code.eval_string("""
      defmodule DBus.ExampleTest.Inhibitor do
        use DBus.Server, interfaces: [Login.Interface]
        @impl true
        #{inhibitor}
      end
      """)

    opts = [conn: context.client.conn, path: "/org/freedesktop/login1"]
    start = {DBus.Server, :start_link, [module, %{socket: served}, opts]}
    start_supervised!(%{id: :inhibitor, start: start})

    here = ~s(:session, "#{DBus.Bus.unique_name(context.client.bus)}")
    to_here = String.replace(inhibit, ~s(:system, "org.freedesktop.login1"), here)
    assert to_here != inhibit
    {_result, bindings} = Code.eval_string(to_here)

    # The server has closed its copy, and its socket is as it was.
    assert :ok = write(bindings[:lock], "held")
    assert :socket.recv(other_end, 4, 5_000) == {:ok, "held"}
    assert :ok = :socket.send(served, "still there")
    assert :socket.recv(other_end, 11, 5_000) == {:ok, "still there"}

    Code.eval_string(close, bindings)
    :ok = :socket.close(served)
    assert :socket.recv(other_end, 0, 5_000) == {:error, :closed}
  end

  # It is compiled after the contract that it implements.
  defp notifications(interface) do
    {:module, module, _beam, _result} =
      Module.create(
        Module.concat(__MODULE__, Notifications),
        quote do
          use DBus.Server, interfaces: [unquote(interface)]

          @impl true
          def init(test), do: {:ok, test}

          @impl true
          def handle_method("Notify", _args, call, test) do
            send(test, {:notified, DBus.Message.typed_args(call.message)})
            {:reply, [1], test}
          end
        end,
        Macro.Env.location(__ENV__)
      )

    module
  end

  # What is printed, up to a text and the end of its signal. `again` is done as long as
  # nothing comes.
  defp monitored(port, text, again, output \\ "", tries \\ 50) do
    if output =~ ~r/#{text}.*\n.*\n/ do
      output
    else
      again.()

      receive do
        {^port, {:data, data}} ->
          monitored(port, text, again, output <> data, tries)

        {^port, {:exit_status, status}} ->
          flunk("the monitor ended with the status #{status}:\n#{output}")
      after
        100 ->
          if tries == 0, do: flunk("the monitor did not print #{text}:\n#{output}")
          monitored(port, text, again, output, tries - 1)
      end
    end
  end

  defp sh(command) do
    {output, status} = System.cmd("sh", ["-c", command], stderr_to_stdout: true)
    assert status == 0, output
    output
  end

  defp await_name(port, conn, output) do
    receive do
      {^port, {:data, data}} ->
        await_name(port, conn, output <> data)

      {^port, {:exit_status, status}} ->
        flunk("the example ended with the status #{status}:\n#{output}")

      {:dbus, ^conn, :signal, _serial, message} ->
        # The bus also tells a connection of its own name.
        if Message.member(message) != "NameOwnerChanged", do: await_name(port, conn, output)
    after
      60_000 -> flunk("the example did not get its name:\n#{output}")
    end
  end
end
