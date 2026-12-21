# ex_dbus

D-Bus for Elixir. An application declares an interface in one module,
implements it in another, and publishes it on a bus under a name: any D-Bus
client can then call it, whatever it is written in.

It stands on [erlang-dbus](https://github.com/jeanparpaillon/erlang-dbus), a
native implementation of the protocol: there is no binding to `libdbus`.

## Status

[Serving an object](#serving-an-object) works: its methods, properties and signals, and
the name of the service. A desktop can see it: the guide
[An icon in the tray](guides/tray-icon.md) serves an icon and its menu.
[Calling an object](#calling-an-object) of another program works too, from its contract, and
so does [receiving its signals](#receiving-its-signals).

It is not on Hex: the `ex_dbus` 0.1 found there is the previous API, which has
nothing in common with this one.

## Installation

It needs Elixir 1.18 or later, OTP 27 or later, and a C compiler.

```elixir
def deps do
  [
    {:ex_dbus, github: "jeanparpaillon/ex_dbus", branch: "main"}
  ]
end
```

For `mix format` to keep the declarations below without parentheses, add
`import_deps: [:ex_dbus]` to the `.formatter.exs` of the project.

## With a coding agent

The package has a file of rules for coding agents, `usage-rules.md`: what is easy to get
wrong, and that this is not the `ex_dbus` 0.1 that an agent may know.
[usage_rules](https://hexdocs.pm/usage_rules) puts it in the `AGENTS.md` of the project, or
in its `CLAUDE.md`. It is one more dependency:

```elixir
{:usage_rules, "~> 1.3", only: :dev, runtime: false}
```

and an entry in `project/0`, in `mix.exs`:

```elixir
usage_rules: [file: "AGENTS.md", usage_rules: [:ex_dbus]]
```

This shows what it is about to write, and asks. Run it again after an update of `ex_dbus`:

```sh
mix deps.get
mix usage_rules.sync
```

Where nobody can answer, as in a script, it needs `--yes`.

Without usage_rules, tell the agent to read `deps/ex_dbus/usage-rules.md`.

## Serving an object

It takes three modules. The **contract** is the interface: its properties, its
methods and its signals, with their types as D-Bus writes them.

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

The **server** implements it. It is a process that serves one object path, and
has a state, as a `GenServer` does. A handler gets the arguments as a list, and
returns the values of the reply as another. A property has a getter, and a setter
if it can be written. A signal is emitted from any callback.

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

The **service** lists the objects, each with its path, its server and the
argument of `init/1`, and the name they are published under.

```elixir
defmodule Hello.Service do
  use DBus.Service, name: "org.example.Hello"

  object "/org/example/Hello", Hello.Server, greeting: "Hi"
end
```

The service goes in the supervision tree of the application, after the bus:

```elixir
children = [
  {DBus, [:session]},
  {Hello.Service, bus: :session}
]

{:ok, _supervisor} = Supervisor.start_link(children, strategy: :one_for_one)
```

These four blocks are
[`examples/hello.exs`](https://github.com/jeanparpaillon/ex_dbus/blob/main/examples/hello.exs).
From a clone of this repository:

```sh
mix run --no-halt examples/hello.exs
```

In another terminal of the same session:

```sh
dbus-send --session --print-reply --dest=org.example.Hello \
  /org/example/Hello org.example.Hello.SayHello string:Ada
```

It prints the reply, which ends with `string "Hi Ada"`. The object describes itself
to a tool that asks, with nothing to add:

```sh
busctl --user introspect org.example.Hello /org/example/Hello
```

It lists `.SayHello`, `.Greeted`, and `.Greeting` with its value, under
`org.example.Hello`.
`busctl --user tree org.example.Hello` and D-Feet find the object by its name alone.

A client reads the property:

```sh
busctl --user get-property org.example.Hello /org/example/Hello org.example.Hello Greeting
```

It prints `s "Hi"`. A client changes it too, and the next call of `SayHello` replies
`"Hey Ada"`:

```sh
busctl --user set-property org.example.Hello /org/example/Hello org.example.Hello Greeting s Hey
```

The clients that listen are told of both, the greetings and the changes of the
property. Leave this running, then call `SayHello` and set `Greeting` again:

```sh
dbus-monitor --session "type='signal',path='/org/example/Hello'"
```

It prints the signal `Greeted` with `string "Ada"`, and `PropertiesChanged` with the
new value.

A handler that takes its time delays the calls to its object only. A server that
crashes is started again without the others. When the connection is lost, the
service stops, and its supervisor starts it again on the new one. See
`DBus.Service` for what can stop a service, or keep it from starting.

### Who answers what

A handler, a getter or a setter only sees a call that fits the contract. The others
are answered for it, and the object goes on serving.

| The call | The caller gets | Answered by |
|---|---|---|
| is to a name that nobody owns | `ServiceUnknown` | the bus |
| is to `org.freedesktop.DBus.Peer` (`Ping`, `GetMachineId`), on any path | its reply | the connection |
| is to a path that leads to no object | `UnknownObject` | `DBus` |
| is to a path above an object, such as `/org` | the names below it for `Introspect`, no property for `GetAll`, an error for the rest | `DBus` |
| is to `org.freedesktop.DBus.Introspectable` (`Introspect`) | the contracts of the object, as XML | the server |
| names an interface the object does not have | `UnknownInterface` | the server |
| names a method the interface does not have | `UnknownMethod` | the server |
| names no interface, and several of the object have the method | `UnknownMethod` | the server |
| has arguments of other types than the contract | `InvalidArgs` | the server |
| has a file descriptor that does not come with it | `InvalidArgs` | the server |
| reads or writes a property the interface does not have | `UnknownProperty` | the server |
| reads or writes a property without its interface, and several of the object have it | `UnknownProperty` | the server |
| reads a property that is `:write` | `AccessDenied` | the server |
| writes a property that is `:read` | `PropertyReadOnly` | the server |
| writes a property with a value of another type, even if it fits | `InvalidArgs` | the server |
| writes a property whose getter then fails, so that the change cannot be announced | the error of the getter, though the property is written | the handler |
| reads all the properties of an interface (`GetAll`) | those that can be read, but for the ones whose getter fails | the server, from its getters |
| fits the contract | what the handler, the getter or the setter answers | the handler |
| fits it, and the handler raises an exception | `Failed`, and the exception is logged | the server |
| fits it, and the handler returns values that do not | `Failed`, and the reason is logged | the server |

These errors are all named `org.freedesktop.DBus.Error.` and the name above.

### Errors

A handler refuses a call by returning an error, a name and a text, or by raising
a `DBus.Error`. The caller gets the same thing.

```elixir
def handle_method("SayHello", [""], _call, state) do
  {:error, "org.example.Hello.Error.NoName", "Say hello to whom?", state}
end

def handle_method("SayHello", [name], _call, _state) when byte_size(name) > 100 do
  raise DBus.Error.InvalidArgs, message: "This name is too long"
end
```

`use DBus.Error, name: "org.example.Hello.Error.NoName"` makes an exception
module of a name. An exception leaves the state of the server as it was before
the call.

### Answering later

A handler that cannot answer at once returns `{:noreply, state}`. Any process
that has the call answers it, with `DBus.Server.reply/2` or
`DBus.Server.reply_error/3`. Meanwhile the object takes other calls.

```elixir
def handle_method("SayHello", [name], call, state) do
  Task.start(fn -> DBus.Server.reply(call, [slow_greeting(name)]) end)
  {:noreply, state}
end
```

Nothing keeps track of these calls: if nobody answers, the caller waits for its
own timeout.

### File descriptors

An argument of type `h` is a file descriptor, which a handler is given and returns as any
other value. **It closes none**: the library closes those that it was given and those that it
returned, once the call is answered, also when the handler raises.

So a handler that goes on using one makes a copy, with `:dbus_fd.dup/1`, and closes the copy
when it is done. The descriptor of a socket is always to be copied, since the socket uses it:

```elixir
def handle_method("Open", [], _call, state) do
  {:ok, fd} = :socket.getopt(state.socket, {:otp, :fd})
  {:ok, copy} = :dbus_fd.dup(fd)
  {:reply, [copy], state}
end
```

`DBus.Server.reply/2` closes nothing: who calls it closes what it gave.

### Signals

`DBus.Server.emit/3` sends a signal of the contract to every client that has a match
rule for it, and to one connection with `destination:`. What does not fit the contract
is not sent: the result is then `{:error, reason}`, and `:ok = DBus.Server.emit(...)`
keeps it from going unseen.

A property that a client sets is announced by the server. `emits_changed:`, in the
contract, says what the clients get: the value (`true`, the default), the name alone
(`:invalidates`), or nothing (`false`). The application announces the changes that it
makes itself:

```elixir
def handle_info({:locale, greeting}, state) do
  :ok = DBus.Server.properties_changed(Hello.Interface, %{"Greeting" => greeting})
  {:noreply, %{state | greeting: greeting}}
end
```

Only the process of the object can do either. Another process sends it a message.

### The name

A service requests its name once its objects are served, and gives it back when it stops.
By default it does not start if another program has the name, and no program can take it
from the service. Options of `use DBus.Service`, or of the service when it starts, change
that:

| Option | |
|---|---|
| `name:` | the name, for one that is only known at start |
| `when_taken: :wait` | wait for the name, at the start and after it was lost. The default is `:stop` |
| `allow_replacement: true` | let another program take the name |
| `replace_existing: true` | take the name from its owner, if that one allows it |
| `notify:` | the process that is told, a pid or a registered name |

That process receives `{:dbus_name, name, event}`. The event is `:acquired`, `:queued` when
the service starts and has to wait, or `:lost` when another program took the name.

```elixir
children = [
  {DBus, [:session]},
  {Hello.Service, bus: :session, when_taken: :wait, notify: Hello.Status}
]
```

A service that stops because it lost its name is not started again. The application ends
with it, as for a program that a newer one replaces, if its supervisor is told so:

```elixir
children = [
  {DBus, [:session]},
  Supervisor.child_spec({Hello.Service, bus: :session, allow_replacement: true},
    significant: true
  )
]

Supervisor.start_link(children, strategy: :one_for_one, auto_shutdown: :any_significant)
```

A service may have no name: `use DBus.Service`, alone. Its clients call it by the unique name
of the connection, which the application gives them:

```elixir
DBus.Bus.unique_name(DBus.get_proxy(:session))
```

### Several applications in one VM

A bus is started once in a VM. A library, or an application of a release that has others, does
not know whether another one uses the same bus: it gives a name, which then goes wherever the
address does.

```elixir
children = [
  {DBus, [:session, [name: MyApp]]},
  {Hello.Service, bus: MyApp}
]
```

It has a connection to itself, and shares neither names, objects nor signals with the others.

### When the bus goes away

A connection that is lost is made again at once. If the bus is not back by then, `DBus` stops,
and the supervisor of the application may stop with it. With `reconnect: true`, `DBus` waits for
the bus, however long it is away:

```elixir
children = [
  {DBus, [:system, [reconnect: true]]},
  {Hello.Service, bus: :system}
]
```

The service waits too. It serves its objects under its name again on the next connection, with a
new state, and no supervisor sees a restart. The bus has to be there when the application starts.

### Testing a server

`DBus.Server.Testing.call/5` runs a handler with a given state, and needs no bus.
The call is checked against the contract as a real one is.

```elixir
test "greets" do
  assert {:reply, ["Hi Ada"], _state} =
           DBus.Server.Testing.call(Hello.Server, %{greeting: "Hi"}, "SayHello", ["Ada"])
end
```

`get/4` reads a property, and `set/5` writes one, under the same checks.

```elixir
test "has a greeting that a client can change" do
  assert {:ok, state} =
           DBus.Server.Testing.set(Hello.Server, %{greeting: "Hi"}, "Greeting", "Hey")

  assert {:reply, "Hey", _state} = DBus.Server.Testing.get(Hello.Server, state, "Greeting")
end
```

A signal that the server emits is a message to the process of the test.

```elixir
test "tells who was greeted" do
  DBus.Server.Testing.call(Hello.Server, %{greeting: "Hi"}, "SayHello", ["Ada"])
  assert_received {:dbus_signal, Hello.Interface, "Greeted", ["Ada"]}
end
```

## Calling an object

The contract is also what a client calls the object with: it has a function for each of its
methods and properties. The client needs the contract, and a connection to the bus
(`{DBus, [:session]}`) in its supervision tree. A **remote object** says where the object is:
the bus, the name of the service, and the path.

```elixir
hello = DBus.RemoteObject.new(:session, "org.example.Hello", "/org/example/Hello")

{:ok, "Hi Ada"} = Hello.Interface.say_hello(hello, "Ada")
```

A property that can be read has a function of its name, and one that can be written another
with `set_`:

```elixir
{:ok, "Hi"} = Hello.Interface.greeting(hello)
:ok = Hello.Interface.set_greeting(hello, "Hey")
{:ok, "Hey Ada"} = Hello.Interface.say_hello(hello, "Ada")
```

A remote object is a struct, and no process. It can be kept: it works again once a
connection that was lost is back. The call is made in the process that calls, which waits for
the reply. `DBus.Interface` says how the functions are named, and what they return.

### When a call fails

An error of the service, or of the bus, is a `DBus.Error` with its D-Bus name and its text.
The others say what happened to the call:

```elixir
case Hello.Interface.say_hello(hello, "Ada") do
  {:ok, message} -> message
  {:error, %DBus.Error{name: "org.freedesktop.DBus.Error.ServiceUnknown"}} -> "Nobody is there"
  {:error, %DBus.Error{message: text}} -> "It refused: #{text}"
  {:error, :timeout} -> "It may still do it"
  {:error, reason} -> "It failed: #{inspect(reason)}"
end
```

`DBus.RemoteObject` lists the reasons. A call waits 5 seconds for its reply, unless the remote
object has another `timeout`, as `%{hello | timeout: 30_000}`.

### Receiving its signals

A process subscribes to a signal of the contract, and watches its properties. It then receives
a message for each signal, and for each change. This one prints who is greeted, and keeps the
properties up to date:

```elixir
defmodule Hello.Watcher do
  use GenServer

  alias DBus.RemoteObject

  def start_link(hello), do: GenServer.start_link(__MODULE__, hello)

  @impl true
  def init(hello) do
    {:ok, greeted} = RemoteObject.subscribe(hello, Hello.Interface, "Greeted")
    {:ok, changes} = RemoteObject.watch(hello, Hello.Interface)
    {:ok, values} = RemoteObject.get_all(hello, Hello.Interface)
    {:ok, %{greeted: greeted, changes: changes, values: values}}
  end

  @impl true
  def handle_info({:dbus_signal, ref, "Greeted", [name]}, %{greeted: ref} = state) do
    IO.puts("#{name} was greeted")
    {:noreply, state}
  end

  def handle_info({:dbus_properties, ref, changed, _invalidated}, %{changes: ref} = state) do
    {:noreply, %{state | values: Map.merge(state.values, changed)}}
  end

  def handle_info({:DOWN, _ref, :process, _pid, reason}, state) do
    {:stop, {:connection_down, reason}, state}
  end
end
```

- **It watches, then reads.** The other way round, a change between the two would be lost.
- **`:DOWN` says that the connection is lost**, and the subscriptions with it. This process stops,
  and its supervisor starts it again: it subscribes and reads anew, on the next connection. If
  the bus was started with `reconnect: true`, let it go on instead, and subscribe and read when
  `DBus.watch/1` tells it of a connection.
- `invalidated` has the names of the properties that changed without their value. The service
  decides so in its contract, with `emits_changed: :invalidates`.
- Subscribing works before the service is there. Reading does not, and this process then does not
  start.

The process receives what that service sends, and no other program in its place. A subscription
ends with its process, or with `DBus.RemoteObject.unsubscribe/2`.

### A service written by others

Its contract is written from its documentation, or from what `busctl introspect` prints. It
needs no more than the members that are called. This one shows a notification on the desktop:

```elixir
defmodule Notifications.Interface do
  use DBus.Interface, name: "org.freedesktop.Notifications"

  method "Notify" do
    arg "app_name", "s", :in
    arg "replaces_id", "u", :in
    arg "app_icon", "s", :in
    arg "summary", "s", :in
    arg "body", "s", :in
    arg "actions", "as", :in
    arg "hints", "a{sv}", :in
    arg "expire_timeout", "i", :in
    arg "id", "u", :out
  end
end
```

The contract does not say what a variant (`v`) holds. A bare string there is sent as a string.
**The type of anything else is for the caller to state**: the urgency of a notification is a
byte, and a bare `1` would be sent as a `uint16`. A list or a map without its type is refused.

Bytes (`ay`) are received as a binary, and sent from a binary or a list. So in a variant that is
received, bytes look like a string.

```elixir
require DBus.Message

path = "/org/freedesktop/Notifications"
desktop = DBus.RemoteObject.new(:session, "org.freedesktop.Notifications", path)
urgency = DBus.Message.dbus_variant(type: :byte, value: 1)
hints = %{"category" => "transfer.complete", "urgency" => urgency}

{:ok, _id} =
  Notifications.Interface.notify(desktop, "my_app", 0, "", "Done", "42 files", [], hints, -1)
```

### A call that returns a file descriptor

**The program that calls closes what it receives**, with `:dbus_fd.close/1`. Nothing does it
otherwise, not even the end of the process. A file descriptor that is given to a call stays with
who gave it.

This one asks `systemd-logind`, on the system bus (`{DBus, [:system]}`), to wait a little before
the machine goes to sleep. The lock is held for as long as the descriptor is open:

```elixir
defmodule Login.Interface do
  use DBus.Interface, name: "org.freedesktop.login1.Manager"

  method "Inhibit" do
    arg "what", "s", :in
    arg "who", "s", :in
    arg "why", "s", :in
    arg "mode", "s", :in
    arg "lock", "h", :out
  end
end
```

```elixir
login = DBus.RemoteObject.new(:system, "org.freedesktop.login1", "/org/freedesktop/login1")

{:ok, lock} = Login.Interface.inhibit(login, "sleep", "my_app", "Saving the files", "delay")
```

```elixir
:ok = :dbus_fd.close(lock)
```

### The bus

The bus is an object too, and `DBus.Interfaces.Bus` is its contract:

```elixir
bus = DBus.RemoteObject.bus(:session)
{:ok, names} = DBus.Interfaces.Bus.list_names(bus)
```

## Not there yet

`ObjectManager`, objects added to a service once it runs, and a contract read from the
introspection of an object: they come later in
[the story](https://github.com/jeanparpaillon/ex_dbus/issues/1).

The design of the whole is in [the API design](https://github.com/jeanparpaillon/ex_dbus/blob/main/docs/api-design.md),
[the design of method calls](https://github.com/jeanparpaillon/ex_dbus/blob/main/docs/method-calls.md),
[that of introspection](https://github.com/jeanparpaillon/ex_dbus/blob/main/docs/introspection.md),
[that of properties](https://github.com/jeanparpaillon/ex_dbus/blob/main/docs/properties.md),
[that of signals](https://github.com/jeanparpaillon/ex_dbus/blob/main/docs/signals.md),
[that of file descriptors](https://github.com/jeanparpaillon/ex_dbus/blob/main/docs/file-descriptors.md),
[that of names](https://github.com/jeanparpaillon/ex_dbus/blob/main/docs/names.md),
[that of the client](https://github.com/jeanparpaillon/ex_dbus/blob/main/docs/client.md) and
[that of receiving signals](https://github.com/jeanparpaillon/ex_dbus/blob/main/docs/receiving-signals.md).

## Running the tests

```sh
dbus-run-session -- mix test
```

The tests that cross a bus are excluded, with a warning, when
`DBUS_SESSION_BUS_ADDRESS` is not set, and those that call `dbus-send` or `busctl`
when it is not installed. When `CI` is set, the run fails instead.

## Contributing

ex_dbus is worked on beside erlang-dbus, and files, numbers and closes its work
as erlang-dbus does: its
[CONTRIBUTING.md](https://github.com/jeanparpaillon/erlang-dbus/blob/master/CONTRIBUTING.md)
says how. The work is on the branch `dev`.

## License

Copyright (c) 2021 Mihai Potra

Licensed under the Apache License, Version 2.0 (the "License");
you may not use this file except in compliance with the License.
You may obtain a copy of the License at [http://www.apache.org/licenses/LICENSE-2.0](http://www.apache.org/licenses/LICENSE-2.0)

Unless required by applicable law or agreed to in writing, software
distributed under the License is distributed on an "AS IS" BASIS,
WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
See the License for the specific language governing permissions and
limitations under the License.