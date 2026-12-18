# The example of the documentation, for the tests of every layer.

defmodule Hello.Interface do
  @moduledoc false
  use DBus.Interface, name: "org.example.Hello"

  method "SayHello" do
    arg "name", "s", :in
    arg "message", "s", :out
  end
end

defmodule Hello.Server do
  @moduledoc false
  use DBus.Server, interfaces: [Hello.Interface]

  @impl true
  def init(opts), do: {:ok, %{greeting: Keyword.get(opts, :greeting, "Hello")}}

  @impl true
  def handle_method("SayHello", [name], _call, state) do
    {:reply, ["#{state.greeting} #{name}"], state}
  end
end
