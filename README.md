# ex_dbus

D-Bus for Elixir. An application declares an interface in one module,
implements it in another, and publishes it on a bus under a name: any D-Bus
client can then call it, whatever it is written in.

It stands on [erlang-dbus](https://github.com/jeanparpaillon/erlang-dbus), a
native implementation of the protocol: there is no binding to `libdbus`.

## Status

This is a rewrite in progress. Serving methods and properties works, and is what
this page shows. The [last section on serving](#not-there-yet) says what is missing.

It is not on Hex: the `ex_dbus` 0.1 found there is the previous API, which has
nothing in common with this one.

## Installation

It needs Elixir 1.18 or later, OTP 27 or later, and a C compiler.

```elixir
def deps do
  [
    {:ex_dbus, github: "jeanparpaillon/ex_dbus", branch: "next"}
  ]
end
```

For `mix format` to keep the declarations below without parentheses, add
`import_deps: [:ex_dbus]` to the `.formatter.exs` of the project.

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
[`examples/hello.exs`](https://github.com/jeanparpaillon/ex_dbus/blob/next/examples/hello.exs).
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

### Not there yet

| What | Issue |
|---|---|
| Calling the service of another program through its contract | [#8](https://github.com/jeanparpaillon/ex_dbus/issues/8) |
| Receiving the signals of another program | [#9](https://github.com/jeanparpaillon/ex_dbus/issues/9) |

The design is in [the API design](https://github.com/jeanparpaillon/ex_dbus/blob/next/docs/api-design.md),
[the design of method calls](https://github.com/jeanparpaillon/ex_dbus/blob/next/docs/method-calls.md),
[that of introspection](https://github.com/jeanparpaillon/ex_dbus/blob/next/docs/introspection.md),
[that of properties](https://github.com/jeanparpaillon/ex_dbus/blob/next/docs/properties.md),
[that of signals](https://github.com/jeanparpaillon/ex_dbus/blob/next/docs/signals.md) and
[that of names](https://github.com/jeanparpaillon/ex_dbus/blob/next/docs/names.md).

## Running the tests

```sh
dbus-run-session -- mix test
```

The tests that cross a bus are excluded, with a warning, when
`DBUS_SESSION_BUS_ADDRESS` is not set, and those that call `dbus-send` or `busctl`
when it is not installed. When `CI` is set, the run fails instead.

## Tray icons

`examples/dbus_tray_icon` is written for the previous API. It is not compiled,
and does not work, until it is ported ([#7](https://github.com/jeanparpaillon/ex_dbus/issues/7)).

To enable StatusNotifierItem and DBusMenu on Ubuntu:

1. `sudo apt install libappindicator3-1`
2. `sudo apt install gnome-shell-extension-appindicator`
3. restart the session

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