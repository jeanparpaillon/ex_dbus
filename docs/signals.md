# Signals: a server tells its clients what happened

**Feature:** [#5](https://github.com/jeanparpaillon/ex_dbus/issues/5),
part of the story [#1](https://github.com/jeanparpaillon/ex_dbus/issues/1)
**Repositories:** ex_dbus, and one task in erlang-dbus
**State:** agreed on 2026-12-19. §8 has the decisions.
Baseline: ex_dbus `next` at `5cdd665`, erlang-dbus `next` at `d102b1a`

This is the design of F2.5 and F2.6, and of the signals of F1.1, in
[the API design](api-design.md). It builds on [method calls](method-calls.md),
[introspection](introspection.md) and [properties](properties.md). §7 says where it
departs from them.

## 1. Goal

```elixir
defmodule Hello.Interface do
  use DBus.Interface, name: "org.example.Hello"

  property "Greeting", "s", :readwrite

  signal "Greeted" do
    arg "name", "s"
  end

  method "SayHello" do
    arg "name", "s", :in
    arg "message", "s", :out
  end
end

defmodule Hello.Server do
  use DBus.Server, interfaces: [Hello.Interface]

  # init/1, handle_get/3 and handle_set/4 as before

  @impl true
  def handle_method("SayHello", [name], _call, state) do
    :ok = DBus.Server.emit(Hello.Interface, "Greeted", [name])
    {:reply, ["#{state.greeting} #{name}"], state}
  end

  # A change that starts inside the application.
  @impl true
  def handle_info({:locale, greeting}, state) do
    :ok = DBus.Server.properties_changed(Hello.Interface, %{"Greeting" => greeting})
    {:noreply, %{state | greeting: greeting}}
  end
end
```

- A server emits the signals that its contracts declare, and no other.
- After a `Set`, the clients are told of the change with nothing to write. For any
  other change, the application gives the new values. The contract says what is sent.

Out of scope, each with its owner:

| What | Where |
|---|---|
| Receiving the signals of another program | [#9](https://github.com/jeanparpaillon/ex_dbus/issues/9), built since ([receiving signals](receiving-signals.md)) |
| `InterfacesAdded` and `InterfacesRemoved` | F3.7, *Later* in the story |
| Refusing what is invalid in a message that is received, and sizes over the limits | [erlang-dbus#83](https://github.com/jeanparpaillon/erlang-dbus/issues/83) |

## 2. Today

- erlang-dbus builds a signal: `dbus_signal:build/4,5`
  ([erlang-dbus#49](https://github.com/jeanparpaillon/erlang-dbus/issues/49)). The
  commit that `mix.lock` pins has it already.
- Probed at the baseline: a `PropertiesChanged` built by hand and sent from inside
  `handle_set/4` reaches a second connection that has a match rule, before the reply to
  the `Set`.
- **The bus closes the connection for a signal it finds invalid**, and the objects and the
  name go with it. `dbus_connection:send/2` answers `{:ok, serial}`. Probed, one
  connection for each:

  | The signal has | What happens |
  |---|---|
  | arguments of other types, too few of them, or too many | refused, nothing is sent |
  | a name with a space or a dash, or an interface with one element | the connection is closed |
  | a destination that is not a bus name | the connection is closed |
  | a string that is not UTF-8 or holds a NUL, or an object path that is none | the connection is closed |
  | a destination that nobody owns | nothing |

  The first row is done. This feature takes the second and the third. The fourth is not
  about signals: a method that returned such a string closed the connection too. It is
  erlang-dbus's, which refuses both on sending since 6.19
  ([wire format](https://github.com/jeanparpaillon/erlang-dbus/blob/master/docs/wire-format.md),
  §3.5).

## 3. Design

### 3.1 The contract

```elixir
signal "Cleared"

signal "Moved" do
  annotation "org.freedesktop.DBus.Deprecated", "true"
  arg "x", "i"
  arg "y", "i"
end
```

- `%DBus.Interface{}` gains `signals:`, a list of `%DBus.Interface.Signal{}` in the order
  declared: the name, the arguments (`args`, of `DBus.Interface.Arg`), their signature
  written (`signature`) and parsed (`types`), and the annotations.
  `DBus.Interface.fetch_signal/2` is to a signal what `fetch_method/2` is to a method.
- **`arg/2` is the argument of a signal, and `arg/3` that of a method.** A signal only goes
  out, so its arguments have no direction.
- A signal can have the name of a method or of a property.

A `CompileError` at the line of the declaration, besides those that a method has:

- `arg/3` in a signal, or `arg/2` in a method. The text says which to write;
- **a name that is not a valid member name**, and a signal in a contract whose interface
  name is not valid ("Valid Names"). The name of a property stays unchecked, and that of a
  method was until 11.1 ([client](client.md), §3.5). That of a signal is sent, and costs the connection (§2);
- **a type with an `h`**, as for a property: everyone that the signal reaches would have a
  descriptor to close, wanted or not.

`.formatter.exs` exports `signal` with 1 and 2 arguments, and `arg` with 2.

### 3.2 The XML

```xml
<signal name="Moved">
  <arg name="x" type="i"/>
  <arg name="y" type="i"/>
  <annotation name="org.freedesktop.DBus.Deprecated" value="true"/>
</signal>
```

- The signals of an interface come after its methods, and before its properties.
- `DBus.Interfaces.Properties` declares `PropertiesChanged`, in the task that sends it:
  "Whether the `PropertiesChanged` signal is supported can be determined by calling
  `Introspect`".

### 3.3 `emit`

```elixir
@spec emit(interface :: module(), signal :: String.t(), args :: [term()],
        destination: String.t()) :: :ok | {:error, reason :: term()}
```

- It is called **from a callback of the server**, and emits from the path of the object, in
  the types of the contract. The process knows its path and its connection, so neither is
  an argument. `init/1` is too early: the object is not there yet.
- Without `destination:` it is a broadcast. With it, only that connection gets the signal,
  and needs no match rule. `call.sender` is the usual one.
- **It is sent at once**, so before the reply of the handler that emits it. If the
  handler raises afterwards, its state is lost and the signal is not.
- **What does not fit the contract is an error, and nothing is sent.**

  | `{:error, reason}` | When |
  |---|---|
  | `{:unknown_interface, module}` | the contract is not one of the server |
  | `{:unknown_signal, name}` | the contract does not declare it |
  | `{:marshal, reason}` | the arguments do not fit, as for `reply/2` |
  | `{:invalid_destination, name}` | it is not the name of a connection. `nil` is refused too: what was meant for one client would go to all |
  | `:not_serving` | another process, or `init/1` |
  | any other | the connection has ended, and the server is about to stop |

- The documentation writes `:ok = DBus.Server.emit(...)`. An error is then that of the
  handler: logged, with `Failed` for the caller.
- A task started by a handler sends a message to the server, whose `handle_info/2` emits.

`DBus.Message.signal/4` wraps the builder:
`signal(path, interface, member, signature: "s", args: ["Ada"], destination: name)`.

### 3.4 `PropertiesChanged`

Sent for the property of a `Set` that the setter accepted, and for those that the
application gives to `DBus.Server.properties_changed(interface, values)`, where `values` is
a map of names and new values.

| `emits_changed:` | After a `Set` | Given by the application |
|---|---|---|
| `true` | the name and the value | the same |
| `:invalidates` | the name, in the invalidated list | the same |
| `false`, `:write` properties included | nothing | nothing: the contract decides, and can change without the server |
| `:const` | cannot be written | `{:error, {:constant_property, name}}` |

**After a `Set`:**

- The signal goes before the reply. A client that has the reply of its `Set` may still receive
  the signal a moment later ([receiving signals](receiving-signals.md), §3.4).
- **The value is the getter's, and not the one that was `Set`.** A setter may round it or
  bound it, and the clients should have what `Get` gives. The getter has the state that the
  setter returned, and the call of the `Set`: `call.member` is `"Set"`. Its value goes to
  every client, whoever `call.sender` is.
- **If the getter fails, its error is the reply to the `Set`**, and nothing is announced. The
  property is written all the same, and the state is the one the setter returned. A value of
  the getter that does not fit the contract is logged, and the reply is `Failed`.
- The getter does not run for a property that is `:invalidates` or `false`.

**For a change that starts in the application**, `properties_changed/2`:

- is called from a callback and sends at once, as `emit`, with the same errors, and
  `{:unknown_property, name}`;
- sends one signal for all the properties of the map, and none if one of them is refused;
- sends nothing, and returns `:ok`, when none of them has anything to say;
- does not run `handle_get/3`. That the value is the one `Get` gives is the application's to
  see to.

A `Set` of the value that is already there is announced. Nothing is compared: equal terms of
Elixir say little of a value the application computes.

### 3.5 Where it runs

- Everything runs in the process of the object. A slow getter of a property that is `true`
  delays the reply to a `Set`, and no other object.
- `DBus.Server.Emitter` keeps the path, the connection and the module in the dictionary of
  the process. The alternative is a handle in the arguments of each callback, which
  `handle_info/2` does not have.
- `DBus.Server.Dispatch` looks signals and properties up in the contracts, as it does for the
  calls, and runs the getter of a `Set`.
- `DBus.Tree` has no property, and announces nothing.

### 3.6 Testing without a bus

```elixir
DBus.Server.Testing.call(Hello.Server, state, "SayHello", ["Ada"])
assert_received {:dbus_signal, Hello.Interface, "Greeted", ["Ada"]}

DBus.Server.Testing.set(Hello.Server, state, "Greeting", "Hey")

assert_received {:dbus_signal, DBus.Interfaces.Properties, "PropertiesChanged",
                 ["org.example.Hello", %{"Greeting" => "Hey"}, []]}

assert {:noreply, _state} = DBus.Server.Testing.info(Hello.Server, state, {:locale, "Salut"})
```

- The signals go to the process that runs the test, with bare values, after the checks that
  a server makes.
- A signal with a destination has it as a fifth element.
- `info/3` is new: it runs `handle_info/2` as a server does. Called directly, the callback
  gets `{:error, :not_serving}` from `emit`, since no object is there.

## 4. Checked against the model

1. **Repository and layer.** A signal checked against a contract, and the policy of a
   property, are ex_dbus's: contract and server. The message is built by erlang-dbus.
2. **Specification.** "Signal Emission": `PATH`, `INTERFACE` and `MEMBER` are required, and
   there is no reply. "org.freedesktop.DBus.Properties" for `PropertiesChanged`
   (`sa{sv}as`), "Introspection Data Format" for the policy, "Valid Names".
3. **Public API.** New: `signal/1,2`, `arg/2`, `DBus.Interface.Signal`,
   `DBus.Interface.fetch_signal/2`, `DBus.Server.emit/3,4`,
   `DBus.Server.properties_changed/2`, `DBus.Message.signal/4`,
   `DBus.Server.Testing.info/3`. Changed: `handle_get/3` also runs for a `Set`, whose reply
   may be its error. Nothing is removed.
4. **Processes and delivery.** No new process. `DBus.Connection.send/2` is a call to the
   connection, which answers once the message is written: signals and replies of one object
   leave in the order they are sent.
5. **Wire.** The types of the contract, and `sa{sv}as`. No descriptor.
6. **The chain.** 6.19 is pushed on erlang-dbus `next`, and 8.16 takes it with
   `mix deps.update dbus`. The contract needs nothing new.
7. **Failure.** §3.3 and §3.4. A `Set` that asks for no reply is announced. An object that
   crashes and comes back announces nothing: its new state may differ from what the clients
   kept, as with any restart.
8. **Tests and docs.** §6.

## 5. Prior art

Read on 2026-12-19 in the current sources of sd-bus (`bus-objects.c`), GDBus
(`gdbusconnection.c`, `gdbus-codegen`), zbus (`zbus_macros/src/iface.rs`), dbus-fast
(`service.py`) and python-sdbus (`dbus_proxy_async_property.py`).

| Question | What they do | Taken |
|---|---|---|
| Announced after a `Set` | By the library in zbus and python-sdbus; by the application in sd-bus and dbus-fast; when a property of the object is assigned in `gdbus-codegen` | By the library |
| Before or after the reply | Before, in zbus and python-sdbus | Before |
| The value sent | The getter's in sd-bus and zbus; the one that was set in python-sdbus; given by the application in dbus-fast | The getter's |
| The getter fails | The call that emits fails in sd-bus; the `Set` fails in zbus, though it is done | The `Set` fails |
| A change that starts inside | The application gives the names in sd-bus, the names and the values in dbus-fast, and calls one function per property in zbus | The names and the values |
| A property whose policy is to say nothing | `-EDOM` in sd-bus; no such function in zbus | Nothing is sent |
| The same value again | Announced in sd-bus and zbus; compared, and left out, in `gdbus-codegen` | Announced |
| Several changes | One signal for the names given in sd-bus; gathered until idle in `gdbus-codegen` | One signal for the values given |
| Names of a signal | Checked when it is emitted in GDBus | When the contract compiles |

## 6. Tests and checks

| Test file | Shows |
|---|---|
| `test/dbus/interface_test.exs` | the signals in the struct; each refusal of §3.1 is a compile error |
| `test/dbus/introspection_test.exs` | the XML, parsed, says what the contract says |
| `test/dbus/message_test.exs` | `signal/4`, marshalled and read back |
| `test/dbus/server_dispatch_test.exs` | each error of §3.3 and each row of §3.4, without a bus; the state from a getter; the failures; `Testing.info/3` |
| `test/dbus/signals_test.exs` | on a bus: below |

On a bus, in `signals_test.exs`, where the client has a match rule:

- **the client receives a signal, from the path of the object, with its arguments**;
- **a `Set` on a property that is `true` is followed by `PropertiesChanged` with the
  value**, received before the reply;
- **a property that is `:invalidates` is in the invalidated list, and one that is `false`
  gives nothing**: it is set first, and the first signal received is that of the next one;
- **a signal that is not declared, or with the wrong arguments, is refused**: the first signal
  received is one emitted after it;
- a signal with a destination reaches that connection without a rule, and does not reach
  another that has one;
- a change that starts in `handle_info/2` is announced with the new value;
- a getter that raises fails the `Set`, which is not announced;
- a reply with a string that is not UTF-8 is `Failed`, and the connection goes on;
- `busctl introspect` lists the signal, and `PropertiesChanged` (tag `:busctl`).

Those in bold are the *Done when* of #5. Its last line, that CI runs them under
`dbus-run-session`, is the rule of every test tagged `:bus`.

Every task passes `mix compile --warnings-as-errors`, `mix format --check-formatted`,
`dbus-run-session -- mix test`, `mix credo --strict`, `mix dialyzer` and
`mix docs --warnings-as-errors`.

Documentation: `Greeted` in `examples/hello.exs` and in the README, with `dbus-monitor` to
see it and the announcement of `Greeting`; the row on signals out of "Not there yet", and the
paragraph under it that says a change is announced to nobody. `DBus.Interface`,
`DBus.Server`, `DBus.Call`, `DBus.Interfaces.Properties` and `DBus.Server.Testing` say the
rest.

## 7. Departures

1. **`properties_changed/2` takes the values**, where F2.6 says the names. F2.6 is reworded.
2. **The names of a signal and of its interface are checked**, where
   [method calls](method-calls.md), §3.3, leaves names unchecked, for a reason that does not
   hold for a name that is sent.

## 8. Decided on review

The questions this plan left open, as answered on 2026-12-19.

1. **`emit` returns `{:error, reason}`** for what does not fit the contract (§3.3). Not taken:
   raising an `ArgumentError`.
2. **`properties_changed/2` takes names and values, and sends at once** (§3.4). Not taken: names
   alone, whose values the server reads once the callback has returned.
3. **A getter that fails after a `Set` gives its error to the caller** (§3.4), as in zbus. Not
   taken: announcing the property in the invalidated list, with the `Set` succeeding.
4. **A string that is not UTF-8 and an object path that is none are refused by erlang-dbus**
   (6.19), before 8.16. Not taken: leaving them to
   [erlang-dbus#83](https://github.com/jeanparpaillon/erlang-dbus/issues/83).

## 9. Tasks

Workstream `8 — ex_dbus: server API`, and one task of erlang-dbus's workstream 6.

| Task | Outcome | Requires |
|---|---|---|
| 6.19 (erlang-dbus) | `send/2` refuses a string or an object path that the bus would refuse, and the connection goes on (§2) | none |
| 8.15 | A contract declares its signals, and its XML lists them: `signal`, `arg/2`, `DBus.Interface.Signal`, the refusals (§3.1, §3.2 but for `PropertiesChanged`) | none |
| 8.16 | A server emits the signals of its contracts, and a second connection receives them: the pin, `DBus.Message.signal/4`, `emit/3,4`, the signals in `Testing`, `Testing.info/3` (§3.3, §3.5, §3.6) | 6.19, 8.15 |
| 8.17 | The clients are told when a property changes: after a `Set`, and with `properties_changed/2`; `PropertiesChanged` in the XML (§3.2, §3.4) | 8.16 |
| 8.18 | The README and the example show a signal and a change of property; #5 is closed (§6) | 8.17 |

6.19 and 8.15 can be done at the same time.
