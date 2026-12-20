# A client receives the signals of a remote object

**Feature:** [#9](https://github.com/jeanparpaillon/ex_dbus/issues/9),
part of the story [#1](https://github.com/jeanparpaillon/ex_dbus/issues/1)
**Repository:** ex_dbus, and one task of erlang-dbus (§3.7)
**State:** agreed on 2026-12-19. §8 has the decisions. Built in tasks 11.11
to 11.13
Baseline: ex_dbus `next` at `06bb5e4`, which pins erlang-dbus at `cefba60`

This is the design of F5.2 in [the API design](api-design.md). [Signals](signals.md) is the side of
the server, and [client](client.md) has the remote object and its contract.

## 1. Goal

```elixir
hello = DBus.RemoteObject.new(:session, "org.example.Hello", "/org/example/Hello")

{:ok, greeted} = DBus.RemoteObject.subscribe(hello, Hello.Interface, "Greeted")
{:ok, changes} = DBus.RemoteObject.watch(hello, Hello.Interface)

receive do
  {:dbus_signal, ^greeted, "Greeted", [name]} -> name
  {:dbus_properties, ^changes, %{"Greeting" => greeting}, _invalidated} -> greeting
end

:ok = DBus.RemoteObject.unsubscribe(hello, greeted)
```

The process that subscribes receives what it asked for, and nothing else. The match rule is added
and removed for it, also when it dies.

Out of scope:

| What | Where |
|---|---|
| Being told that the service came, left or was replaced | Out of #9. `NameOwnerChanged` of `DBus.Interfaces.Bus` says it, as any signal (§3.2) |
| A cache of the properties | Not planned. `watch/2` is what an application needs to keep its own |
| Several objects at once (`path_namespace`), or a filter on an argument | `DBus.Bus.add_match/2` and `DBus.Connection.subscribe/1`, as today |
| A connection that waits for a bus that is gone | [erlang-dbus#105](https://github.com/jeanparpaillon/erlang-dbus/issues/105) |

## 2. What is there

- **Receiving a signal takes four steps by hand**: a match rule, a subscription to the connection, a
  filter, and closing the file descriptors of every signal. `DBus.Service` does it for its name.
- **`DBus.Connection.subscribe/1` gives every signal of the connection**, whoever added the rule.
  There is no way to unsubscribe from a connection.
- **The match rules are wrapped**, which the issue still asks for: `DBus.Bus.add_match/2` and
  `remove_match/2`. The bus counts them: a rule added twice is removed twice.
- A contract has its signals, with their types, and refuses an `h` in one.

Tried on 2026-12-19 on a private bus, with a draft of §3.3:

| Tried | Result |
|---|---|
| A rule with a well-known name for its `sender`, before anybody has the name | Added. The signals come once a program takes the name, and go on with the next owner |
| The same signal from a connection that is not the owner, broadcast or sent to this one alone | The second reaches the connection, with no rule: only a filter on the sender keeps it out |
| A `NameOwnerChanged` forged by another connection | Reaches the connection too. Its sender, which the bus writes, tells it apart |
| A path that is none | `MatchRuleInvalid` from the bus. The connection stays |
| A subscriber that dies | Its rule can be removed from the bus |
| A service of the same connection | Its signals come as any other |
| The connection is killed | The subscriber is told, and can subscribe again at once: `DBus.get_conn/1` waited 1 ms for the new one |
| A signal emitted before the reply of a method | Received after the reply 3 times of 2000 (§3.4) |
| The cost | 140 µs to subscribe and unsubscribe |

**The proxy of the bus writes every signal in the log**, with its arguments, at the level `info`
([`dbus_bus`](https://github.com/jeanparpaillon/erlang-dbus/blob/1360def/src/dbus_bus.erl#L256)).
Nobody sees it while nobody has a match rule. With this feature, each signal that a client
subscribes to, and each property that it watches, would be there (§3.7).

## 3. Design

### 3.1 The functions

In `DBus.RemoteObject`:

| Function | Returns |
|---|---|
| `subscribe(object, interface, signal)` | `{:ok, ref}`, or `{:error, reason}` |
| `watch(object, interface)` | the same |
| `unsubscribe(object, ref)` | `:ok`, or `{:error, reason}` |

- **The subscriber is the process that calls**, as for a call. A server subscribes in `init/1`, or
  in a handler, and receives in `handle_info/2`.
- When `subscribe/3` returns, the bus has the rule. A signal emitted after that is received.
- Subscribing twice is two subscriptions, with two messages for one signal.
- **Subscribing says nothing of the service.** It works before the service is there, and does not
  start it, unlike a call. `{:ok, ref}` so does not prove that the name or the path is right.
- `unsubscribe/2` is called by the process that subscribed. Once it returns, no message of this
  subscription is in the mailbox, and none will come. It is `:ok` too for a subscription that ended
  with its connection.
- Nothing is generated in the contracts: `subscribe_greeted(hello)` would add one function for each
  signal, and save nothing that the name in a string does not say.

| `{:error, reason}` | When |
|---|---|
| `{:unknown_signal, name}` | the contract does not have it |
| `{:invalid_destination, name}`, `{:marshal, reason}` | as for a call. The second is for a path that is not a string |
| `%DBus.Error{}` | the bus refuses the rule: the path is none, or the connection has too many (§3.6) |
| `{:connection_down, reason}`, `:timeout` | as for a call. The bus has 5 seconds to answer: the timeout of the object is for its own replies |
| `:no_supervisor` | `bus` is a connection that `DBus.start_link/2` did not start (§3.3) |
| `:not_subscriber` | `unsubscribe/2` is called by another process |

### 3.2 The messages

| Message | When |
|---|---|
| `{:dbus_signal, ref, name, args}` | the signal came. `args` is the list that `DBus.Server.emit/3` was given |
| `{:dbus_properties, ref, changed, invalidated}` | properties of the watched contract changed |
| `{:DOWN, ref, :process, pid, reason}` | the connection is lost, and the subscription with it (§3.5) |

**A signal whose types are not those of the contract is left out**, with a warning in the log that
names the signal and both signatures, and not its arguments.

**`watch/2` is `PropertiesChanged`, read with the contract.** The rule has the name of the interface
for its first argument, so that the other interfaces of the object are not sent.

- `changed` is a map of names and bare values, and `invalidated` a list of names whose value is to be
  asked for.
- A property that the contract does not have is left out, as in `get_all/2`.
- **A value of another type than the contract puts the name in `invalidated`.** The property did
  change, and `get/3` then says `{:bad_reply, signature}`.
- With nothing left, no message is sent.
- It does not give the present values. **Watch first, then read** with `get_all/2`: in the other
  order, a change between the two is lost.

The bus is a remote object as the others, and this tells when a service comes or goes:

```elixir
bus = DBus.RemoteObject.bus(:session)
{:ok, ref} = DBus.RemoteObject.subscribe(bus, DBus.Interfaces.Bus, "NameOwnerChanged")
# {:dbus_signal, ref, "NameOwnerChanged", ["org.example.Hello", "", ":1.42"]}
```

### 3.3 `DBus.Signals`, one process for each connection

`DBus.start_link/2` starts it after `DBus.Tree`, under the same supervisor. It is the subscriber of
the connection, holds the rules, and passes each signal to whom it is for.

- **It subscribes to the connection at the first subscription.** An application that only serves
  objects has no copy of any message for it.
- It keeps each rule with the number of subscriptions that need it: the bus has one for the same
  signal of the same object, however many processes want it. The last one removes it.
- It monitors the subscribers. One that dies is unsubscribed.
- It closes the file descriptors of every signal. No contract has an `h` in a signal, so nobody is
  given one.
- It runs no code of the application.
- `ref` is the monitor that the subscriber has on it: `:DOWN` comes with the same reference, and from
  OTP, whatever the way it ends.

It has a registered name made from that of the connection, by which it is found from an address or
from the pid of the connection. A connection started alone, with `DBus.Connection.start_link/2`, has
no such process, and `subscribe/3` says `:no_supervisor`.

### 3.4 What is passed

A signal goes to a subscription when its path, its interface and its name are those asked for, **and
its sender is the destination of the remote object**:

| Destination | The sender is |
|---|---|
| a unique name | that name |
| `org.freedesktop.DBus` | the same: the bus signs with it |
| a well-known name | its owner at the moment of the signal |

The bus checks the sender of a broadcast against the rule. That is not enough: a signal sent to this
connection alone needs no rule, and one that matches the rule of somebody else arrives too.

For a well-known name, the process adds a rule for its `NameOwnerChanged`, then asks for its owner.
The bus sends all of this in order, so a signal is compared with the owner at the time it was sent.
When the last subscription to a name ends, the changes of owner that are still in the mailbox are
read at once: left there, an old one would be taken for a new one by the next subscription.
One rule for each name, removed with the last subscription that needs it.

**A signal may be received after the reply of the call that caused it**, though the service sent it
before. The reply goes from the connection to the process that calls, and the signal through
`DBus.Signals`. After `set_greeting(hello, "Hey")`, the change is on its way, and not always there.
Signals keep their order between them, for one subscriber.

### 3.5 When the connection is lost

**The subscription ends, and the subscriber is told**, with `:DOWN`. It subscribes again, then reads
again what it keeps: signals may have been lost in between, and the service may be another.

Most often it lets itself be started again:

```elixir
def init(hello) do
  {:ok, changes} = DBus.RemoteObject.watch(hello, Hello.Interface)
  {:ok, values} = DBus.RemoteObject.get_all(hello, Hello.Interface)
  {:ok, %{changes: changes, values: values}}
end

def handle_info({:dbus_properties, ref, changed, _invalidated}, %{changes: ref} = state) do
  {:noreply, %{state | values: Map.merge(state.values, changed)}}
end

def handle_info({:DOWN, ref, :process, _pid, reason}, %{changes: ref} = state) do
  {:stop, {:connection_down, reason}, state}
end
```

It is what names, objects and match rules do already: all go with the connection, and who needs them
asks again.

When the bus was started with `reconnect: true`, being started again at once does not help: there may
be no connection yet. The subscriber then goes on, and subscribes and reads each time that
`DBus.watch/1` sends it `{:dbus_up, ref, conn}`.

### 3.6 Limits

- A system bus allows 512 rules for one connection by default, and a session bus 50,000. A remote
  object with a well-known name takes one for its name and one for each signal. Past the limit,
  `subscribe/3` gets the error of the bus.
- If `DBus.Signals` itself is killed, the subscribers are told, and the rules stay on the bus until
  the connection ends. What they match is thrown away.
- A subscriber that is slower than the signals has a mailbox that grows, as with any message.

### 3.7 In erlang-dbus

The proxy of the bus no longer logs the signals that it receives. It is a subscriber of the
connection, so it sees those of all the others, and has nothing to say of them.

## 4. Checked against the model

1. **Repository and layer.** A subscription by a contract is ex_dbus's. Match rules, delivery and the
   log of the bus proxy are erlang-dbus's. The delivery of erlang-dbus does not change.
2. **Specification.** "Match Rules" for `sender`, `path`, `interface`, `member` and `arg0`; "Message
   Bus Messages" for `NameOwnerChanged` and `GetNameOwner`; "org.freedesktop.DBus.Properties" for
   `PropertiesChanged`.
3. **Public API.** New: `subscribe/3`, `watch/2` and `unsubscribe/2` of `DBus.RemoteObject`, and the
   messages of §3.2. Nothing is changed or removed.
4. **Processes and delivery.** One more process for each connection. It waits for the bus, 5 seconds
   at most for each request, and delivers no signal meanwhile. A subscriber that is slow or dies does
   nothing to the others.
5. **Wire.** No new type. The types of changed properties are read with `DBus.Message.typed_args/1`.
6. **The chain.** The task of §3.7 first, taken with `mix deps.update dbus`.
7. **Failure.** §3.1 for the errors, §3.5 for the connection, §3.4 for a forged signal.
8. **Tests and docs.** §6.

## 5. Prior art

Read on 2026-12-19 in the sources of zbus (`proxy/mod.rs`), GDBus (`gdbusconnection.c`) and dbus-fast
(`proxy_object.py`), and in the manual of sd-bus (`sd_bus_match_signal`).

| Question | What they do | Taken |
|---|---|---|
| The sender of a well-known name | zbus, GDBus and dbus-fast follow `NameOwnerChanged`, ask `GetNameOwner`, and compare | the same |
| A service that is not there | zbus and GDBus subscribe, and its signals come once it is | the same |
| The rule | dbus-fast: one for each interface of an object. sd-bus and zbus: one for each signal | one for each signal |
| The life of a subscription | zbus: that of the stream. sd-bus: that of the slot. GDBus: until it is ended | that of the process |
| After unsubscribing | GDBus: no callback once the function has returned | the same, mailbox included |
| A property that changed | zbus: a stream for each property, and a cache | one message for each signal, and no cache |

## 6. Tests and checks

| Test file | Shows |
|---|---|
| `test/dbus/remote_signals_test.exs` | on a bus: below |
| `test/example_test.exs` | the code of the README, against `examples/hello.exs` in another program |

On a bus, where the service and the client have a connection each:

- **a subscribed process receives the signal of the example service, with its arguments**;
- **it is told when a property changes**, with the value, after a `Set` and after
  `properties_changed/2`; `:invalidates` gives the name;
- **after unsubscribing, the bus answers `MatchRuleNotFound` to the removal of the rule**, and the
  first message received is that of another subscription, for a signal emitted later;
- **two processes with different subscriptions each receive their own only**, and two with the same
  one both receive it, also once one of them has left;
- a signal that another connection sends with the same path, interface and name is not received,
  broadcast or not, nor is one after a forged `NameOwnerChanged`;
- a subscription made before the service starts receives its signals, and those of the next owner;
- a subscriber that dies leaves no rule;
- a connection that is lost gives `:DOWN`, and subscribing again at once works;
- a signal of other types than the contract is left out, and a property of another type is in
  `invalidated`;
- the file descriptors attached to a signal are closed;
- each error of §3.1.

Those in bold are the *Done when* of #9. What must not arrive is sent before something that must.

Every task of ex_dbus passes `mix compile --warnings-as-errors`, `mix format --check-formatted`,
`dbus-run-session -- mix test`, `mix credo --strict`, `mix dialyzer` and
`mix docs --warnings-as-errors`. That of erlang-dbus passes `make checks` and
`dbus-run-session -- make tests`.

Documentation: `DBus.RemoteObject`, and `DBus`, which lists its processes; the README, with the
client of §3.5; `usage-rules.md`, where receiving signals leaves "Not there" and the file stays within
150 lines; the API design; [coding agents](coding-agents.md); and the `client-api` skill in
erlang-dbus.

## 7. Departures

1. **The issue leaves out following the owner of a well-known name.** The owner is followed inside of
   the library, since a signal cannot be told from a forged one without it. What stays out is telling
   the application.
2. **The issue asks to wrap the match rules.** It is done.
3. **[Signals](signals.md), §3.4, says that a client that has the reply of a `Set` has been told
   already.** It holds on the wire, and no longer for a subscriber (§3.4). The sentence is corrected.

## 8. Decided on review

The questions this plan left open, as answered on 2026-12-19.

1. **A subscription ends with its connection, and the subscriber is told** (§3.5). Not taken:
   subscribing again for it, on the next connection. It spares a clause in each subscriber, but
   signals are lost all the same, and the subscriber has to be told in any case, to read again what
   it keeps.
2. **A process is between the connection and the subscriber, at the price of the order with
   replies** (§3.4). Not taken: each subscriber gets every signal of its connection, and filters with
   a function that the library gives. The order is kept, but each `handle_info/2` has to call it, and
   to close file descriptors.

## 9. Tasks

Workstream `11 — ex_dbus: client API`, and one task of erlang-dbus's workstream 6. Number 11.10 is
taken by a draft on the lists in a variant.

| Task | Outcome | Requires |
|---|---|---|
| 6.22 (erlang-dbus) | The signals that a connection receives are not written in the log (§3.7) | none |
| 11.11 | A process receives the signal of a remote object that it subscribed to, and nothing else: `DBus.Signals`, `subscribe/3`, `unsubscribe/2` (§3.1 to §3.6) | 6.22 |
| 11.12 | A process is told when the properties of a remote object change: `watch/2` (§3.2) | 11.11 |
| 11.13 | The README and the usage rules show a client that receives signals; #9 is closed (§6) | 11.12 |
