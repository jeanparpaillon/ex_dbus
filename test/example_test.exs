defmodule DBus.ExampleTest.Readme do
  @moduledoc false

  # The blocks of code of a language, in the section on serving an object and
  # before its subsections: they are those of the example.
  def blocks(language) do
    [_before, section] = "README.md" |> File.read!() |> String.split("\n## Serving an object\n")
    [example | _subsections] = String.split(section, "\n### ", parts: 2)

    ~r/^```#{language}\n(.*?)^```$/ms
    |> Regex.scan(example, capture: :all_but_first)
    |> List.flatten()
  end
end

defmodule DBus.ExampleTest do
  use ExUnit.Case, async: true

  alias DBus.ExampleTest.Readme

  # All of the file but its comments, and the line that keeps the script alive.
  test "the README shows examples/hello.exs" do
    code =
      "examples/hello.exs"
      |> File.read!()
      |> String.replace(~r/^#.*\n/m, "")
      |> String.trim_leading()

    assert Enum.join(Readme.blocks("elixir"), "\n") <> "\nProcess.sleep(:infinity)\n" == code
  end
end

defmodule DBus.ExampleTest.Bus do
  use DBus.BusCase

  alias DBus.Connection
  alias DBus.ExampleTest.Readme
  alias DBus.Message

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

    run |> start() |> await_name(client.conn, "")

    # Again once the service has started: the script must not end behind it.
    for _call <- 1..3 do
      assert sh(call) =~ ~s(string "Hi Ada")
    end

    output = sh(introspect)
    assert output =~ ~r/^\.SayHello +method /m
    assert output =~ ~r/^\.Greeted +signal +s /m
    assert output =~ ~r/^\.Greeting +property +s +"Hi" +emits-change writable/m

    assert sh(get) == ~s(s "Hi"\n)
    assert sh(set) == ""
    assert sh(get) == ~s(s "Hey"\n)
    assert sh(call) =~ ~s(string "Hey Ada")

    # Nothing says that the monitor listens, but a signal that it prints.
    port = start(monitor)
    printed = monitored(port, "member=Greeted", fn -> sh(call) end)
    assert printed =~ ~r/member=Greeted\n +string "Ada"/

    assert sh(set) == ""
    printed = monitored(port, ~s(string "Hey"), fn -> :ok end)
    assert printed =~ ~r/member=PropertiesChanged\n +string "org.example.Hello"/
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

  # `exec`, for the process of the port to be the VM, and not a shell that would
  # leave it behind.
  defp start(command) do
    port =
      Port.open({:spawn_executable, System.find_executable("sh")}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        args: ["-c", "exec " <> command],
        env: [{~c"MIX_ENV", to_charlist(Mix.env())}]
      ])

    {:os_pid, pid} = Port.info(port, :os_pid)
    on_exit(fn -> System.cmd("sh", ["-c", "kill #{pid}"], stderr_to_stdout: true) end)
    port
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
