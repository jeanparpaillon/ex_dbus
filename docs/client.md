# The client: a remote object is called through the contract

**Feature:** [#8](https://github.com/jeanparpaillon/ex_dbus/issues/8),
part of the story [#1](https://github.com/jeanparpaillon/ex_dbus/issues/1)
**Repository:** ex_dbus only
**State:** agreed on 2026-12-19, and built in tasks 11.1 to 11.5. §8 has the decisions.
Baseline: ex_dbus `next` at `fd5d36c`, which pins erlang-dbus at `189377f`

This is the design of F5.1 and F5.3 in [the API design](api-design.md), and of what F1.5 says of
`org.freedesktop.DBus`. §7 says where it departs from what is written elsewhere.

## 1. Goal

```elixir
hello = DBus.RemoteObject.new(:session, "org.example.Hello", "/org/example/Hello")

{:ok, "Hi Ada"} = Hello.Interface.say_hello(hello, "Ada")

{:ok, "Hi"} = Hello.Interface.greeting(hello)
:ok = Hello.Interface.set_greeting(hello, "Hey")
```

`Hello.Interface` is the contract that `Hello.Server` implements, as it is written today. The
arguments, the replies and the values have the types that it declares. An error of the service is
`{:error, %DBus.Error{}}`, with its D-Bus name.

Out of scope:

| What | Where |
|---|---|
| Receiving signals, and hearing that a property changed | [#9](https://github.com/jeanparpaillon/ex_dbus/issues/9), built since ([receiving signals](receiving-signals.md)) |
| A contract made from the introspection data of a remote object | *Later* in the story |
| A cache of the properties | not planned: an application keeps its own with `watch/2`, of the same feature |
| Methods that take or return a file descriptor | [#41](https://github.com/jeanparpaillon/ex_dbus/issues/41), built since ([file descriptors](file-descriptors.md)) |

## 2. What is there

- **Calls are built by hand**, with `DBus.Message.method_call/3` and `DBus.RPC.call/3`. Their
  signature is written again at each call, and nothing checks the reply.
- **The issue describes an older state.** `DBus.Interfaces.Properties` no longer has code that
  forwards calls: it is a contract only. `DBus.Message` no longer reads a schema.
- **erlang-dbus lacks nothing.** `dbus_rpc:call_message/3` runs in the calling process, returns the
  whole reply, and says `{:connection_down, reason}` when there is no connection. ex_dbus did not
  wrap it before 11.1.

Tried on 2026-12-19, with a draft of §3 on a private bus. The existing tests pass with it.

- The functions of §1 work, from another connection and from that of the service itself.
- The same `DBus.RemoteObject` works again after its connection is killed and started anew.
- Finding the connection at each call costs 2 µs, of the 136 µs that a call takes.
- **A wrong name closes the connection.** The bus disconnects whoever sends a call with an invalid
  destination, interface or member: all the objects and names of the application go with it. The
  contract checks the names of signals for this reason, and not those of methods (§3.5).
- **What a variant holds has a type that no contract gives.** A client meets it at once: 253
  methods of the survey below take a variant, most of them in options, `a{sv}`. A bare string was
  sent as `ay`, and is sent as `s` since
  [erlang-dbus#116](https://github.com/jeanparpaillon/erlang-dbus/issues/116) (11.9). A list was
  joined into a string, and is refused without its type since
  [erlang-dbus#118](https://github.com/jeanparpaillon/erlang-dbus/issues/118) (11.10).

The rule for the names of the functions (§3.2) was tried on what runs on one Ubuntu desktop:
240 interfaces, with 1208 methods and 2295 properties.

## 3. Design

### 3.1 The remote object is data

`DBus.RemoteObject` is a struct, and no process:

| Field | Is |
|---|---|
| `bus` | the address (`:session`) or the name that `DBus.start_link/2` was given, or the pid of a connection |
| `destination` | the name of the service, well-known or unique |
| `path` | the path of the object |
| `timeout` | how long a call waits, in milliseconds or `:infinity`: 5000 by default, as `DBus.RPC` |

- **The call is made in the process that calls**, which gets the reply and waits for nothing else.
  There is no proxy process to start, to supervise, or to queue behind.
- **The connection is looked up at each call**, when `bus` is an address. The struct can be a
  module attribute or sit in a state: it outlives a connection that is lost.
- It names no interface. One object has several, and each contract has the functions of its own.
- Another timeout or another object of the same service is an update of the struct:
  `%{hello | timeout: 30_000}`. The generated functions so have the arguments of the method, and no
  options that the last one could be taken for.

`DBus.Proxy` is another thing, and stays: a process attached to a connection, of erlang-dbus.

### 3.2 The functions are those of the contract

`use DBus.Interface` generates them, in the module of the contract:

| Declared | Function | Returns, or `{:error, reason}` |
|---|---|---|
| a method with no `:out` argument | `ping(object)` | `:ok` |
| with one | `say_hello(object, name)` | `{:ok, message}` |
| with several | `get_layout(object, parent_id, …)` | `{:ok, {revision, layout}}` |
| a property that can be read | `greeting(object)` | `{:ok, value}` |
| a property that can be written | `set_greeting(object, value)` | `:ok` |

Each has a `@spec` written from the types, and a `@doc` that gives the D-Bus name. The parameters
have the names of the arguments, where Elixir can write them. A `d` is a float, or `:nan`,
`:infinity` or `:neg_infinity`, and the spec says so: Dialyzer then accepts a clause for them.

**The name** is that of the member in snake case: `Macro.underscore/1`, with `-` made `_`, since
properties of GNOME are named `status-text`. A getter has no `get_`: NetworkManager has both a
property `Devices` and a method `GetDevices`.

**When two members want one function** (one name, one number of arguments), the method has it and
the property has none. Of 240 interfaces it happens in two: `state` and `State` in NetworkManager,
`SetStatus` and the writable `status` in the session manager of GNOME. Of two methods, the first
declared has it.

A member also has no function when:

- the module of the contract already defines one with that name and arity;
- it is a special form of Elixir (`Quote`, `Case`), or a macro of `DBus.Interface` (`Signal`).

The contract compiles all the same, as it does today: one that is only served needs none of this.
§3.3 reaches every member, whatever its name.

A name of `Kernel` is no reason: `Send` is a common method. A contract with code of its own that
calls `send/2` then writes `Kernel.send/2`, and Elixir says so.

The rule is one function of `DBus.Interface`, for stage 4 of the API design to name its callbacks
by it.

### 3.3 What they stand on

As for the server, the generic form comes first and the generated one is a line on top of it:

| `DBus.RemoteObject` | Returns, or `{:error, reason}` |
|---|---|
| `call(object, interface, member, args)` | `{:ok, values}`, a list, as a handler gives it |
| `get(object, interface, name)` | `{:ok, value}` |
| `set(object, interface, name, value)` | `:ok` |
| `get_all(object, interface)` | `{:ok, %{name => value}}` |

- **The reply is checked.** One whose signature is not that of the contract is
  `{:error, {:bad_reply, signature}}`, and not a value of a surprising type. So is a property
  whose variant has another type.
- `set/4` states the type of the variant from the contract: the caller gives the bare value.
- `get_all/2` gives the properties that the contract declares, with their types. It leaves the
  others out: a service newer than the contract has some, and their types are not known.
- A method annotated `org.freedesktop.DBus.Method.NoReply`, with no `:out` argument, is sent with
  `NO_REPLY_EXPECTED`, and `:ok` says that it was sent. The specification says of it "don't expect
  a reply", so waiting could only time out. systemd has one, `Reexecute`.
- The value of an `h` is the descriptor, and who called closes those that are returned
  ([file descriptors](file-descriptors.md), §3.3). The others that come with a reply are closed, as
  `dbus_rpc:call/3` does.

`get/3`, `set/4` and `get_all/2` go through the contract `DBus.Interfaces.Properties`, which has
functions of its own like any other.

### 3.4 Errors

| `{:error, reason}` | When |
|---|---|
| `%DBus.Error{name: name, message: text}` | the service, or the bus, answered with an error |
| `:timeout` | no reply in time. The method may have run |
| `{:connection_down, reason}` | the connection ended before the reply, or there is none |
| `{:marshal, reason}` | an argument does not fit its type, and nothing was sent |
| `{:invalid_destination, name}` | `destination` is the name of no connection, and nothing was sent |
| `{:unknown_method, name}`, `{:unknown_property, name}` | the contract has no such member, and nothing was sent |
| `{:unix_fd, reason}`, `{:bad_fd_index, index}` | [file descriptors](file-descriptors.md), §3.3 |
| `{:bad_reply, signature}` | the service does not follow the contract (§3.3) |

`DBus.Error` is the exception that a handler raises. A server that calls another service passes
its error on with `raise error`.

The errors that the library names are not made D-Bus errors. Others give a timeout the name
`org.freedesktop.DBus.Error.NoReply`, which the bus also sends when a service dies: here the two are
told apart.

### 3.5 Names that the bus refuses

- **A method whose name is not valid does not compile**, nor does an interface name that is not
  valid on a contract that has a method. These are the rules of signals, for the same reason. Such
  a method could never be called.
- The name of a property stays free: it goes in the body, and `status-text` is real.
- **The destination is checked at each call**, by the function that `DBus.Server.emit/4` uses.
- A path that is not valid is refused by erlang-dbus, as `{:marshal, reason}`.

### 3.6 The bus

`DBus.Interfaces.Bus` is the contract of `org.freedesktop.DBus`, with the methods, the signals and
the two properties that the specification gives it:

```elixir
bus = DBus.RemoteObject.bus(:session)

{:ok, names} = DBus.Interfaces.Bus.list_names(bus)
{:ok, ":1.42"} = DBus.Interfaces.Bus.get_name_owner(bus, "org.example.Hello")
```

`DBus.RemoteObject.bus/1` writes the name and the path of the bus. `dbus-daemon` has two methods
more, `ReloadConfig` and `GetConnectionAppArmorSecurityContext`: they are its own, and are left out.

`DBus.Bus` stays the way to ask for a name or to add a match rule: it gives `:primary_owner`, where
the contract gives 1. The documentation of each says so.

### 3.7 Who answers a call

**A call to a well-known name is answered by any client that gives its serial**, and one to a unique
name or to the bus by the one it was made to, or by the bus. erlang-dbus compares the `SENDER` of
a reply with the destination of its call, and a well-known name is never a `SENDER`
([its conformance](https://github.com/jeanparpaillon/erlang-dbus/blob/master/docs/conformance.md)
§2.9). Most services are called by their well-known name.

The default `system.conf` of dbus-daemon allows only the replies that were requested, and should
stop such a reply. Its `session.conf` lets any client send any reply, and the clients of a session
bus are usually those of one user. Tried on a private session bus, with a third client that answers
before the service: the call to `org.example.Owned` returned what the third client sent, and the
call to its owner, `:1.1`, what the service sent.

The library does not ask for the owner (§8, 3). The documentation of `DBus.RemoteObject` says how to
do it, and what it gives:

- **A service that is not started has no owner.** `GetNameOwner` answers `NameHasNoOwner` for a
  name that the bus can start, and a call to a unique name starts nothing. That name is called as it
  is, which starts the service, and that first call is not protected. A name that nobody can start
  then fails as it does today, with `ServiceUnknown`.
- **The owner may change between the two.** A call to a unique name that has ended is
  `ServiceUnknown` from the bus (`NameHasNoOwner` without auto-start), and was not delivered. But
  `DBus.RPC` does not say who sent an error, and a service may answer the same one after it ran the
  method: the call is not made again by itself.
- **A sandbox of Flatpak lets it be done.** Read in the source of xdg-dbus-proxy on 2026-12-21, not
  tried: a client that may talk to a name may ask for its owner, and call it, since the proxy
  follows the owners of the names that it filters. One that may only see the name is refused both
  calls. The proxy passes one reply for each call, matched by its serial and not by its sender: a
  reply of a third client that comes first gets through, erlang-dbus drops it, and the proxy drops
  the one of the owner. The call times out rather than take the wrong answer.

`subscribe/3` and `watch/2` follow the owner already, with `NameOwnerChanged`, but only for the
names that a subscription is for.

## 4. Checked against the model

1. **Repository and layer.** A typed proxy is ex_dbus's. `DBus.RemoteObject` stands on
   `DBus.Message` and `DBus.RPC`, and knows no server nor service.
2. **Specification.** "Message Bus Messages", "Standard Interfaces", "Valid Names", and the
   annotations of "Introspection Data Format".
3. **Public API.** New: `DBus.RemoteObject`, `DBus.Interfaces.Bus`, the generated functions,
   `DBus.RPC.call_message/2,3`. Nothing is removed. Some contracts no longer compile (§3.5).
4. **Processes and delivery.** §3.1. A handler that calls waits, and its object with it: it
   returns `{:noreply, state}` and calls from a task if that matters. **An object that calls
   itself waits for itself**, until the timeout. The documentation says both.
5. **Wire.** The signature of a call is that of the contract, never guessed. The type of a variant
   inside an argument is the caller's to state, with `dbus_variant` (§2).
6. **The chain.** Nothing is needed of erlang-dbus.
7. **Failure.** §3.4. A reply that comes after the timeout never reaches the process.
8. **Tests and docs.** §5.

## 5. Tests

In `test/dbus/remote_object_test.exs`, on a bus, where the client of `DBus.BusCase` calls the
service of the example:

- **a method is called through its function, with the contract that the server uses**;
- **an error that the handler returns, and one that it raises, come back as `DBus.Error` with
  their name**;
- **a property is read, written, and read again**, and `get_all/2` has it;
- a reply, and a property, of another type than the contract are `{:bad_reply, _}`: a second
  contract of the same name declares them otherwise;
- for each reason of §3.4 that says so, nothing is sent: the call that follows on the same
  connection is answered, and is the first that the server sees;
- a method that answers after the timeout leaves the mailbox empty;
- the same struct works after the connection is lost;
- an annotated method returns at once, from a server that never answers;
- the bus: `list_names/1`, `get_name_owner/2` and its error, `features/1`;
- a third client that answers first is taken for the owner of a well-known name, and not for the
  unique name that `get_name_owner/2` gives (§3.7).

Those in bold are the *Done when* of #8.

The code of the README runs too, in `example_test.exs`: against `examples/hello.exs`, which is
another program, and against a service of notifications that the test plays.

Without a bus, in `interface_test.exs`: each row of §3.2, the two clashes found on a real desktop,
the members that have no function, and the names that do not compile. The specs are Dialyzer's to
check, on a module of `test/support` that calls the functions.

Every task passes `mix compile --warnings-as-errors`, `mix format --check-formatted`,
`dbus-run-session -- mix test`, `mix credo --strict`, `mix dialyzer` and
`mix docs --warnings-as-errors`.

## 6. Prior art

Read on 2026-12-19 in the sources of zbus, python-sdbus, GDBus and grpc-elixir.

| Question | What they do | Taken |
|---|---|---|
| Where the functions are | zbus and GDBus: a type for each interface. python-sdbus: the class that serves. grpc-elixir: a stub module beside the service | the contract, as python-sdbus (§8, 1) |
| The name of a getter | zbus: `version`, and `set_version`. GDBus: `get_version` | zbus's, for NetworkManager |
| Two members, one function | grpc-elixir: neither has it, with a warning. python-sdbus: an error | neither: the method has it, since a contract may only be served |
| The timeout | GDBus: on the proxy, and for each call. grpc-elixir: an option of each call | on the object |
| A property of another type | GDBus drops it, with a warning | an error for `get/3`, left out of `get_all/2` |
| No reply | zbus: an attribute of the method | the annotation, which says it already |

## 7. Departures

1. **F5.3 asks to split `DBus.Interfaces.Properties`.** The code it speaks of is gone, and there
   is nothing to split.
2. **`DBus.Interface` says that a contract is data only**, and that the names of methods are not
   checked, because "a wrong name is never called". Both change (§3.2, §3.5).

## 8. Decided on review

The questions this plan left open, as answered on 2026-12-19.

1. **The functions are in the contract.** It is what "the same module serves the server and the
   client" says, an object with three interfaces needs no more modules, and the survey found no
   clash with the macros. Not taken: a module beside it, `use DBus.Client, interface:
   Hello.Interface`, which keeps the contract as pure data, for one more module for each interface.
2. **Methods with a file descriptor were not part of this feature.** There are 72 of the 1208
   methods, `Inhibit` of logind among them, but who closes what was to be designed, and the server
   did not return descriptors either. They came with
   [#41](https://github.com/jeanparpaillon/ex_dbus/issues/41) ([file descriptors](file-descriptors.md)).
3. **A call to a well-known name is not protected, and the documentation says how to protect it**
   (§3.7, decided on 2026-12-21 for [#56](https://github.com/jeanparpaillon/ex_dbus/issues/56)).
   Asking the bus for the owner costs a round trip at each call, as much as the call itself (§2). A
   remote object is data and cannot keep the owner, and following it needs a process. A service
   that is not started has none, and starting it first is two round trips more. Not taken: each
   call protected, or those of a remote object that asks for it, by an option of `new/4`.

## 9. Tasks

A new workstream, `11 — ex_dbus: client API`, which [#9](https://github.com/jeanparpaillon/ex_dbus/issues/9)
will share. Workstream 8 is that of the server, and its skill goes when #7 is closed.

| Task | Outcome | Requires |
|---|---|---|
| 11.1 | A method of a remote object is called with the types of its contract: `DBus.RemoteObject.new/4` and `call/4`, the errors, the check of the reply and of the names (§3.1, §3.3 to §3.5) | none |
| 11.2 | The properties of a remote object are read and written: `get/3`, `set/4` and `get_all/2` (§3.3) | 11.1 |
| 11.3 | A contract has a function for each of its methods and properties, with its spec (§3.2) | 11.2 |
| 11.4 | The bus is called through its contract: `DBus.Interfaces.Bus` (§3.6) | 11.3 |
| 11.5 | The README shows a client, and the API design says what was built; #8 is closed | 11.4, and 8.24, which edits the README too |
