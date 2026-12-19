# Method calls: a contract, a server, a service

**Feature:** [#2](https://github.com/jeanparpaillon/ex_dbus/issues/2),
part of the story [#1](https://github.com/jeanparpaillon/ex_dbus/issues/1)
**Repositories:** ex_dbus, and one task in erlang-dbus
**State:** agreed on 2026-12-18, and implemented. Baseline, which §2
describes: ex_dbus `next` at `1afc9a7`, erlang-dbus `next` at `f91b1dc`

This is the design of the first server feature of
[the API design](api-design.md): an interface declared once, implemented in a
server process, and published under a path and a name, so that any D-Bus
client gets a reply or an error. It covers F0.1, F0.2, F1.1 (methods only),
F2.1 to F2.4 and F3.1 of that document, and says in §7 where it departs from
it.

## 1. Goal

```elixir
defmodule Hello.Interface do
  use DBus.Interface, name: "org.example.Hello"

  method "SayHello" do
    arg "name", "s", :in
    arg "message", "s", :out
  end
end

defmodule Hello.Server do
  use DBus.Server, interfaces: [Hello.Interface]

  @impl true
  def init(opts), do: {:ok, %{greeting: Keyword.get(opts, :greeting, "Hello")}}

  @impl true
  def handle_method("SayHello", [name], _call, state) do
    {:reply, ["#{state.greeting} #{name}"], state}
  end
end

defmodule Hello.Service do
  use DBus.Service, name: "org.example.Hello"

  object "/org/example/Hello", Hello.Server, greeting: "Hi"
end

children = [
  {DBus, [:session]},
  {Hello.Service, bus: :session}
]
```

It is `examples/hello.exs`, and the README shows it. With that running:

- `dbus-send`, `busctl` or `gdbus` calling `SayHello` gets its reply;
- a call to an unknown path, interface or member, or with the wrong
  arguments, gets the matching error, and the next call is still answered;
- a handler that raises yields `org.freedesktop.DBus.Error.Failed`, and the
  object goes on serving;
- a slow handler on one object does not delay a call to another object.

Out of scope, each with its owner:

| What | Where |
|---|---|
| `property`, `handle_get/3`, `handle_set/4`, `org.freedesktop.DBus.Properties` | [#4](https://github.com/jeanparpaillon/ex_dbus/issues/4) |
| `org.freedesktop.DBus.Introspectable`, annotations, the paths above an object | [#3](https://github.com/jeanparpaillon/ex_dbus/issues/3) |
| `signal`, `DBus.Server.emit/3` | [#5](https://github.com/jeanparpaillon/ex_dbus/issues/5), on [erlang-dbus#49](https://github.com/jeanparpaillon/erlang-dbus/issues/49) |
| `RequestName` flags, `NameLost`, releasing the name, a service without a name | [#6](https://github.com/jeanparpaillon/ex_dbus/issues/6) |
| `org.freedesktop.DBus.Peer` | The connection answers it, on any path: [erlang-dbus#51](https://github.com/jeanparpaillon/erlang-dbus/issues/51) |
| The tray-icon example on this API | [#7](https://github.com/jeanparpaillon/ex_dbus/issues/7) |
| Objects added at run time, subtrees, `ObjectManager`, generated callbacks | *Later* in the story |

A served object answers `Introspect` since #3, and so do the paths above it. The
design is in [introspection](introspection.md).

## 2. Today

- ex_dbus pins erlang-dbus at `98370cc`. Since then, erlang-dbus delivers a
  method call to the one process that exported its path, and to nobody else
  ([serving objects](https://github.com/jeanparpaillon/erlang-dbus/blob/next/docs/serving-objects.md)).
  ex_dbus still compiles against `f91b1dc`, and serves nothing: `DBus.Bus`
  republishes calls by destination name to a `DBus.Service` that subscribed,
  and no call reaches a subscriber any more.
- **The error reply that takes the service off the bus is built here.**
  `DBus.Message.error/2` sets the serial of the error to the serial of the
  call, and neither `REPLY_SERIAL` nor `DESTINATION`. The specification
  requires `REPLY_SERIAL` in an `ERROR` ("Method Calls"), and `dbus-daemon`
  closes a connection that sends one without it. Checked on a private bus
  with erlang-dbus `f91b1dc` alone: such a message is sent, and the
  connection exits with `{recv_error, closed}`. erlang-dbus's own builders
  set both fields. `DBus.Message.method_return/1` sets them too, which is
  why replies worked.
- `DBus` and `DBus.Bus` are second implementations of `dbus:start_link/1,2`
  and `dbus_bus`, not wrappers of them.
- There is no test beyond an empty doctest, and CI runs `mix test` without a
  bus.

## 3. Design

### 3.1 The wrappers

Each module is the Elixir face of one erlang-dbus module, and adds nothing to
what it does. `DBus` is the exception since #3: it starts one more process, which
answers on the paths above the objects ([introspection](introspection.md), §3.5).

| ex_dbus | Wraps | Change |
|---|---|---|
| `DBus` | `:dbus` | `start_link/1,2`, `get_conn/1`, `get_proxy/1` and `stop/1` delegate; `start_link/1,2` then adds `DBus.Tree`. `child_spec/1` stays, so `{DBus, [:session]}` does. `get_conn/1` and `get_proxy/1` return a pid or `nil` |
| `DBus.Connection` | `:dbus_connection` | gains `export/2,3`, `unexport/2` and `reply/3`. Moves from `lib/connection.ex` to `lib/dbus/connection.ex` |
| `DBus.Bus` | `:dbus_bus` | `request_name/2,3`, `add_match/2` and `remove_match/2`, on the pid `DBus.get_proxy/1` returns. It is no longer a proxy module: `register_service/3`, `unregister_service/2`, `get_name_owner/2`, `has_interface?/4` and `DBus.Bus.ServiceMonitor` go |
| `DBus.Proxy`, `DBus.RPC` | `:dbus_proxy`, `:dbus_rpc` | none |

`DBus.Bus.request_name/3` returns what `dbus_bus:request_name/3` does:
`{:ok, :primary_owner | :already_owner | :in_queue | :exists}` or
`{:error, reason}`.

### 3.2 `DBus.Message`

It builds through erlang-dbus's builders and reads through `:dbus_message`.
It builds no record by itself, so a message it returns is one erlang-dbus
would have built.

| Function | Is |
|---|---|
| `method_call(path, member, opts \\ [])` | `:dbus_method_call.build/4`. Options: `interface:`, `destination:`, `signature:` (default `""`), `args:` (default `[]`), `no_reply_expected:`, `no_auto_start:` |
| `method_return(call, signature, values)` | `:dbus_method_return.build/3` |
| `error(call, name, text)` | `:dbus_error.build/3` |
| `type/1`, `serial/1`, `body/1`, `fd/2` | `:dbus_message.get_type/1`, `get_serial/1`, `get_body/1`, `fd/2` |
| `args/1` | `:dbus_message.get_args/1` (erlang-dbus task 7.7): always a list |
| `path/1`, `interface/1`, `member/1`, `sender/1`, `destination/1`, `error_name/1`, `reply_serial/1`, `signature/1` | `:dbus_message.find_field/2`, and `nil` for a field that is not there (`""` for `signature/1`) |
| `no_reply_expected?/1` | `:dbus_method_call.no_reply_expected/1` |
| `parse_signature!/1` | `:dbus_marshaller.unmarshal_signature/1`, raising |

- **A signature is written as D-Bus writes it**, `"a{sv}"`, in this module
  and in a contract. It is parsed with `parse_signature!/1`, which a contract
  uses at compile time; one that does not parse raises
  `ArgumentError`. The parsed form (`[{:dict, :string, :variant}]`) is
  accepted too.
- **Three things of the protocol stay written here.** The codes of the
  header fields ("Header Fields" of the specification), because Elixir
  cannot read an Erlang macro. The fact that a field of a built message is
  held in a `dbus_variant` record while a field of a decoded one is the bare
  value: the readers return the bare value in both cases. And the type
  codes, because `signature/1` writes the signature of a built message,
  which has its parsed types and no `SIGNATURE` field yet, and erlang-dbus
  exports the parser of a signature and not its writer.
- The records `dbus_message`, `dbus_header` and `dbus_variant` stay
  extracted from `dbus/include/dbus.hrl`. A variant in a body is a
  `dbus_variant` record.
- **Removed:** the setters that built a message step by step
  (`path/2`, `body/3`…), the `errors` accumulator, the check of a call
  against a `DBus.Schema`, `signal/3` (it comes back with #5, on
  erlang-dbus's builder) and the `allow_interactive_authorization` flag,
  which `:dbus_method_call` has no option for.

### 3.3 The contract: `DBus.Interface`

```elixir
use DBus.Interface, name: "org.example.Hello"

method "Ping"

method "SayHello" do
  arg "name", "s", :in
  arg "message", "s", :out
end
```

The module holds data and no behaviour: no path, no handler. `method` and
`arg` are the only macros of this feature; `property`, `signal` and
`annotation` come with their features.

- `Hello.Interface.__dbus_interface__/0` returns a `%DBus.Interface{name:,
  methods:}`, where each method is a `%DBus.Interface.Method{name:, in:,
  out:}` and each argument a `%DBus.Interface.Arg{name:, type:}`. The method
  also carries its two signatures, written (`in_signature`, `out_signature`:
  `"s"`) and parsed (`in_types`, `out_types`: `[:string]`), computed at
  compile time.
- `DBus.Interface.fetch_method(module, member)` returns `{:ok, method}` or
  `:error`.
- **Refused at compile time**, with the file and line of the declaration: a
  type that is not exactly one complete type (`"ss"`, `""`, `"a"`), a
  direction that is neither `:in` nor `:out`, and a member declared twice. A
  contract has no overloading: one member, one signature. So are a name that
  is missing or is not a string, an `arg` outside of a method, a method
  inside another, and arguments whose signature passes 255 bytes.
- Interface and member names are not checked against "Valid Names" of the
  specification: erlang-dbus exports no check for them. A name the bus would
  refuse is never called.
- `.formatter.exs` exports `locals_without_parens` for `method`, `arg` and
  `object`, so that `mix format` keeps them as written above in a project
  that imports ex_dbus's formatter configuration.

### 3.4 The server: `DBus.Server`

A server is a `GenServer` that serves one object path on one connection. The
generic process is `DBus.Server`; the application's module is its callback
module.

```elixir
@callback init(args :: term()) :: {:ok, state} | {:stop, reason :: term()}

@callback handle_method(member :: String.t(), args :: [term()], DBus.Call.t(), state) ::
            {:reply, values :: [term()], state}
            | {:noreply, state}
            | {:error, name :: String.t(), message :: String.t(), state}

@callback handle_info(msg :: term(), state) :: {:noreply, state} | {:stop, reason, state}
```

`use DBus.Server, interfaces: [...]` declares the behaviour, records the
contracts, and defines `init/1` (`{:ok, args}`) and `handle_info/2` (ignore),
both overridable.

`DBus.Server.start_link(module, args, conn: conn, path: path)` starts one.
Before it returns:

1. `module.init(args)` runs. `{:stop, reason}` stops here.
2. The process exports `path` with `DBus.Connection.export/2`. A refusal
   (`{:already_exported, pid}`, `{:invalid_path, path}`) is the reason it
   stops with: a second server for the same path does not start.
3. It monitors the connection.

The application's `init/1` comes first so that no call is delivered to an
object that has no state yet.

**A call** arrives as `{:dbus, conn, :method_call, serial, message}`, and
only for this path: the connection routes on the path
([serving objects](https://github.com/jeanparpaillon/erlang-dbus/blob/next/docs/serving-objects.md),
§2.2). The server then owns the reply, whatever the call is. It looks the
call up in its contracts before any application code runs:

| The call | Answer |
|---|---|
| names an interface the server does not declare | `org.freedesktop.DBus.Error.UnknownInterface` |
| names a declared interface that has no such member | `org.freedesktop.DBus.Error.UnknownMethod` |
| names no interface, and no declared interface has the member | `UnknownMethod` |
| names no interface, and several declared interfaces have the member | `UnknownMethod`, with a text that asks for the interface |
| names no interface, and exactly one declared interface has the member | handled, as if it had named it |
| has a signature that differs from the `in` arguments of the contract | `org.freedesktop.DBus.Error.InvalidArgs`: `Invalid arguments 'i' to call org.example.Hello.SayHello(), expecting 's'.` |
| matches | `handle_method/4` |

The first two errors are built by `:dbus_error.unknown_interface/1` and
`unknown_method/1`, so their texts are erlang-dbus's.

**The handler** gets the member, the arguments as a list with one element
per `:in` argument (`DBus.Message.args/1`), and a `DBus.Call` (§3.5). Its
return decides the reply:

| Return | Reply |
|---|---|
| `{:reply, values, state}` | a `METHOD_RETURN` whose signature is the `:out` arguments of the contract. `values` has one element per `:out` argument; `[]` for a method that returns nothing, which is still answered |
| `{:error, name, message, state}` | an `ERROR` with that name and text |
| `{:noreply, state}` | none now: `DBus.Server.reply(call, values)` or `DBus.Server.reply_error(call, name, message)` sends it later, from any process |
| raises a `DBus.Error` (§3.6) | an `ERROR` with the name and the message of the exception; the state is the one before the call |
| raises anything else | `org.freedesktop.DBus.Error.Failed` with the text `The method call failed.`; the exception and its stack trace are logged; the state is the one before the call |

- **Every reply goes through `DBus.Connection.reply/3`**, which sends
  nothing for a call flagged `NO_REPLY_EXPECTED`. The handler runs all the
  same: the flag says the caller does not wait, not that the call is void.
- **Values that do not fit the contract** (wrong number, wrong type) are
  refused by the connection before anything is sent. The server logs it and
  answers `Failed` with `The reply could not be sent.`, as `dbus_proxy`
  does. `DBus.Server.reply/2` returns the `{:error, reason}` instead: its
  caller decides.
- **Values and arguments are erlang-dbus's terms**: this feature converts
  nothing. A handler states no type; it does not get richer values either.
- **An error name is checked** against "Valid Names" of the specification
  before it is sent, since `dbus-daemon` closes a connection that sends
  another: one handler would take every object off the bus. A handler that
  returns or raises such a name failed, like one that returns something that
  is not in the table: `Failed`, and the details in the log.
  `reply_error/3` returns `{:error, {:invalid_error_name, name}}`.
- **Only exceptions are caught.** An `exit` or a `throw` in a handler stops
  the server, the call is not answered, and its caller waits for its own
  timeout
  ([serving objects](https://github.com/jeanparpaillon/erlang-dbus/blob/next/docs/serving-objects.md),
  §6, first item). The supervisor starts a new server, with a new state.
- **A deferred call that is never answered** is not answered by the library
  either. A call answered twice sends two replies, and the caller ignores
  the second. Neither is recorded: the server keeps no list of the calls it
  deferred.
- **File descriptors.** A call may carry descriptors, and they belong to
  the process that received it. The server closes them all, with
  `:dbus_fd.close/1`, for a call it answers by itself and for a call whose
  contract has no `h` among its `:in` arguments. Otherwise they are the
  handler's, read with `DBus.Message.fd/2` on `call.message`. Without this,
  a peer that attaches descriptors to every call would exhaust those of the
  VM. They are closed before the handler runs, which may not return, and are
  taken out of `call.message`, where their numbers would soon be those of
  other files. An `h` inside of a variant does not count: a decoded variant
  is its bare value, and nothing tells that index from a number.
- **A connection that ends while a handler runs** does not crash the server
  when it replies: the reply is logged as not sent, and the server stops by
  its monitor, with the `:shutdown` reason of §3.8.

The lookup and the mapping of a handler's return are one pure module,
`DBus.Server.Dispatch`: it takes a message and a state, and returns what to
send and the new state. The process only does the sending. That is what F0.2
is built on (§6).

### 3.5 `DBus.Call`

```elixir
%DBus.Call{sender: ":1.42", path: "/org/example/Hello",
           interface: "org.example.Hello", member: "SayHello", message: message}
```

- `interface` is the one the call was resolved to, also when the message
  named none.
- `sender` is the unique name of the caller. It is `nil` only on a
  connection that has no bus.
- `message` is the call as delivered.
- The struct also holds the connection and the method of the contract.
  They are what `DBus.Server.reply/2` and `reply_error/3` need to send a
  typed reply from another process, and they are not documented fields.

### 3.6 Errors: `DBus.Error`

`DBus.Error` is an exception with a `name` and a `message`:
`raise DBus.Error, name: "org.example.Hello.Error.TooLong", message: "…"`.

`use DBus.Error, name: "org.example.Hello.Error.TooLong"` defines an
exception module of the application for one name, raised with
`raise Hello.TooLong, message: "…"`. ex_dbus ships the ones it replies with
itself or that a handler commonly needs: `DBus.Error.Failed`,
`DBus.Error.InvalidArgs`, `DBus.Error.NotSupported` and
`DBus.Error.AccessDenied`. The current `UnknownObject`, `UnknownInterface`,
`UnknownMethod`, `UnknownSignal` and `UnknownProperty` modules go: the first
three are replied by the library and never raised, the last two come back
with their features if they are needed.

Without a `message`, the text is the name. A name that is not valid raises
`ArgumentError`, when the module compiles for `use DBus.Error`.

Returning `{:error, name, message, state}` and raising are equivalent for
the caller. Raising does not change the state.

### 3.7 The service: `DBus.Service`

```elixir
use DBus.Service, name: "org.example.Hello"

object "/org/example/Hello", Hello.Server, greeting: "Hi"
object "/org/example/Other", Other.Server
```

[Names](names.md) replaces what this section and the next say of the name: it is
optional, may be given at start, may be waited for, and is released when the service
stops. A service whose connection ends stops with `{:connection_down, reason}`.

`use DBus.Service` defines `start_link/1` and `child_spec/1`. The only
option at start is `bus:`, an address as `DBus.start_link/1` takes it. Two
`object` lines with the same path do not compile. The argument of a server is
evaluated each time the service starts, and not when it is compiled.

The service is one process. It owns the name and supervises the servers; it
dispatches nothing and runs no application code. `start_link/1` returns
once this is done, in this order:

1. It asks `DBus` for the connection and the bus proxy of `bus:`. Without
   them it stops with `{:no_bus, bus}`.
2. It monitors the connection.
3. It starts a supervisor, linked to itself, with one `DBus.Server` child
   per `object`, in the order written. Each has exported its path when its
   start returns. A server that does not start stops the service with
   `{:object, path, reason}`.
4. It requests the name with `do_not_queue`. `:primary_owner` and
   `:already_owner` are success. `:exists` stops it with
   `{:name_taken, name}`, and nothing stays queued on the bus. A request that
   the bus refuses, for a name that is not valid, stops it with
   `{:name, name, reason}`.

A start that fails stops the servers it started before it returns.

Objects first, name last: a client that waits for the name finds every
object behind it. It is the order of GDBus, zbus and QtDBus
([prior art](api-design.md#prior-art)).

### 3.8 Lifetimes

- **A server stops abnormally**: its export goes with it, calls to its path
  get `UnknownObject` from `DBus`, the supervisor of the service
  starts it again and it exports again. The other objects and the name are
  untouched.
- **A server stops normally** (`{:stop, :normal, state}` from
  `handle_info/2`): it is not started again. The object is gone on purpose.
- **Servers fail faster than the supervisor accepts** (3 times in 5
  seconds): the supervisor exits and the service with it, with the reason
  `{:servers_down, reason}`. Its own supervisor starts the whole service
  again.
- **The connection exits**: every export and the name go with it. The
  service stops, and each server stops by its own monitor, with a
  `:shutdown` reason. The service is started again by its supervisor, finds
  the new connection, and does §3.7 again. `DBus.get_conn/1` asks the
  supervisor that is restarting the connection, so it answers when the
  restart is over. If there is no bus to come back to, the service fails to
  start, as it does the first time.
- **The connection is lost twice in 5 seconds**: the supervisor of `DBus`,
  which is erlang-dbus's, allows one restart in that time, and exits. The
  supervisor of the application then starts both `DBus` and the service
  again, and a start of the service that comes before that of `DBus` fails
  and counts too. One such event is within the 3 restarts in 5 seconds that a
  supervisor allows by default, and not much more is.
- **The service stops and the connection stays**: the servers stop and
  their exports go. The name stays with the connection, so a caller gets
  `UnknownObject`, not `ServiceUnknown`, until the service is back and gets
  `:already_owner`. Releasing the name is #6's.

### 3.9 What is removed

The old server side cannot work on the new delivery, and the design keeps
no compatibility layer.

| Removed | With |
|---|---|
| The current `DBus.Service`, `DBus.Bus.ServiceMonitor`, `DBus.Router`, `DBus.Router.Protocol` | the wrappers (8.1): they stand on `DBus.Bus.register_service/3` |
| `DBus.Schema`, `DBus.Schema.*`, `DBus.DOM.*`, `DBus.XML`, `DBus.Interfaces`, `DBus.Interfaces.*` | `DBus.Message` (8.2): it is their last caller |
| `DBus.Types` | 8.2: nothing calls it |
| `examples/` from the compilation of `:dev` | 8.1. The tray-icon files stay in the tree, not compiled, until #7 ports them; `examples/schemas/` goes |

The introspection XML writer and the `Properties` forwarding code are in the
history of the repository for #3 and #8 to read. They are written again on
the contract, not adapted.

## 4. Checked against the model

1. **Repository and layer.** Contract, server and service are ex_dbus's.
   Routing, the reply builders, the name request and the reading of a
   message are erlang-dbus's, and are only called. One thing is missing
   there and is added there first: the arguments of a message as a list
   (task 7.7).
2. **Specification.** "Method Calls": a reply carries `REPLY_SERIAL`; a
   method with nothing to return is still answered; a call flagged
   `NO_REPLY_EXPECTED` is not answered; `INTERFACE` is optional, and with
   two candidates an implementation may answer an error. The names
   `UnknownInterface`, `UnknownMethod` and `InvalidArgs` are not in the
   specification: they are the reference implementation's.
3. **Public API.** New: `DBus.Interface`, `DBus.Server`, `DBus.Call`,
   `DBus.Service`. Changed without a compatibility layer: `DBus.Message`,
   `DBus.Bus`, `DBus.Error`. Removed: §3.9. In erlang-dbus, one export is
   added and nothing changes.
4. **Processes and delivery.** One process per object, and the connection
   delivers each call to it directly. A handler blocks its own object only.
   A deferred reply is sent by whichever process calls
   `DBus.Server.reply/2`; nobody waits for it on this side. No RPC is made
   inside a server by the library.
5. **Wire.** Signatures are written in D-Bus notation in the contract and
   parsed at compile time. Values are not converted. Descriptors: §3.4.
6. **The chain.** erlang-dbus 7.7 first, pushed on `next`; then 8.2 takes it
   with `mix deps.update dbus`. 8.1 needs nothing new: `f91b1dc` has the
   routing and the four replies of `RequestName`.
7. **Failure.** No bus, a refused name, a path already exported: the
   service does not start, with a reason that names the cause. An error
   reply, a raising handler, a flagged call, a lost connection: §3.4 and
   §3.8. A lost name is #6's.
8. **Tests and docs.** §6. Every module has a `@moduledoc`, and the README
   shows the example of §1.

## 5. Prior art

Read on 2026-12-18 in the current sources of GDBus (`gio/gdbusconnection.c`),
sd-bus (`bus-objects.c`), zbus 6.7 (`object_server`), dbus-fast
(`message_bus.py`) and rebus 0.4.0 (Elixir).

| Question | What they do | Taken |
|---|---|---|
| Signature differs from the contract | `InvalidArgs` in GDBus, sd-bus, zbus and rebus; `UnknownMethod` in dbus-fast, which looks a method up by name and signature | `InvalidArgs`, with sd-bus's text |
| Unknown interface or member | Three distinct names in zbus and rebus; `UnknownMethod` for everything in GDBus and dbus-fast; sd-bus merges interface and member | Three names: erlang-dbus has a builder for each |
| No `INTERFACE` | Refused by GDBus, sd-bus and zbus (`Failed`, "Missing interface"); first match in dbus-fast; a unique match in rebus, `UnknownMethod` otherwise | A unique match |
| Handler fails | The object stays exported everywhere. `Failed` in zbus and rebus; a name of its own in dbus-fast, which sends the exception type and logs the trace | `Failed`, a fixed text, the details in the log |
| Deferred reply | A handle the handler keeps in GDBus, sd-bus and rebus (`{:noreply, state}`, then `reply/3` from any process); none in zbus and dbus-fast, whose handlers are coroutines | `{:noreply, state}` and the call as the handle |
| `NO_REPLY_EXPECTED` | All five run the handler and drop its reply | The same, done by `dbus_connection:reply/3` |
| Deliberate error | A name and a text, returned (rebus, sd-bus) or raised (dbus-fast); declared types in zbus and GDBus | Both: a return, or a `DBus.Error` |

rebus is the closest: `use Rebus.Object`, `handle_method(call, args, state)`,
the same returns. It differs in three ways: its interfaces are data built
with `Rebus.Interface.new!`, not modules; the application exports its
objects and requests the name itself; and a raising handler crashes its
process, the connection answering `Failed` for it.

## 6. Tests and checks

**The harness (F0.1).** `test/support/bus_case.ex` defines `DBus.BusCase`, a
case template for the tests that cross a bus:

- it starts `{DBus, [:session]}` for the code under test, and a second
  connection, the client, from the address in `DBUS_SESSION_BUS_ADDRESS`;
- `call(client, destination, path, interface, member, signature, args)`
  returns `{:ok, body}` or `{:error, {name, text}}`, through `DBus.RPC`;
- its tests are tagged `:bus` and are not `async`: the entry point registers
  one name per address.

`test/test_helper.exs` decides once: with a session bus, everything runs.
Without one, the `:bus` tests are excluded and a warning says so, **except
when `CI` is set: then the run fails.** A green run in CI is a run that
crossed the bus. CI runs `dbus-run-session -- mix test`. The same rule holds
for the tests that need `dbus-send`.

**Without a bus (F0.2).** `DBus.Server.Testing.call(module, state, member,
args, opts \\ [])` runs the lookup and the handler of a server module on a
call built for it, and returns `{:reply, values, state}`,
`{:error, name, message, state}` or `{:noreply, state}`. It ships in `lib/`,
for the tests of an application. The call is marshalled and read back, so a
handler gets what it would from a connection, and arguments that no caller
could send raise. The options are `interface:`, `path:`, `sender:` and
`signature:`, which is how a test sees a call refused.

| Test file | Shows |
|---|---|
| `test/dbus/bus_test.exs` | the entry point connects; `request_name/3` gives `:primary_owner`, then `:already_owner`, and `:exists` to a second connection |
| `test/dbus/message_test.exs` | each builder marshals and reads back; an error built by `error/3` reaches the client, **and the next call on that connection is answered** (the regression of §2) |
| `test/dbus/interface_test.exs` | the struct of a contract; each refusal of §3.3 is a compile error |
| `test/dbus/error_test.exs` | `DBus.Error` and the modules made with it; a name that is not valid is refused |
| `test/dbus/server_dispatch_test.exs` | every row of the two tables of §3.4, on `DBus.Server.Dispatch`, without a bus |
| `test/dbus/server_test.exs` | a server started alone answers a client; a flagged call is not answered; a deferred call is answered from another process; a second server on the path does not start; descriptors of a refused call are closed |
| `test/dbus/service_compile_test.exs` | each refusal of a service that does not compile |
| `test/dbus/service_test.exs` | the *Done when* of #2, below; a name that is taken; a server restarted after a crash answers again |
| `test/example_test.exs` | the README shows `examples/hello.exs`, and its two commands, run as they are written, start it and call it |

The *Done when* of #2, one test each in `service_test.exs`:

- `dbus-send --print-reply` gets the reply of `SayHello`;
- a call to an unknown method, then to an unknown path, each get their
  error, and a third call is answered;
- a handler that raises yields `Failed`, and the next call is answered;
- with object A held in a handler that waits for a message of the test, a
  call to object B is answered; then A is released and answers.

**Non-delivery is never shown by waiting.** A test sends what must not be
answered before something that must, and looks at what arrives first.

Every task passes `mix compile --warnings-as-errors`, `mix test` under
`dbus-run-session`, `mix credo --strict` and `mix dialyzer`. `mix.exs` asks
for Elixir `~> 1.18`, the oldest version CI runs.

## 7. Departures from the API design

1. **The service does not dispatch.** Decision 2 and F3.1 said that it does,
   and are reworded.
   Since erlang-dbus#50 the connection delivers each call to the server that
   exported its path, so the service is left with the name and the
   supervision. The rule the decision was written for holds: no application
   code runs in a process shared between objects.
2. **A call with no `INTERFACE`** is not in the design. §3.4 decides it.
3. **The old modules go now**, not in stage 6 (F6.2): §3.9. #7 is left with
   porting the example.
4. **`DBus.Message` loses its step-by-step setters.** Decision 7 makes it a
   wrapper, and erlang-dbus's builders take their fields at once.
5. **`handle_method/4` has no `{:stop, …}` return**, as in the design; rebus
   has one. A server stops from `handle_info/2`.

## 8. Decided on review

The questions this plan left open, as answered on 2026-12-18.

1. **`get_args/1` is erlang-dbus's** (task 7.7). The ambiguity between `ss`
   and `(ss)` is in what erlang-dbus hands to any serving process, so it is
   resolved there and not from ex_dbus's contract.
2. **Every old module is removed in this feature** (§3.9), and the
   tray-icon example stays in the tree, uncompiled, until #7.
3. **A handler that raises keeps its object alive**, with the state it had
   before the call. The caller reads a fixed text and the exception goes to
   the log. Answering `Failed` and letting the server restart with a new
   state would let a caller restart an object at will.
4. **A call with no `INTERFACE` and two candidates gets `UnknownMethod`.**
   No method runs by accident; the first interface of the `interfaces:`
   list is not taken.
5. **The name is asked with `do_not_queue` and never released** in this
   feature. Releasing it needs `dbus_bus:release_name/2`, which erlang-dbus
   does not have: both are #6's.
6. **A lost connection stops the service**, and its supervisor starts it
   again. Nothing waits for a bus that is slow to come back; #6 looks at
   waiting.
7. **One workstream, `8 — ex_dbus: server API`**, for every ex_dbus feature
   of the story (#2 to #7), with one skill.
8. **Decision 2 and F3.1 of the API design are reworded in task 8.6**, with
   the service, as §7 says.

## 9. Tasks

Workstream `8 — ex_dbus: server API`, and one task of erlang-dbus's
workstream 7. Each ex_dbus task leaves `next` passing the checks of §6.

| Task | Outcome | Requires |
|---|---|---|
| 7.7 (erlang-dbus) | `dbus_message:get_args/1` returns the arguments of a message as a list ([serving objects](https://github.com/jeanparpaillon/erlang-dbus/blob/next/docs/serving-objects.md), §2.6) | none |
| 8.1 | ex_dbus runs on erlang-dbus `next`, and its tests cross a bus: the pin, the wrappers of §3.1, the old service removed and the examples out of the build, `DBus.BusCase`, CI under `dbus-run-session`, `bus_test.exs` | none |
| 8.2 | `DBus.Message` builds and reads through erlang-dbus, and an error reply no longer closes the connection: §3.2, the old contract tree removed, `message_test.exs` | 7.7, 8.1 |
| 8.3 | A module declares an interface and its methods: `DBus.Interface` (§3.3), `interface_test.exs` | 8.2 |
| 8.4 | A server answers the calls of its contract, and refuses the others: `DBus.Server`, `DBus.Call`, `{:reply, values, state}`, the lookup table, descriptors, `DBus.Server.Testing` (§3.4, §3.5) | 8.3 |
| 8.5 | A handler returns or raises an error, or answers later: `{:error, …}`, `DBus.Error`, `{:noreply, state}`, `reply/2`, `reply_error/3` (§3.4, §3.6) | 8.4 |
| 8.6 | A service publishes its servers under a name: `DBus.Service` (§3.7, §3.8), `service_test.exs` with the *Done when* of #2, Decision 2 and F3.1 reworded | 8.5 |
| 8.7 | The README and the module docs show the three layers on the example of §1, which the tests compile; #2 is closed | 8.6 |

7.7 and 8.1 can be done at the same time. 8.3 needs 8.2 only for the
parsing of a signature, and can start once 8.1 is merged if that helper is
written first.
