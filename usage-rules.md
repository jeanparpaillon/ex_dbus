# Rules for using ex_dbus

`ex_dbus` exposes an Elixir application on D-Bus, and calls the services of others. These rules are for the
version that they come with. The documentation is in the `lib/` beside this file: read that of
`DBus.Interface`, `DBus.Server` and `DBus.Service` before you write one.

- **This is not `ex_dbus` 0.1.** `ExDBus.Service`, its `schema:` and its `router:` are gone, with every `ExDBus`
  module, `DBus.Schema` and `DBus.Router`. Do not write from memory.
- Add `import_deps: [:ex_dbus]` to `.formatter.exs`, and write the declarations without parentheses.

## Three layers, three modules

- **The contract**, `use DBus.Interface`: methods, properties and signals, with their D-Bus types. No object
  path, and no code.
- **The server**, `use DBus.Server`: the handlers and the state of **one** object, in a process of its own. It
  knows neither its path nor the bus name.
- **The service**, `use DBus.Service`: the bus name, and which server is at which path. No handler.
- Start `{DBus, [:session]}`, or `:system`, once for each bus, then the service with `bus: :session`, in the
  supervision tree of the application. The service stops with its connection, and its supervisor starts it again.

## Contract

- An argument has one complete type: `"s"`, `"as"`, `"a{sv}"`, `"(su)"`. Two strings are two `arg`, not `"ss"`.
- The arguments of a method have a direction, `:in` or `:out`. Those of a signal have none.
- `emits_changed:` of a property is `true`, `:invalidates`, `:const` or `false`.

## Server

- `c:DBus.Server.handle_method/4` takes the arguments as a list, and returns the values as a list, even for one:
  `{:reply, ["Hi Ada"], state}`. It is `{:reply, [], state}` for none. Never return a type: the contract has it.
- `c:DBus.Server.handle_get/3` returns a bare value, `{:reply, value, state}`, and `c:DBus.Server.handle_set/4`
  returns `{:ok, state}`. Each is required if a property can be read, or written.
- Names of members are strings, as the contract writes them: `"SayHello"`. Strings are binaries, dictionaries
  are maps, and structures are tuples.
- **Do not write what is answered for you.** A handler only sees a call that fits the contract. Unknown methods,
  wrong types, `Introspectable`, `Properties` and `Peer` never reach it: no clause for them, and no contract of
  those names.
- Refuse a call with `{:error, "org.example.Hello.Error.NoName", "text", state}`, or
  `raise DBus.Error.InvalidArgs, message: "text"`. Any other exception is a `Failed` for the caller.
- A handler that takes its time holds its object. Return `{:noreply, state}`, and answer from a task with
  `DBus.Server.reply/2` or `DBus.Server.reply_error/3`. Nobody does it for you: an unanswered call times out.

## Signals and changes of properties

- `DBus.Server.emit/3` and `DBus.Server.properties_changed/2` work in a callback of the server only, and not
  in `init/1`. From anywhere else, send the server a message, and emit in `handle_info/2`.
- Write `:ok = DBus.Server.emit(...)`: what does not fit the contract is an `{:error, reason}`, and is not sent.
- What a client sets is announced already. Call `DBus.Server.properties_changed/2` for what the application
  changes by itself, with the new values: `%{"Greeting" => "Hey"}`.

## The name

- The service requests it, after its objects are served, and gives it back. Do not call `DBus.Bus.request_name/2`.
- By default, the service does not start if the name is taken. `when_taken: :wait` waits for it, and
  `notify: pid` sends `{:dbus_name, name, :acquired | :queued | :lost}`.

## Variants

- State the type of what a variant holds, after `require DBus.Message`:
  `DBus.Message.dbus_variant(type: :string, value: "a")`. **A bare string is sent as an array of bytes**, and a
  bare map is refused.
- The value of a property is not one: give it bare, unless its own type is `"v"` or has one, as `"a{sv}"`.

## Tests

- `DBus.Server.Testing.call/5`, `DBus.Server.Testing.get/4` and `DBus.Server.Testing.set/5` run a handler without
  a bus. A signal is then a message to the test: `{:dbus_signal, Hello.Interface, "Greeted", ["Ada"]}`.
- With a bus: `dbus-run-session -- mix test`.

## Calling a service

- Through a contract too, with a `DBus.RemoteObject`, and not with a message built by hand. An object that calls
  itself waits for itself.

## Not there

Say so rather than invent it: receiving signals through a contract, `ObjectManager`, objects added to a service
once it runs, and a contract read from XML.

## Example

```elixir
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
```

```elixir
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
```

```elixir
defmodule Hello.Service do
  use DBus.Service, name: "org.example.Hello"

  object "/org/example/Hello", Hello.Server, greeting: "Hi"
end
```

```elixir
children = [
  {DBus, [:session]},
  {Hello.Service, bus: :session}
]

{:ok, _supervisor} = Supervisor.start_link(children, strategy: :one_for_one)
```
