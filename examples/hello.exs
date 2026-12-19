# An object served on the session bus: the example of the README.
#
#     mix run --no-halt examples/hello.exs
#
# `test/example_test.exs` runs it, and compares it with the README.

defmodule Hello.Interface do
  use DBus.Interface, name: "org.example.Hello"

  property "Greeting", "s", :readwrite

  method "SayHello" do
    arg "name", "s", :in
    arg "message", "s", :out
  end

  signal "Greeted" do
    arg "name", "s"
  end
end

defmodule Hello.Server do
  use DBus.Server, interfaces: [Hello.Interface]

  @impl true
  def init(opts), do: {:ok, %{greeting: Keyword.get(opts, :greeting, "Hello")}}

  @impl true
  def handle_method("SayHello", [name], _call, state) do
    :ok = DBus.Server.emit(Hello.Interface, "Greeted", [name])
    {:reply, ["#{state.greeting} #{name}"], state}
  end

  @impl true
  def handle_get("Greeting", _call, state), do: {:reply, state.greeting, state}

  @impl true
  def handle_set("Greeting", value, _call, state), do: {:ok, %{state | greeting: value}}
end

defmodule Hello.Service do
  use DBus.Service, name: "org.example.Hello"

  object "/org/example/Hello", Hello.Server, greeting: "Hi"
end

children = [
  {DBus, [:session]},
  {Hello.Service, bus: :session}
]

{:ok, _supervisor} = Supervisor.start_link(children, strategy: :one_for_one)

# The supervisor is linked to the process that runs this script, and would stop
# with it: `--no-halt` keeps the VM, and not that process.
Process.sleep(:infinity)
