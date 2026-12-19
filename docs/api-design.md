# Server-side API design

Status: agreed design, not yet implemented. Decided on 2026-12-18.
Baseline: ex_dbus `next` at `8274f07`, erlang-dbus `next` at `beed842`.
Tracked as the story
[#1](https://github.com/jeanparpaillon/ex_dbus/issues/1),
whose features are cut by outcome and cite the feature numbers below.

This document describes how an application exposes objects on D-Bus with
ex_dbus. It replaces `DBus.Schema`, `DBus.Router` and the current
`DBus.Service`. There is no compatibility layer: the old modules are removed,
not deprecated.

## User story

> As an Elixir developer exposing an application on D-Bus, I want to declare an
> interface once, implement it in an ordinary supervised process, and state
> separately where it is published (bus, name, object paths), so that the same
> contract serves my server, my client proxies and introspection, and so that I
> never build messages or mutate schema trees by hand.

Persona: the Elixir developer exposing a service. The developer calling a
service through a proxy is served by the last milestone of the same story.

### Acceptance criteria

- The tray-icon example needs no router, no schema tree surgery and no
  hand-built reply message.
- `org.freedesktop.DBus.Properties` (`Get`, `Set`, `GetAll`) and
  `org.freedesktop.DBus.Introspectable` work on every exported object without
  the application declaring them.
- A handler returns values only. Their D-Bus types come from the contract.
- A slow handler on one object does not delay a call to another object.
- Failing to get the well-known name, and losing it later, are both visible to
  the application.

## Scope of the two repositories

| | erlang-dbus | ex_dbus |
|---|---|---|
| For | Developers writing a proxy: a process attached to a connection, which sends and receives D-Bus messages | Developers exposing or calling a service from Elixir |
| Provides | The protocol and its surface API: connection, authentication, wire format, message builders, delivery of a call to the process that serves its path, the error reply when nobody serves it, the bus proxy (names, match rules), and `org.freedesktop.DBus.Peer` | Elixir wrappers of that surface API, and the DSL built on it: contract, server, service, `Introspectable`, `Properties`, `ObjectManager`, typed proxies |
| Knows nothing of | What an interface contains: no contract, no introspection data, no property. Nor of ex_dbus or Elixir | Protocol mechanics: it marshals nothing, routes nothing and frames nothing by itself |

The rule that follows: **when the DSL needs a protocol mechanism that
erlang-dbus lacks, it is added to erlang-dbus first**, and ex_dbus wraps it.
Three such prerequisites are open in erlang-dbus's tracker:

| Issue | Provides | Needed by |
|---|---|---|
| [erlang-dbus#50](https://github.com/jeanparpaillon/erlang-dbus/issues/50) | A call delivered to the one process serving its path; `UnknownObject` and `UnknownMethod` replied otherwise | Every server feature |
| [erlang-dbus#49](https://github.com/jeanparpaillon/erlang-dbus/issues/49) | Building and emitting a signal | F2.5, F2.6, F3.7 |
| [erlang-dbus#51](https://github.com/jeanparpaillon/erlang-dbus/issues/51) | `Peer`, answered on any path. The issue also lists the three other standard interfaces, which are ex_dbus's: it is to be narrowed | Tools that probe a service (`busctl`, `d-feet`) |

Match rules (`dbus_bus:add_match/2`, `remove_match/2`) are in erlang-dbus since
`beed842`. ex_dbus still pins `98370cc`, which has none.

## Three layers

| Layer | Module | Holds | Does not hold |
|---|---|---|---|
| Contract | `DBus.Interface` | Interface name, methods, properties, signals, annotations | Object paths, handlers, state |
| Server | `DBus.Server` | Handlers and state for one exported object | Bus name, object path |
| Service | `DBus.Service` | Bus, well-known name, object tree | Handler code |

The **service** is what is on the bus. The **server** is the process that
answers. The **contract** sits under both, and under client proxies.

```elixir
# Contract: no paths, no handlers. Shared by servers and proxies.
defmodule Hello.Interface do
  use DBus.Interface, name: "org.example.Hello"

  method "SayHello" do
    arg "name", "s", :in
    arg "message", "s", :out
  end

  property "Greeting", "s", :readwrite, emits_changed: true

  signal "Greeted" do
    arg "name", "s"
  end
end

# Server: implementation and state. One process per exported object.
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

# Service: what is on the bus.
defmodule Hello.Service do
  use DBus.Service, name: "org.example.Hello"

  object "/org/example/Hello", Hello.Server, greeting: "Hi"
end

children = [
  {DBus, [:session]},
  {Hello.Service, bus: :session}
]
```

## Decisions

1. **Handler shape.** The base API is the generic `handle_method/4`, matching
   on the member name. Generated per-method callbacks (`say_hello/3`) come
   later, as macros that expand to `handle_method/4` clauses. See
   [stage 4](#stage-4--generated-callbacks).
2. **Process model.** One process per exported object. A server process
   therefore has exactly one object path, and its state is the object's state.
   The connection delivers each call to the server of its path, and the service
   dispatches nothing: it supervises the servers and owns the name. It never
   runs application code.
3. **Naming.** The contract module is `DBus.Interface`. `DBus.Schema`, `node`,
   `import from`, `callback`, `getter` and `setter` are removed.
4. **Standard interfaces.** `Introspectable`, `Properties` and
   `ObjectManager` need the contract and are implemented in ex_dbus. `Peer`
   needs none and is answered by erlang-dbus (erlang-dbus#51).
5. **Protocol mechanics first.** Routing a call to one object (erlang-dbus#50)
   and building signals (erlang-dbus#49) are erlang-dbus's. ex_dbus waits for
   them and wraps them; it does not keep a dispatcher or a builder of its own.
6. **Client side.** Typed proxies are the last milestone of this story, not a
   story of their own.
7. **`DBus.Message` is a wrapper.** It delegates to erlang-dbus's message
   builders and builds no message record by itself.

## Server callbacks

```elixir
@callback init(args :: term()) :: {:ok, state} | {:stop, reason :: term()}

@callback handle_method(member :: String.t(), args :: [term()], DBus.Call.t(), state) ::
            {:reply, values :: [term()], state}
            | {:noreply, state}
            | {:error, name :: String.t(), message :: String.t(), state}

@callback handle_get(property :: String.t(), DBus.Call.t(), state) ::
            {:reply, value :: term(), state}
            | {:error, name :: String.t(), message :: String.t(), state}

@callback handle_set(property :: String.t(), value :: term(), DBus.Call.t(), state) ::
            {:ok, state}
            | {:error, name :: String.t(), message :: String.t(), state}

@callback handle_info(msg :: term(), state) :: {:noreply, state} | {:stop, reason, state}
```

- `args` is always a list, one element per `:in` argument. `values` is always a
  list, one element per `:out` argument.
- `DBus.Call` carries the sender's unique name, the object path, the interface,
  the member and the raw message. When a server implements two interfaces that
  share a member name, `call.interface` tells them apart.
- `{:noreply, state}` defers the reply. `DBus.Server.reply(call, values)` and
  `DBus.Server.reply_error(call, name, message)` send it later, from any
  process.
- A raised `DBus.Error.*` exception becomes an error reply with its own name.
  Any other exception becomes `org.freedesktop.DBus.Error.Failed`.
- `DBus.Server.emit(interface, signal, args)` is called from the server process
  and emits from that object's path. The arguments are checked against the
  contract, and `{:error, reason}` says that nothing was sent
  ([signals](signals.md), §3.3).

## Features

Each stage is usable on its own. Stage 0 comes first because `next` has no
tests.

### Stage 0 — Test baseline

- **F0.1** Integration test harness running against a private `dbus-daemon`.
- **F0.2** A helper that dispatches a call to a server module without a bus.

### Stage 1 — Contract (`DBus.Interface`)

- **F1.1** Interface modules declaring `method`, `property`, `signal` and
  `annotation`, with no handlers and no paths.
- **F1.2** Introspection XML generated from the contract.
- **F1.3** Contract loaded from an introspection XML file
  (`use DBus.Interface, xml: "priv/org.kde.StatusNotifierItem.xml"`).
- **F1.4** Property change policy declared in the contract:
  `emits_changed: true | :invalidates | :const | false`, published as the
  `org.freedesktop.DBus.Property.EmitsChangedSignal` annotation.
- **F1.5** Contracts for the standard interfaces and for `org.freedesktop.DBus`
  shipped as `DBus.Interface` modules.

### Stage 2 — Server (`DBus.Server`)

- **F2.1** The behaviour above, one process per exported object.
- **F2.2** Incoming calls validated against the contract before the handler
  runs: unknown member, wrong signature and access violations are answered by
  the library.
- **F2.3** Reply bodies typed from the contract. Handlers never state types.
- **F2.4** `DBus.Call`, deferred replies, and the error mapping described
  above.
- **F2.5** Signal emission validated against the contract.
- **F2.6** `PropertiesChanged` emitted automatically after a successful `Set`,
  according to the property's policy, plus
  `DBus.Server.properties_changed(interface, values)`, with the new value of each
  property, for changes that start inside the application
  ([signals](signals.md), §3.4).
- **F2.7** Compile-time warning when a method or property of a declared
  interface has no matching handler clause.

### Stage 3 — Service (`DBus.Service`)

- **F3.1** Declarative `object path, server, args`. The service supervises its
  servers, and the connection delivers each call to the server of its path.
- **F3.2** `Introspectable` and `Properties` served by ex_dbus for every
  exported object. `GetAll` calls `handle_get/3` once per readable property, and
  leaves out those whose getter fails and, when no interface is named, a name that
  several contracts have.
  `Peer` is erlang-dbus's (erlang-dbus#51).
- **F3.3** Name ownership. Objects are exported first and the name is requested
  last. `RequestName` flags are options, and `when_taken:` is the policy (`:stop` or
  `:wait`). An `in_queue` reply is reported as such, not as success. The process of
  `notify:` is told, by a message, when the name comes or goes. The service releases its
  name when it stops ([names](names.md)).
- **F3.4** The name is optional, for services reached by their unique name, and may be
  given at start ([names](names.md), §3.1 and §3.5).
- **F3.5** Runtime `DBus.Service.export/4` returning a reference, and
  `unexport/2`.
- **F3.6** Subtree servers: a `subtree: true` option on `object` and on
  `export/4`, for one server answering for a path and everything below it.
  It wraps the `subtree` option of `dbus_connection:export/3`
  ([serving objects](https://github.com/jeanparpaillon/erlang-dbus/blob/next/docs/serving-objects.md)).
  This replaces `DBus.Router`. The subtree at `/` is not available: `DBus` holds
  it, to answer `Introspect` on the paths above the objects of every service of
  the connection ([introspection](introspection.md), §3.5).
- **F3.7** `ObjectManager` as an opt-in on a path, with `InterfacesAdded` and
  `InterfacesRemoved` emitted on export and unexport.

### Stage 4 — Generated callbacks

- **F4.1** `DBus.Interface` generates a behaviour from the contract: one
  callback per method (`say_hello(name, call, state)`), and one getter and
  setter per property.
- **F4.2** `use DBus.Server, interfaces: [...], callbacks: :generated` adds
  those behaviours and generates the `handle_method/4`, `handle_get/3` and
  `handle_set/4` clauses that call them. The generic callbacks stay available
  and are what the generated code is built on.
- **F4.3** Missing implementations are reported by the compiler's behaviour
  check, which supersedes F2.7 for servers using this mode.

Naming rule for F4.1 (CamelCase member to snake_case function, and how
collisions between interfaces are resolved) is still to be specified.

### Stage 5 — Client reuse

- **F5.1** A typed proxy generated from the same `DBus.Interface`.
- **F5.2** Signal subscription through the proxy, including the match rule.
- **F5.3** `DBus.Interfaces.Properties` split into contract (F1.5), server
  implementation (F3.2) and proxy. The RPC-forwarding code currently in that
  module becomes the proxy.

### Stage 6 — Migration

- **F6.1** Tray-icon example ported to the three layers.
- **F6.2** `DBus.Schema`, `DBus.Router`, `DBus.DOM.*` handler slots,
  `replace_interface` and the `{:call, pid, atom}` handle removed.
- **F6.3** Guides and module documentation for the three layers.

## Motivation: state of `next`

- `DBus.Schema` mixes the interface contract, the object paths and handler
  captures in one compile-time tree.
- `DBus.Service` is a behaviour, the name owner, the schema holder, the object
  registry and the process every handler runs in.
- Three handler mechanisms coexist: the schema `callback`, the `Router`
  protocol with `:skip`, and `register_object(path, pid)`, which forwards the
  raw message and leaves the reply to the receiving process.
- Server-side properties do not work. `getter`, `setter` and
  `Router.get_property/set_property` have no caller, and
  `DBus.Interfaces.Properties` forwards `Get` and `Set` by RPC to a
  `destination` the service context never sets.
- There is no signal emission from a service, no `PropertiesChanged`, no
  `ObjectManager` and no `NameLost` handling.
- Handlers return `{:ok, [:string], ["Hello"]}`, repeating types the contract
  already declares, and receive their arguments bare or as a tuple depending on
  arity.

Probed on a private session bus with `dbus-send`, on the baseline above:

- A method call with a schema callback is answered.
- **Any error reply takes the service off the bus.** The bus closes the
  connection when ex_dbus sends one (unknown path, unknown method, `Peer.Ping`),
  the caller gets `NoReply`, and after the connection restarts the well-known
  name is not requested again.
- `Introspect` answers `<node/>`: none of the interfaces of the object.

## Prior art

Surveyed on 2026-12-18 from upstream documentation and source.

| Library | Relevant design | Taken from it |
|---|---|---|
| dasbus (Python) | `InterfaceTemplate(implementation)`: a D-Bus-facing class delegating to a plain object | Contract separate from implementation |
| QtDBus | Adaptor attached to a QObject; `registerObject`, then `registerService` | Several interfaces on one implementation |
| sd-bus | vtable plus `userdata`; fallback vtable, node enumerator and object manager as separate opt-ins | F3.6 and F3.7 as independent opt-ins |
| GDBus | `g_bus_own_name` with bus-acquired, name-acquired and name-lost callbacks; arguments validated before the handler | F2.2, F3.3 |
| zbus (Rust) | Builder requests the name after `serve_at`; `emits_changed_signal` policy; proxy from the same interface | F1.4, F3.3, F5.1 |
| python-sdbus | The same class is server and client proxy; automatic `PropertiesChanged` | F2.6, F5.1 |
| grpc-elixir | `GRPC.Service`, `GRPC.Server, service:`, `GRPC.Stub`, `GRPC.Endpoint` | Layering and naming; F4 |
| rebus (Elixir, 0.4.0) | `Interface.new!` data, `use Rebus.Object` GenServer behaviour, `Service.export` returning a reference; no client proxy | Callback shapes in F2.1 |

Three points recur across them. Contract, implementation and placement are
separate, and the object path is never part of the contract. Objects are
exported before the name is requested. The property change policy is declared
in the contract and applied automatically on `Set`.
