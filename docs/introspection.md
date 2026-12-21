# Introspection: a served object describes itself

**Feature:** [#3](https://github.com/jeanparpaillon/ex_dbus/issues/3),
part of the story [#1](https://github.com/jeanparpaillon/ex_dbus/issues/1)
**Repositories:** ex_dbus, and one task in erlang-dbus
**State:** agreed on 2026-12-18, and implemented. Baseline: ex_dbus `next` at `dc0b73d`, erlang-dbus `next`
at `6e249a1`

This is the design of F1.2, of the annotations of F1.1, of a part of F1.5, and
of the `Introspectable` half of F3.2 in [the API design](api-design.md). It
builds on [method calls](method-calls.md), and §7 says where it departs from
both.

## 1. Goal

With `examples/hello.exs` running, and nothing added to it:

```text
$ busctl --user tree org.example.Hello
└─ /org
  └─ /org/example
    └─ /org/example/Hello

$ busctl --user introspect org.example.Hello /org/example/Hello
NAME                                TYPE      SIGNATURE RESULT/VALUE FLAGS
org.example.Hello                   interface -         -            -
.SayHello                           method    s         s            -
org.freedesktop.DBus.Introspectable interface -         -            -
.Introspect                         method    -         s            -
org.freedesktop.DBus.Peer           interface -         -            -
...
```

- Every object that a `DBus.Server` serves answers `Introspect` from its
  contracts. The application declares nothing and handles nothing.
- Every path above an object answers it too, so that a tool walks down from
  `/`.
- A contract can be written out as an XML file, for a tool that generates
  bindings.

Out of scope, each with its owner:

| What | Where |
|---|---|
| `property` and `org.freedesktop.DBus.Properties` in the XML | [#4](https://github.com/jeanparpaillon/ex_dbus/issues/4), with the declaration |
| `signal` in the XML | [#5](https://github.com/jeanparpaillon/ex_dbus/issues/5), with the declaration |
| A contract read from an XML file (F1.3), `ObjectManager` (F3.7), servers of a subtree (F3.6) | *Later* in the story |

A contract could only declare methods then. #4 and #5 each added their element to
the writer of §3.2 in the task that adds their macro: the writer is complete at
every step for what a contract can say, and #3 does not wait for them.

## 2. Today

- A served object answers `Introspect` with `UnknownInterface`, and any path
  above it with `UnknownObject`. `busctl tree` and `busctl introspect` fail.
- A server knows its own path, and nothing of the others. The service knows the
  paths it declares, and not those of another service on the same connection.
  Only the connection, which is erlang-dbus's, knows them all.
- `Peer` is answered by the connection, on any path.

## 3. Design

### 3.1 Annotations in the contract

```elixir
method "SayHi" do
  annotation "org.freedesktop.DBus.Deprecated", "true"
  arg "name", "s", :in
end
```

- `annotation/2` is about the method it is written in, or about the interface
  outside of any. Name and value are strings.
- `%DBus.Interface{}` and `%DBus.Interface.Method{}` gain `annotations:`, a list
  of `{name, value}` in the order written.
- One name twice on the same element is a `CompileError` at its line, like the
  other refusals of a contract.
- An annotation has no effect on the library. `NoReply`, for one, does not stop
  a method from being answered.
- `arg/3` takes none. The specification allows it, and the annotations in use
  on arguments (those of Qt) are written on the method.
- `.formatter.exs` exports `annotation: 2`.

### 3.2 The XML

`DBus.Introspection` (internal, pure) writes the document of a node, from a list
of contracts and the names of its children.

- The format is that of the specification, "Introspection Data Format": the
  DOCTYPE, then a root `<node>` **without a name**, which is optional there.
- The interfaces are in the order of `interfaces:`, then the standard ones. The
  methods are in the order they are declared, each argument with its name, type
  and direction. The annotations of an interface come before its methods, and those
  of a method after its arguments. Children come last, sorted.
- A child is an empty `<node name="example"/>` with **one path element**, never
  the description of the child: the format allows either, and a tool then asks
  the child.
- **Every attribute value is escaped** (`&`, `<`, `>`, `"`, and the line breaks and
  tabs, which a parser would read as spaces). The names of
  properties are not checked against "Valid Names", nor is that of an interface with
  nothing else. Checked with `busctl` and `gdbus`: an interface named `not a name` and
  a method named `Say-Hello`, which no longer compiles, are shown as they are, and hide
  nothing of the others.
- No dependency is added: the writer is string building, and the tests parse
  with `:xmerl`, which is OTP's.

`DBus.Interface.to_xml(module)` is public, and returns the same document for one
contract alone, with no standard interface: the file that `gdbus-codegen` or
`qdbusxml2cpp` takes.

### 3.3 The contracts of the standard interfaces

`DBus.Interfaces.Introspectable` and `DBus.Interfaces.Peer` are `DBus.Interface`
modules like those of an application (F1.5). So is `DBus.Interfaces.Properties`, which
#4 adds ([properties](properties.md)).

They are listed on every object, since they are answered there.

**An application does not declare them.** A server whose `interfaces:` has a
contract named like one of them does not start, with the reason
`{:reserved_interface, name}`. `Peer` would never reach it, and two answers to
`Introspect` would be one too many. `Properties` is reserved with #4.

### 3.4 A served object answers

`DBus.Server.Dispatch` looks a call up in the contracts of the application, then
in `Introspectable`, then in `Properties` since #4.

| The call | Answer |
|---|---|
| names `Introspectable` and `Introspect` | the XML of §3.2 |
| names `Introspectable` and another member | `UnknownMethod` |
| names no interface, member `Introspect`, and no contract of the application has it | the XML |
| names no interface, and one contract of the application has an `Introspect` | its handler, as today |
| has arguments | `InvalidArgs` |

The application comes first when no interface is named, so that this feature
changes the answer to no call that was handled before.

- **The children are asked of the connection, at each call**, with
  `DBus.Connection.children/2`: the next element of every path exported below
  this one, whoever exported it. It is the new `dbus_connection:children/2`
  ([serving objects](https://github.com/jeanparpaillon/erlang-dbus/blob/master/docs/serving-objects.md),
  §2.7). So the answer is right with two services on one connection, for a
  server started without a service, and after an object has gone.
- It is a local call to the connection process, not a D-Bus call. The connection
  never waits for a server, so it cannot deadlock. If the connection ends
  meanwhile, nothing is answered and the server stops by its monitor, as for
  any reply.
- **The object's own process answers.** An object held in a slow handler answers
  `Introspect` after it, like any call; the other objects and the paths above
  are not delayed.
- `DBus.Server.Testing.call(module, state, "Introspect", [])` returns
  `{:reply, [xml], state}`, with no child.

### 3.5 The paths above the objects answer

`/`, `/org` and `/org/example` belong to no server, and to no service: two
services of one application, such as a tray icon and a media player, share them
on the one connection that `DBus` opens for an address. The connection gives a
subtree to one process. So the process that answers there is **one per
connection, and not one per service**.

`DBus.Tree` (internal) is that process. It holds the subtree at `/`, which the
connection uses only for a path that nothing else exports:

| The path of the call | Answer |
|---|---|
| has exported paths below it | as an object with no contract of its own: `Introspect` gives its children and the standard interfaces; `GetAll` of `Properties`, since #4, gives none; anything else is refused |
| has none | `UnknownObject`, with the text the connection gives, from the same `:dbus_error.unknown_object/1` |

- The rule for the first row is `DBus.Server.Dispatch` with no contract, not a
  second one. Descriptors that come with a call are closed, as a server does.
- **A connection that serves nothing answers as it does today**: `UnknownObject`
  everywhere, `/` included.
- **`DBus.start_link/2` starts it**, as the last child of the supervisor that
  `:dbus.start_link/2` returns. That supervisor is `rest_for_one`, so the process
  is started again with each new connection, after it. When `DBus.start_link/2`
  returns, `/` is held. **It is not started with `monitor: true`**
  ([#57](https://github.com/jeanparpaillon/ex_dbus/issues/57)): a connection that
  watches the bus refuses every export, and has no object to walk down to.
- It is given the registered name of the connection, read once from its pid, and
  not the pid: the name outlives a restart. It cannot ask `DBus.get_conn/1`,
  which calls the supervisor that is starting it.
- It does not monitor the connection: its supervisor stops it.
- It runs no code of the application.

**The root subtree is then taken.**
`DBus.Connection.export(conn, "/", [:subtree])` gets
`{:error, {:already_exported, pid}}` on a connection that `DBus` started. An
object at `/` itself is not concerned, nor is a subtree at any other path: the
connection takes the most specific export. The `@doc` of `export/3` says so.

Probed on a private bus with a throwaway script: a process started this way
makes `busctl tree`, `busctl introspect` and `gdbus introspect --recurse` work
from `/`, comes back after the connection is killed, and `DBus.stop/1` still
stops everything.

## 4. Checked against the model

1. **Repository and layer.** XML, contracts and the answers are ex_dbus's: they
   need a contract, or belong to an interface that does. Which paths are
   exported is the connection's knowledge, so listing them is erlang-dbus's. It
   learns nothing of interfaces.
2. **Specification.** "org.freedesktop.DBus.Introspectable": an object *may*
   implement it, and describes itself and the objects below it. "Introspection
   Data Format": the root may omit its name, child names are relative, an empty
   child must be introspected in turn.
3. **Public API.** New: `annotation/2`, `DBus.Interface.to_xml/1`,
   `DBus.Interfaces.Introspectable`, `DBus.Interfaces.Peer`,
   `DBus.Connection.children/2`, and one export in erlang-dbus, which breaks
   nothing. Changed: `DBus.start_link/2` starts a third process; a contract
   named `org.freedesktop.DBus.Introspectable` or `.Peer` no longer starts.
4. **Processes and delivery.** One process is added per connection. Introspecting
   an object runs in its server, anything above in `DBus.Tree`.
5. **Wire.** One string. It is far from the limit of a message, and no variant or
   descriptor is involved.
6. **The chain.** `children/2` is pushed on erlang-dbus `next`, then ex_dbus takes
   it with `mix deps.update dbus` in the task that first calls it (8.9).
7. **Failure.** A call flagged `NO_REPLY_EXPECTED` gets nothing, every answer
   going through `DBus.Connection.reply/3`. An object that crashes leaves the
   list of its parent until it is back. A lost connection: §3.5.
8. **Tests and docs.** §6.

## 5. Prior art

Read on 2026-12-18 in the current sources of GDBus (`gio/gdbusconnection.c`),
libdbus (`dbus-object-tree.c`), sd-bus (`bus-objects.c`, `bus-introspect.c`),
zbus (`object_server/node.rs`), dbus-fast (`message_bus.py`) and rebus 0.4.0.

| Question | What they do | Taken |
|---|---|---|
| Who answers | The library, in all six | The library |
| Paths above an object | Answered in all six, by what holds every object of the connection | One process per connection |
| Where the children come from | The connection's table of exports: `g_dbus_connection_list_registered`, `_dbus_object_tree_list_registered` | `children/2` of the connection |
| What a child is | Its next path element, empty, in GDBus, libdbus, sd-bus, dbus-fast and rebus; the whole tree, nested, in zbus | The next element, empty |
| Standard interfaces above an object | None in GDBus, libdbus and dbus-fast; all in sd-bus and zbus; `Introspectable` in rebus | Those that are answered: `Introspectable` and `Peer` |
| Another call above an object | `UnknownInterface` in rebus | The same |
| The application declares `Introspectable` itself | Its own replaces the default in the XML of GDBus; refused by rebus | Refused |

## 6. Tests and checks

| Test file | Shows |
|---|---|
| `test/dbus/interface_test.exs` | annotations in the struct; each refusal is a compile error |
| `test/dbus/introspection_test.exs` | the XML, parsed with `:xmerl`, says what the contract says: names, types, directions, annotations, order, children; a name with `&`, `<` and `"` comes back whole |
| `test/dbus/server_dispatch_test.exs` | each row of §3.4, without a bus |
| `test/dbus/introspect_test.exs` | on a bus: below |

On a bus, in `introspect_test.exs`:

- **the XML of a served object is parsed and compared with its contract**;
- **walking down from `/`, one `Introspect` per node, reaches the object**, and
  each node on the way lists its children and the standard interfaces;
- two services on one connection are both under `/`, and one still is once the
  other has stopped;
- an object with another one below it lists it as its child;
- a path above an object refuses another call, and a path that leads nowhere is
  `UnknownObject`; so is `/` when nothing is served;
- after the connection is lost, walking down from `/` works again;
- with an object held in its handler, its parent and its neighbour answer;
- **`busctl --user introspect` lists the method of the contract**, and
  `busctl --user tree` the path. The test is tagged `:busctl`, under the rule of
  `:dbus_send`: excluded with a warning without the program, a failure when `CI`
  is set.

The three in bold are the *Done when* of #3.

Every task passes `mix compile --warnings-as-errors`,
`mix format --check-formatted`, `dbus-run-session -- mix test`,
`mix credo --strict`, `mix dialyzer` and `mix docs --warnings-as-errors`.

Documentation: the README loses its row on introspection under "Not there yet",
gains `busctl introspect` after the `dbus-send` command, and says in "Who answers
what" that the library answers `Introspect`. `DBus.Server`, `DBus.Interface` and
`DBus` say it in their module documentation.

## 7. Departures

1. **The service does not answer above its objects.** F3.6 says that it does, by
   a subtree. Two services on one connection would both want `/`. F3.6 is
   reworded in task 8.10.
2. **`DBus` is no longer only a wrapper** ([method calls](method-calls.md),
   §3.1): it adds one process to the two of erlang-dbus.
3. **The *Done when* of #3 speaks of properties and signals**, which no contract
   can declare yet. It is met for methods here, and #4 and #5 each take the line
   for their own.

## 8. Decided on review

The questions this plan left open, as answered on 2026-12-18.

1. **One process per connection, started by `DBus`, answers above the
   objects** (§3.5), at the cost of the root subtree for an application. Not
   taken: each service, which fails with two of them on one connection; and the
   connection itself, in erlang-dbus, which needs no process, and puts
   introspection data where the scope of the two repositories says there is
   none.
2. **The children come from a new function of erlang-dbus** (§3.4), and not from
   a list that ex_dbus would keep beside the connection's.
3. **`Introspectable` and `Peer` cannot be declared by an application** (§3.3).
4. **#3 closes on methods alone** (§7, item 3). #4 and #5 each add their element
   to the XML, and the line of `busctl introspect` that shows it.

## 9. Tasks

Workstream `8 — ex_dbus: server API`, and one task of erlang-dbus's
workstream 7.

| Task | Outcome | Requires |
|---|---|---|
| 7.8 (erlang-dbus) | `dbus_connection:children/2` lists what is exported below a path ([serving objects](https://github.com/jeanparpaillon/erlang-dbus/blob/master/docs/serving-objects.md), §2.7) | none |
| 8.8 | A contract is written as introspection XML: `annotation/2`, `DBus.Introspection`, `DBus.Interface.to_xml/1`, the two standard contracts (§3.1 to §3.3) | none |
| 8.9 | A served object answers `Introspect`: the pin, `DBus.Connection.children/2`, the lookup, the reserved names (§3.3, §3.4) | 7.8, 8.8 |
| 8.10 | A tool walks from `/` down to every object: `DBus.Tree` (§3.5), the `busctl` tests, the README, F3.6 reworded; #3 is closed | 8.9 |

7.8 and 8.8 can be done at the same time.
