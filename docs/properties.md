# Properties: an object is read and written

**Feature:** [#4](https://github.com/jeanparpaillon/ex_dbus/issues/4),
part of the story [#1](https://github.com/jeanparpaillon/ex_dbus/issues/1)
**Repositories:** ex_dbus, and one task in erlang-dbus
([plan](https://github.com/jeanparpaillon/erlang-dbus/blob/next/docs/plans/properties.md))
**State:** agreed on 2026-12-19. Tasks 8.11 to 8.13 of §9 are implemented: all of §3.
Baseline: ex_dbus `next` at `869a69f`, erlang-dbus `next` at `6dd85b1`

This is the design of F1.4, of the properties of F1.1 and F2.1, and of the
`Properties` half of F3.2 in [the API design](api-design.md). It builds on
[method calls](method-calls.md) and [introspection](introspection.md). §7 says
where it departs from them and from the issue.

## 1. Goal

```elixir
defmodule Hello.Interface do
  use DBus.Interface, name: "org.example.Hello"

  property "Greeting", "s", :readwrite

  method "SayHello" do
    arg "name", "s", :in
    arg "message", "s", :out
  end
end

defmodule Hello.Server do
  use DBus.Server, interfaces: [Hello.Interface]

  # init/1 and handle_method/4 as before

  @impl true
  def handle_get("Greeting", _call, state), do: {:reply, state.greeting, state}

  @impl true
  def handle_set("Greeting", value, _call, state), do: {:ok, %{state | greeting: value}}
end
```

```text
$ busctl --user get-property org.example.Hello /org/example/Hello org.example.Hello Greeting
s "Hi"
$ busctl --user set-property org.example.Hello /org/example/Hello org.example.Hello Greeting s Hey
$ busctl --user introspect org.example.Hello /org/example/Hello
NAME                                TYPE      SIGNATURE RESULT/VALUE FLAGS
org.example.Hello                   interface -         -            -
.SayHello                           method    s         s            -
.Greeting                           property  s         "Hey"        emits-change writable
...
```

- Every served object answers `Get`, `Set` and `GetAll` of
  `org.freedesktop.DBus.Properties`. The application declares the properties and
  writes the getter and the setter, and nothing else.
- A handler sees only a property that exists, with the declared access and, for
  `Set`, a value of the declared type.

Out of scope, each with its owner:

| What | Where |
|---|---|
| The `PropertiesChanged` signal, in the XML and on the bus, and `DBus.Server.properties_changed` | [#5](https://github.com/jeanparpaillon/ex_dbus/issues/5). The policy it follows is declared here |
| Reading the properties of another program | [#8](https://github.com/jeanparpaillon/ex_dbus/issues/8) |
| One getter and one setter per property, a warning for a missing clause | F4.1 and F2.7, *Later* in the story |

## 2. Today

- A contract declares methods only. `Get` on a served object is answered
  `UnknownInterface`, and the XML does not list `Properties`.
- A contract named `org.freedesktop.DBus.Properties` is accepted from an
  application, which can then serve properties by hand.
- **The type of the value in a `Set` is lost before it reaches ex_dbus.** A
  received variant is decoded to its bare value. Probed at the baseline, with
  a `Set` marshalled and read back: an `int32` 5 and a `uint32` 5 are both `5`, and
  a string and an object path are both `"/a"`. The signature of the message says
  `ssv` in all cases. So a value of the wrong type cannot be told from a right one.

## 3. Design

### 3.1 The contract

```elixir
property "Greeting", "s", :readwrite
property "Version", "s", :read, emits_changed: :const

property "Volume", "d", :readwrite, emits_changed: :invalidates do
  annotation "org.freedesktop.DBus.Deprecated", "true"
end
```

- The access is `:read`, `:write` or `:readwrite`: the three of "Introspection
  Data Format".
- `emits_changed:` is what a client is told when the value changes (F1.4):

  | Value | Means | Annotation in the XML |
  |---|---|---|
  | `true`, the default | the new value is sent | none: it is the default of the specification |
  | `:invalidates` | the name is sent, without the value | `invalidates` |
  | `:const` | it never changes as long as the object lives | `const` |
  | `false` | nothing is sent | `false` |

- `%DBus.Interface{}` gains `properties:`, a list of `%DBus.Interface.Property{}`
  in the order declared, with the name, the type as written (`type`) and parsed
  (`dbus_type`), the access, the policy (`emits_changed`, `false` for a `:write` one)
  and the annotations. `DBus.Interface.fetch_property/2` is to a property
  what `fetch_method/2` is to a method.
- A property and a method may have one name: D-Bus never confuses the two.

A `CompileError` at the line of the declaration, besides those that a method has (a
type that is not one complete type, a name declared twice):

- another access, or another policy;
- **`:const` on a property that can be written**, as in sd-bus: it would promise
  clients that a value they can change does not change;
- **`emits_changed:` on a `:write` property.** Its value cannot be read, so it is
  never announced, and the XML says `false`;
- **the annotation `org.freedesktop.DBus.Property.EmitsChangedSignal` written by
  hand**, on a property or on the interface. It would say something else than what the
  library does. The text names `emits_changed:`;
- **a type with an `h`.** A reply of a handler carries no descriptor, so a getter
  has no way to give one.

`.formatter.exs` exports `property` with 3, 4 and 5 arguments.

### 3.2 The XML

```xml
<property name="Volume" type="d" access="readwrite">
  <annotation name="org.freedesktop.DBus.Property.EmitsChangedSignal" value="invalidates"/>
  <annotation name="org.freedesktop.DBus.Deprecated" value="true"/>
</property>
```

- The properties of an interface come after its methods. The annotation of the policy
  is the first of a property.
- `DBus.Interfaces.Properties` is the contract of `Get`, `Set` and `GetAll`. It is
  listed on every object, with properties or without, between `Introspectable` and
  `Peer`, and above the objects too: it is answered there.
- **Its signal is not in the XML before #5.** "Whether the `PropertiesChanged` signal
  is supported can be determined by calling `Introspect`", and until then it is not.
- An application can no longer declare a contract of that name
  (`{:reserved_interface, name}`), as for the two others.

### 3.3 The callbacks

```elixir
@callback handle_get(property :: String.t(), DBus.Call.t(), state) ::
            {:reply, value :: term(), state}
            | {:error, name :: String.t(), message :: String.t(), state}

@callback handle_set(property :: String.t(), value :: term(), DBus.Call.t(), state) ::
            {:ok, state}
            | {:error, name :: String.t(), message :: String.t(), state}
```

- **`call.interface` is the interface of the property**, not
  `org.freedesktop.DBus.Properties`: with two contracts that share a name, it tells
  which is meant, as it does for a method. `call.member` is `Get`, `Set` or `GetAll`,
  and `call.sender` is who asks, for an access that depends on it.
- The value of `handle_get/3` is the bare value. The library wraps it in a variant of
  the declared type. That of `handle_set/4` is bare too, and already of that type. What a
  property of type `v` is given has its own type in `DBus.Message.typed_args/1`.
- An exception is what it is in `handle_method/4`: a `DBus.Error` is the reply, any
  other is logged and answered `Failed`, and the state is that of before the call.
- **There is no `{:noreply, state}`.** `GetAll` joins the values of several getters in
  one reply, which none of them could send later. A value that takes time is kept in
  the state. It can be added to `Set` alone later without breaking anything.
- Both are optional callbacks. **A server whose contracts need one that the module
  does not have does not start**: `{:missing_callback, {module, :handle_get, 3}}`.
  Otherwise the first client to read would find out.

### 3.4 `Get` and `Set`

The checks, in this order. The first that fails is the reply, and no handler runs.

| The call | The caller gets |
|---|---|
| has arguments of other types than `ss` or `ssv` | `InvalidArgs`, as for any method |
| names an interface the object does not have | `UnknownInterface` |
| names a property the interface does not have | `UnknownProperty` |
| names one of the standard interfaces | `UnknownProperty`: they have none |
| names no interface (`""`), and one contract has the property | as if it named it |
| names no interface, and several have the property | `UnknownProperty`, with a text that lists them |
| is a `Get` of a `:write` property | `AccessDenied` |
| is a `Set` of a `:read` property | `PropertyReadOnly` |
| is a `Set` with a value of another type | `InvalidArgs`, with both types in the text |
| passes | what the handler answers |

- **The types are compared exactly.** An `int32` is refused for a `u`, even if the
  value fits, as in sd-bus, GDBus, dbus-fast and rebus. The type comes from
  `dbus_message:get_typed_args/1`, which erlang-dbus adds for it
  ([serving objects](https://github.com/jeanparpaillon/erlang-dbus/blob/next/docs/serving-objects.md),
  §2.8). A property of type `v` takes a variant in the variant, as D-Bus has it.
- **With no interface named, nothing is picked by accident**, as for a method. The
  specification leaves both choices: an arbitrary rule or an error.
- `AccessDenied` is for the specification's "appropriate access control error". It has
  no name for a property that nobody can read.
- The descriptors of a call are closed, since no property has any.

### 3.5 `GetAll`

It calls `handle_get/3` once for each readable property, in the order of the contract,
each getter having the state the one before returned.

| The interface named | The reply |
|---|---|
| a contract of the object | its readable properties |
| a standard interface, or a contract without properties | empty |
| none (`""`) | those of all the contracts |
| any other | `UnknownInterface` |

- **`GetAll` gives what `Get` would answer, and leaves the rest out.** That is one rule
  for three cases: a `:write` property; with no interface named, a name that several
  contracts have; and a getter that returns an error or raises.
- The last one is the specification's for a property "not accessible to the caller":
  it is "silently omitted". It is taken for any error, as GDBus does, because **one
  getter that fails would otherwise hide the whole object**: `busctl introspect` calls
  `GetAll` for each interface, and gives up with no output when one call fails. An
  exception is still logged.
- A value that does not fit the declared type is a bug that the library sees only when
  it writes the reply. The whole `GetAll` is then `Failed` and logged, as for a method.

### 3.6 Where it runs

- `DBus.Server.Dispatch` looks a call up in the contracts of the application, then in
  `Introspectable`, then in `Properties`. So a call that names no interface still goes
  first to a method `Get` of the application.
- It finds the property and makes the checks of §3.4 where it makes those of a method,
  then runs the handler the same way. `DBus.Tree`, which has no contract, gets its
  answers from there with no rule of its own: `GetAll` is empty, `Get` and `Set` are
  refused.
- Everything runs in the process of the object. `GetAll` takes the time of all its
  getters, and delays the calls to that object only.
- Replies go through `DBus.Server.Reply`, so a call that asks for no reply gets none,
  and its `Set` is done all the same.

### 3.7 Testing without a bus

```elixir
assert {:reply, "Hi", _state} = DBus.Server.Testing.get(Hello.Server, state, "Greeting")
assert {:ok, %{greeting: "Hey"}} = DBus.Server.Testing.set(Hello.Server, state, "Greeting", "Hey")
assert {:reply, %{"Greeting" => "Hi"}, _state} = DBus.Server.Testing.get_all(Hello.Server, state)
```

They take the options of `call/5`, but for `:signature`, which only `set/5` has: the
arguments of the two others are always strings. The interface is `""` by default, and the
`:signature` of `set/5` is that of the contract: another one is how to see a value refused.
Values are bare, where `call/5` with `"GetAll"` gives the variants of the reply.

## 4. Checked against the model

1. **Repository and layer.** Properties need a contract, so all of it is ex_dbus's:
   contract and server. The type written in a received variant is the wire's, so
   reading it is erlang-dbus's. It learns nothing of properties.
2. **Specification.** "org.freedesktop.DBus.Properties" and "Introspection Data
   Format". **The error names are not in it**, whatever the issue says:
   `UnknownProperty`, `PropertyReadOnly`, `UnknownInterface` and `InvalidArgs` are
   those of libdbus (`dbus-protocol.h`).
3. **Public API.** New: `property/3,4,5`, `DBus.Interface.Property`,
   `DBus.Interface.fetch_property/2`, `DBus.Interfaces.Properties`, `handle_get/3`,
   `handle_set/4`, `DBus.Server.Testing.get/4`, `set/5` and `get_all/3`,
   `DBus.Message.typed_args/1`. Changed: a contract named
   `org.freedesktop.DBus.Properties`, and one with a hand-written
   `EmitsChangedSignal`, are refused. Nothing is removed. In erlang-dbus, one export is
   added.
4. **Processes and delivery.** No new process. A getter blocks its own object.
5. **Wire.** `Get` is a variant of the declared type, `GetAll` an `a{sv}`. No
   descriptor.
6. **The chain.** 7.9 is pushed on erlang-dbus `next`, and 8.13 takes it with
   `mix deps.update dbus`. The contract and the reads need nothing new.
7. **Failure.** §3.3 to §3.5. A lost connection, a call with no reply expected and an
   exception are those of a method. Two clients that write at once are served in turn.
8. **Tests and docs.** §6.

## 5. Prior art

Read on 2026-12-19 in the current sources of sd-bus (`bus-objects.c`, `busctl.c`),
GDBus (`gio/gdbusconnection.c`), zbus (`fdo/properties.rs`), dbus-fast
(`message_bus.py`, `service.py`) and rebus 0.4.0.

| Question | What they do | Taken |
|---|---|---|
| `Set` with another type | `InvalidArgs` in sd-bus, GDBus and rebus, `InvalidSignature` in dbus-fast; all four compare the signatures exactly | `InvalidArgs`, exactly |
| Unknown property | `UnknownProperty`, but `InvalidArgs` in GDBus | `UnknownProperty` |
| `Set` on a read-only one | `PropertyReadOnly` in sd-bus, dbus-fast and rebus; `InvalidArgs` in GDBus | `PropertyReadOnly` |
| `Get` on a write-only one | `InvalidArgs` in GDBus and rebus, `UnknownProperty` in dbus-fast; sd-bus has none | `AccessDenied`, closer to the specification |
| A getter fails in `GetAll` | The call fails in sd-bus, dbus-fast and rebus; the property is left out in GDBus | Left out |
| `GetAll` with no interface | All of them in sd-bus; refused by GDBus and dbus-fast | All of them |
| `GetAll` on a standard interface | Empty in sd-bus and dbus-fast | Empty |
| `:const` and writable | Refused by sd-bus | Refused |
| A missing getter or setter | `NotSupported` at each call in rebus | Refused at the start |
| Descriptors | Not carried by the property callbacks of rebus; carried by dbus-fast | Refused in the contract |

## 6. Tests and checks

| Test file | Shows |
|---|---|
| `test/dbus/interface_test.exs` | the properties in the struct; each refusal of §3.1 is a compile error |
| `test/dbus/introspection_test.exs` | the XML, parsed, says what the contract says, with each policy |
| `test/dbus/server_dispatch_test.exs` | each row of §3.4 and §3.5, without a bus; the state from one getter to the next; `Testing.get`, `set` and `get_all` |
| `test/dbus/server_test.exs` | a reserved contract, or a missing callback, does not start |
| `test/dbus/properties_test.exs` | on a bus: below |

On a bus, in `properties_test.exs`:

- **`dbus-send` reads a property with `Get`, and all of them with `GetAll`** (tag
  `:dbus_send`);
- **`Set` changes a read-write property, which the next `Get` shows, and is refused
  with `PropertyReadOnly` on a read-only one**;
- **an unknown property is `UnknownProperty`**;
- a `Set` with an `i` for a `u` is `InvalidArgs`, and the value is as it was;
- a getter that raises fails its `Get`, and `GetAll` gives the others;
- `busctl introspect` shows the value and the flags of each property, also with a
  getter that raises (tag `:busctl`);
- above an object, `GetAll` is empty.

The three in bold are the *Done when* of #4.

Every task passes `mix compile --warnings-as-errors`, `mix format --check-formatted`,
`dbus-run-session -- mix test`, `mix credo --strict`, `mix dialyzer` and
`mix docs --warnings-as-errors`.

Documentation: `Greeting` in `examples/hello.exs` and in the README, with
`busctl get-property` and `set-property`; the rows of §3.4 in "Who answers what"; the
row on properties out of "Not there yet", where the one on signals says that a change is
not announced. `DBus.Interface`, `DBus.Server` and `DBus.Server.Testing` say the rest.

## 7. Departures

1. **The issue takes the error names for the specification's.** They are libdbus's
   (§4, item 2). The names are the same.
2. **`GetAll` with no interface leaves out a name that several contracts have**, where
   the issue says "all interfaces of the object". A dict has one value per key.
3. **`Get`, `Set` and `GetAll` are answered above the objects too**, where
   [introspection](introspection.md), §3.5, lists two standard interfaces.

## 8. Decided on review

The questions this plan left open, as answered on 2026-12-19.

1. **The type of a received variant comes from a new function of erlang-dbus** (7.9),
   so that the check is exact. Not taken: testing whether the value *could* be written
   with the declared type, by which an `i` passes for a `u`, and an object path for a
   string.
2. **A getter that fails is left out of `GetAll`** (§3.5). Not taken: failing the call,
   which shows the error to the caller, and has one broken property hide the whole
   object from `busctl`.
3. **The policy is published before it is followed.** From #4 to #5, the XML says by
   default that changes are announced, and they are not: "the client may unconditionally
   cache the values". Nothing is released between the two, and the README says it.
4. **A server that lacks a callback its contracts need does not start** (§3.3). Not
   taken: starting, and answering `NotSupported`.

## 9. Tasks

Workstream `8 — ex_dbus: server API`, and one task of erlang-dbus's workstream 7.

| Task | Outcome | Requires |
|---|---|---|
| 7.9 (erlang-dbus) | `dbus_message:get_typed_args/1` gives the arguments of a message with the type of each variant ([serving objects](https://github.com/jeanparpaillon/erlang-dbus/blob/next/docs/serving-objects.md), §2.8) | none |
| 8.11 | A contract declares its properties, and its XML lists them: `property`, `DBus.Interface.Property`, the policy, the refusals (§3.1, §3.2 but for the standard interface) | none |
| 8.12 | A client reads the properties of an object: `handle_get/3`, `Get` and `GetAll`, `DBus.Interfaces.Properties` reserved and listed, the missing callback, `Testing.get/4` and `get_all/3` (§3.2 to §3.7). `Set` is refused, with `NotSupported`, until 8.13 | 8.11 |
| 8.13 | A client writes them, with the type checked: the pin, `DBus.Message.typed_args/1`, `handle_set/4`, `Set`, `Testing.set/5` (§3.3, §3.4, §3.7) | 7.9, 8.12 |
| 8.14 | The README and the example show a property, and `busctl` reads and writes it; #4 is closed (§6) | 8.13 |

7.9 and 8.11 can be done at the same time, and 7.9 and 8.12 too.
