# Rules for using ex_dbus

`ex_dbus` exposes an Elixir application on D-Bus, and calls other services. The documentation is in the `lib/`
beside this file: read `DBus.Interface`, `DBus.Server` and `DBus.Service` to serve, `DBus.RemoteObject` to call.

- **This is not `ex_dbus` 0.1.** `ExDBus.Service`, its `schema:` and its `router:` are gone, with every `ExDBus`
  module, `DBus.Schema` and `DBus.Router`. Do not write from memory.
- Add `import_deps: [:ex_dbus]` to `.formatter.exs`, and write the declarations without parentheses.

## Three layers, three modules

- **The contract**, `use DBus.Interface`: methods, properties and signals, with their D-Bus types. No path, no code.
- **The server**, `use DBus.Server`: the handlers and the state of **one** object, in a process. No path, no name.
- **The service**, `use DBus.Service`: the bus name, and which server is at which path. No handler.
- Start `{DBus, [:session]}`, or `:system`, then the service with `bus: :session`, in the supervision tree of the
  application. A bus starts once in a VM: a library gives a name, `{DBus, [:session, [name: MyLib]]}`, and uses
  `MyLib` wherever `:session` goes. To outlive a bus that is restarted, add `reconnect: true` to the options.

## Contract and server

- An argument has one complete type: `"s"`, `"as"`, `"a{sv}"`, `"(su)"`. Two strings are two `arg`, not `"ss"`.
- `emits_changed:` of a property is `true`, `:invalidates`, `:const` or `false`.
- `c:DBus.Server.handle_method/4` takes the arguments as a list, and returns the values as a list, even for one:
  `{:reply, ["Hi Ada"], state}`. It is `{:reply, [], state}` for none. Never return a type: the contract has it.
- `c:DBus.Server.handle_get/3` returns a bare value, `{:reply, value, state}`, and `c:DBus.Server.handle_set/4`
  returns `{:ok, state}`. Each is required if a property can be read, or written.
- Members are strings: `"SayHello"`. Strings and received bytes are binaries, dictionaries maps, structures tuples.
- **Do not write what is answered for you.** A handler only sees a call that fits the contract. Unknown methods,
  wrong types, `Introspectable`, `Properties` and `Peer` never reach it: no clause, and no contract, for them.
- Refuse a call with `{:error, "org.example.Hello.Error.NoName", "text", state}`, or
  `raise DBus.Error.InvalidArgs, message: "text"`. Any other exception is a `Failed` for the caller.
- Before asking the user (polkit), read `DBus.Message.allow_interactive_authorization?(call.message)`. If it is
  `false`, raise `DBus.Error.InteractiveAuthorizationRequired`, not `AccessDenied`: the caller may call again.
- A handler that takes its time holds its object. Return `{:noreply, state}`, and answer from a task with
  `DBus.Server.reply/2` or `DBus.Server.reply_error/3`. Nobody does it for you: an unanswered call times out.
- The value of an `h` is a file descriptor. **A handler closes none**, given or returned: the library does it
  after the answer. To keep one, or to return that of a socket, make a copy with `:dbus_fd.dup/1`.

## Signals and changes of properties

- `DBus.Server.emit/3` and `DBus.Server.properties_changed/2` work in a callback of the server only, and not
  in `init/1`. From anywhere else, send the server a message, and emit in `handle_info/2`.
- Write `:ok = DBus.Server.emit(...)`: what does not fit the contract is an `{:error, reason}`, and is not sent.
- `DBus.Server.properties_changed/2` is for what the application changes. What a client sets is announced already.

## The name

- The service requests it, after its objects are served, and gives it back. Do not call `DBus.Bus.request_name/2`.
- By default, the service does not start if the name is taken. `when_taken: :wait` waits for it, and
  `notify: pid` sends `{:dbus_name, name, :acquired | :queued | :lost}`.

## Variants

- State the type of what a variant holds, after `require DBus.Message`:
  `DBus.Message.dbus_variant(type: :uint32, value: 1)`. Without it, a binary or an atom is sent as a string, an
  integer with the type its size suggests, and a list or a map is refused. Bytes need `type: {:array, :byte}`.
- A `"d"` is a float, or `:nan`, `:infinity` or `:neg_infinity`: check it before any arithmetic.
- The value of a property is not one: give it bare, unless its own type is `"v"` or has one, as `"a{sv}"`.

## Tests

- `DBus.Server.Testing.call/5`, and `get/4` and `set/5` beside it, run a handler without a bus. Its signals are then
  messages: `{:dbus_signal, Hello.Interface, "Greeted", ["Ada"]}`. For a bus, `dbus-run-session -- mix test`.

## Calling a service

- Through a contract too: that of the server, or one that you write from `busctl introspect`, with only the
  members that you call. It has a function for each method and property, named in snake case.
- A method returns `:ok` without an `:out` argument, `{:ok, value}` with one, `{:ok, {a, b}}` with several.
  **Close a file descriptor that you receive**, with `:dbus_fd.close/1`. One that you give stays yours.
- The process that calls waits for the reply, 5 seconds or the `timeout:` of the remote object. A handler that
  calls holds its object, and **an object that calls itself** waits for itself: call from a task.
- A service that may ask the user (polkit) does so only if the call allows it. Set
  `%{object | allow_interactive_authorization: true, timeout: 120_000}` for a call that a person waits on, with a
  timeout long enough for them to answer. Never by default.
- **Any client can answer a call to a well-known name.** If it matters, call the owner as `DBus.RemoteObject` says.
- `DBus.RemoteObject.subscribe/3`, with the name of a signal, returns `{:ok, ref}`. The process then receives
  `{:dbus_signal, ref, "Greeted", ["Ada"]}`. Add no match rule, and do not use `DBus.Connection.subscribe/1`.
- `DBus.RemoteObject.watch/2` does it for the properties: `{:dbus_properties, ref, %{"Greeting" => "Hey"}, names}`,
  with the `names` of those to read again. **Watch first, then read** with `DBus.RemoteObject.get_all/2`.
- Both end with the connection, with `{:DOWN, ref, :process, pid, reason}`. Subscribe in `init/1`, and stop on it. With
  `reconnect: true`, go on: call `DBus.watch/1` in `init/1`, and subscribe at each `{:dbus_up, ref, conn}` it sends.

```elixir
hello = DBus.RemoteObject.new(:session, "org.example.Hello", "/org/example/Hello")

{:ok, "Hi Ada"} = Hello.Interface.say_hello(hello, "Ada")

{:ok, "Hi"} = Hello.Interface.greeting(hello)
:ok = Hello.Interface.set_greeting(hello, "Hey")
{:ok, "Hey Ada"} = Hello.Interface.say_hello(hello, "Ada")

case Hello.Interface.say_hello(hello, "Ada") do
  {:ok, message} -> message
  {:error, %DBus.Error{name: "org.freedesktop.DBus.Error.ServiceUnknown"}} -> "Nobody is there"
  {:error, %DBus.Error{message: text}} -> "It refused: #{text}"
  {:error, :timeout} -> "It may still do it"
  {:error, reason} -> "It failed: #{inspect(reason)}"
end
```

## Not there

Say so rather than invent it: `ObjectManager`, objects added to a service once it runs, a contract read from XML.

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
```
