# Names: a service keeps its name, or knows that it lost it

**Feature:** [#6](https://github.com/jeanparpaillon/ex_dbus/issues/6),
part of the story [#1](https://github.com/jeanparpaillon/ex_dbus/issues/1)
**Repositories:** ex_dbus, and one task in erlang-dbus
**State:** agreed on 2026-12-19. §8 has the decisions.
Baseline: ex_dbus `next` at `53f550f`, erlang-dbus `next` at `320ce9e`

This is the design of F3.3 and F3.4 in [the API design](api-design.md). It builds on
[method calls](method-calls.md), §3.7 and §3.8. §7 says where it departs from them.

## 1. Goal

```elixir
defmodule Hello.Service do
  use DBus.Service, name: "org.example.Hello", allow_replacement: true

  object "/org/example/Hello", Hello.Server
end

children = [
  {DBus, [:session]},
  # Told when the name comes and goes.
  Hello.NameWatcher,
  # As `hello --replace` would start it.
  {Hello.Service, bus: :session, replace_existing: true, notify: Hello.NameWatcher}
]
```

- The application says what happens when the name is taken: the service stops, or waits for
  the name.
- It is told when the service gets the name, waits for it, or loses it to another program.
- The service gives its name back when it stops.
- A service may have no name, or one that is only known when it starts.

Out of scope, each with its owner:

| What | Where |
|---|---|
| Bus activation (`.service` files), the policy files of the system bus | not planned |
| Following the names of other programs (`NameOwnerChanged`) | [#8](https://github.com/jeanparpaillon/ex_dbus/issues/8) and [#9](https://github.com/jeanparpaillon/ex_dbus/issues/9), built since ([receiving signals](receiving-signals.md)) |
| A bus that takes time to come back (§3.6) | [erlang-dbus#105](https://github.com/jeanparpaillon/erlang-dbus/issues/105) and [#54](https://github.com/jeanparpaillon/ex_dbus/issues/54), built since |

## 2. What is there

Probed on 2026-12-19 with three connections on a private `dbus-daemon`.

- **The four replies of `RequestName` are told apart** by `DBus.Bus.request_name/3`. The
  service asks with `do_not_queue`, so its name is never queued.
- **A connection that is lost already comes back with its objects and its name**: the service
  stops, and its supervisor starts it again. `service_test.exs` has the test. This is the
  third line of the *Done when*, and the changes below must keep it true.
- **`NameAcquired` and `NameLost` need no match rule.** The bus addresses them to the
  connection, and `DBus.Connection.subscribe/1` is enough to receive them. erlang-dbus needs
  nothing more for that.
- **`NameAcquired` comes before the reply of `RequestName`.** A process that subscribes after
  its request may miss a signal.
- **Anybody can send a `NameLost`.** The bus delivers one from another program, with the same
  path, interface and member. Only its sender tells it from a real one: the bus writes that
  field, and it is `org.freedesktop.DBus` for its own signals alone.
- **An owner that is replaced goes to the second place of the queue**, and gets the name back
  when the other one leaves. With `do_not_queue` it leaves the queue for good.
- **The name of a service that stops stays with the connection.** Callers get `UnknownObject`,
  and no other program can have the name. `ReleaseName` gives it back, and leaves the queue as
  well. `dbus_bus` does not have it.
- **Nothing gives the unique name of a connection**, by which a service without a name is
  reached. `dbus_bus` knows it and does not say it.

Probed with a supervisor alone, since what it does with each reason decides what "stop" means:

| The service | and stops with | The supervisor |
|---|---|---|
| is `:permanent`, as today | `{:shutdown, {:name_lost, name}}` | starts it 3 times, finds the name taken each time, and stops |
| is `:transient` | `{:shutdown, {:name_lost, name}}` | leaves it stopped |
| is `:transient` and `significant: true` | `{:shutdown, {:name_lost, name}}` | stops, with `auto_shutdown: :any_significant` |
| is `:transient` | `{:shutdown, {:connection_down, reason}}`, as today | leaves it stopped: it never comes back |
| is `:transient` | `{:connection_down, reason}` | starts it again |

## 3. Design

### 3.1 Options

Each is given to `use DBus.Service`, to `start_link/1`, or to both. The one given at start
wins: a command line has `--replace`, and the name of a tray icon has the pid of its program.

| Option | Default | |
|---|---|---|
| `name:` | none | the name to request. Without one, §3.5 |
| `when_taken:` | `:stop` | what to do while another program has the name: `:stop`, or `:wait` for it |
| `allow_replacement:` | `false` | another program may take the name from this one |
| `replace_existing:` | `false` | take the name from its owner, if it allows that |
| `notify:` | none | who is told (§3.3): a pid, or the registered name of a process |

`when_taken:` is one option for two moments, the start and the loss, because it is one flag on
the bus: `:stop` is `do_not_queue`.

`bus:` is still given at start only. An option that does not exist, or with a wrong value, is a
`CompileError` in `use` and an `ArgumentError` at start. So is, at start only, an option about
the name for a service that has none: `use` cannot tell.

### 3.2 What the service does

It starts its objects, then subscribes to its connection, then requests the name.

| The bus | `when_taken: :stop` | `when_taken: :wait` |
|---|---|---|
| gives the name | it runs | it runs |
| says that it is taken | the start fails, `{:name_taken, name}`, as today | it runs, and waits |
| gives it later | cannot happen | it is told |
| gives it to another | it stops, `{:shutdown, {:name_lost, name}}` | it runs, and waits again |

A service that waits serves its objects: they are ready when the name comes, and they answer
meanwhile to who has the unique name.

A service that stops because it lost its name **is not started again**. It would find the name
taken, or take it back with `replace_existing: true` from a program that then does the same.
`child_spec/1` says `restart: :transient` for that (§2). An application that is to end with its
name has OTP for it:

```elixir
children = [
  {DBus, [:session]},
  Supervisor.child_spec({Hello.Service, bus: :session}, significant: true)
]

Supervisor.start_link(children, strategy: :one_for_one, auto_shutdown: :any_significant)
```

For the service to come back after its connection, its reason is then
`{:connection_down, reason}`, without `:shutdown`. The log shows it as a crash, with the one of
the connection.

### 3.3 Who is told

The process of `notify:` receives `{:dbus_name, name, event}`:

| `event` | When |
|---|---|
| `:acquired` | the service has the name: at its start, or after it waited |
| `:queued` | it starts and another program has the name, for which it waits |
| `:lost` | another program took the name. With `:wait`, the service is in the queue again |

- It is a message, and not a callback of the service: the process of a service is shared by its
  objects, and runs no code of the application
  ([the API design](api-design.md#decisions), decision 2).
- The message for the start is sent before `start_link/1` returns, and `:lost` before the
  service stops.
- `:lost` is for a name that went to another program. A service that stops for another reason
  sends nothing, and one that is started again sends `:acquired` or `:queued` again.
- A name that is not registered at that moment gets nothing, and the service goes on.

`:queued` and `:lost` are logged too, as warnings, with or without `notify:`. A service that
waits looks like one that works.

### 3.4 Signals of the bus

The service handles a signal when all of this holds: its sender, its path and its interface are
those of the bus, its member is `NameAcquired` or `NameLost`, and its argument is the name of
the service. It then compares it with what it knows: a `NameAcquired` for a name that it has is
the one that came before the reply of its request, and says nothing new.

A subscriber receives every signal of the connection, with file descriptors of its own. The
service closes them, whatever the signal.

Only a service with a name subscribes.

### 3.5 A service without a name

`use DBus.Service`, without `name:`, serves its objects and requests nothing. Its clients know
it by the unique name of its connection, which `DBus.Bus.unique_name/1` gives:

```elixir
unique = DBus.Bus.unique_name(DBus.get_proxy(:session))
```

It is another one after each connection. The application gives it to its clients, for instance
by calling one of them: the bus then says who calls.

### 3.6 Stopping

A service that stops while its connection stays, whatever the reason, releases its name first,
and stops its objects after. The bus gives the name to the next program of the queue, if any.
The callers that come after get `ServiceUnknown`, or the other program, in place of
`UnknownObject`.

The calls that came before are answered. A server does not trap exits, and its supervisor would
end it in the middle of a handler. So the service first asks each one to finish with the calls
that it has, and waits for 5 seconds at most, all of them together. A call whose handler put its
reply off is not waited for: nothing keeps track of it.

A service that is killed releases nothing, as `terminate/2` does not run. The connection keeps
the name, and the service finds it when it is started again, as today.

A lost connection is as [method calls](method-calls.md), §3.8, has it: the service is started
again at once, and a bus that takes time to come back stops the supervisors.

With `reconnect: true`, erlang-dbus makes the connection again when the bus is back, and the
service waits for it ([#54](https://github.com/jeanparpaillon/ex_dbus/issues/54)):

- **The process of the service stays**, so that its supervisor counts nothing. It stops its
  servers, whose exports went with the connection, and does all of its start again when
  `DBus.watch/1` tells it of the next one. Not taken: something above the service that starts it
  with each connection. It would be one more process to put in the tree of the application, for a
  service that does nothing else meanwhile.
- **A name that is taken by then is as at a start**: the service stops, or waits with `:wait`.
- **`DBus.Tree` and `DBus.Signals` are not started without a connection**: they answer `:ignore`.
- **A subscription ends with the connection, as without the option**
  ([receiving signals](receiving-signals.md), §3.5), and `DBus.watch/1` tells the subscriber when
  to ask for it again.

### 3.7 Limit

A name belongs to the connection, and not to a service. Two services with one name on one
connection both start, as today, and the first that stops takes the name from the other. That
one is told, as for any loss. Nothing is done to prevent it.

## 4. Checked against the model

1. **Repository and layer.** `ReleaseName` and the unique name are the bus proxy's, so
   erlang-dbus's, and ex_dbus wraps them. The policy is the service's.
2. **Specification.** "Message Bus Messages", `RequestName` and `ReleaseName`. A
   request that is queued is not an ownership, and only its reply says so: §3.3 reports it.
   `replace_existing` is used at the time of the request, and not kept by the bus, "to avoid an
   infinite loop" between two programs that have both flags. A service that would be started
   again after a loss would make that loop.
3. **Public API.** erlang-dbus: two functions added to `dbus_bus`, which 1.0.0 allows. ex_dbus:
   the options of §3.1, the messages of §3.3, `DBus.Bus.release_name/2` and `unique_name/1`.
   Changed: `restart:` in `child_spec/1`, and the reason of a service whose connection ended.
4. **Processes and delivery.** The service subscribes to its connection and makes its calls in
   its own process, as today. Its objects do not depend on it to answer. It waits for the bus at
   its start and at its stop, 5 seconds at most each time, and for its objects at its stop, 5
   seconds at most too.
5. **Wire.** Two methods and two signals of the bus, with one string each. Descriptors: §3.4.
6. **The chain.** 7.10 first, pushed on `next`, and 8.19 takes it with `mix deps.update dbus`.
7. **Failure.** §3.2 for a name that is taken, waited for or lost; §3.6 for the connection. A
   release that fails is logged, and the service stops.
8. **Tests and docs.** §6.

## 5. Prior art

Read on 2026-12-19 in the current sources of GDBus (`gio/gdbusnameowning.c`) and zbus
(`connection/mod.rs`), and in the manual of sd-bus (`sd_bus_request_name`).

| Question | What they do | Taken |
|---|---|---|
| Taken at the start | zbus: an error, unless the caller asks to queue. sd-bus: the same, with `SD_BUS_NAME_QUEUE`. GDBus: the *name lost* callback, queued or not | an error, unless `:wait` |
| A request that is queued | a reply of its own in zbus, 0 in sd-bus, a loss in GDBus | an event of its own |
| Losing the name | a callback in GDBus; a stream of signals in zbus; a signal to subscribe to in sd-bus. The objects stay in all three | an event, and the service stops or waits |
| A forged signal | GDBus compares the sender, the path and the interface | the same |
| Signals older than the reply | zbus leaves them out, by their position | the state of §3.4 |
| Giving the name back | `g_bus_unown_name`, `release_name`, `sd_bus_release_name`: on request | when the service stops |

## 6. Tests and documentation

**7.10** in erlang-dbus: `dbus_bus_SUITE` has the three replies of `ReleaseName`, a waiting
connection that gets a released name, and the unique name compared with the one that the bus
gives for the owner of a name.

In ex_dbus, `test/dbus/names_test.exs`, where the client of `DBus.BusCase` is the other
instance:

- **a name that is taken fails the start, or is waited for and told when it comes**, by
  `when_taken:`;
- **a service whose name is replaced is told that it lost it**, then stops and is not started
  again, or gets the name back when the other one leaves;
- **a service with no name answers a call to its unique name**;
- a `NameLost` that the client forges changes nothing: the first event received is that of a
  real one, sent after it;
- a service that stops gives its name to the one that waits, and a call under way is answered;
- a service that is killed finds its name again;
- a name given at start is the one requested;
- the descriptors of a signal sent to the connection are closed.

**A connection that is lost comes back with the objects and the name** is in `service_test.exs`,
and stays as it is, under the new `restart:`. A second case has a service that waits.

Those in bold are the *Done when* of #6.

Every task passes `mix compile --warnings-as-errors`, `mix format --check-formatted`,
`dbus-run-session -- mix test`, `mix credo --strict`, `mix dialyzer` and
`mix docs --warnings-as-errors`; in erlang-dbus, `make checks`, `make tests` and `make example`
under `dbus-run-session`.

Documentation: `DBus.Service` and `DBus.Bus`; a section of the README on the name, and the row
on it out of "Not there yet".

## 7. Departures

1. **A message, and not a callback**, where F3.3 says a callback (§3.3).
2. **A service whose name is lost is not started again**, where the issue leaves it to the
   supervisor, and `child_spec/1` becomes `:transient` (§3.2).
3. **The reason of a service whose connection ended loses its `:shutdown`**, where
   [method calls](method-calls.md), §3.8, has it.

## 8. Decided on review

The questions this plan left open, as answered on 2026-12-19.

1. **The application is told by a message** to the process of `notify:` (§3.3). Not taken: a
   callback in the module of the service, which would run code of the application in the process
   that owns the name.
2. **A service that lost its name with `:stop` stays stopped**, and the application ends with it
   if it says so (§3.2). Not taken: keeping `restart: :permanent`, with which the supervisor of
   the application stops after 3 attempts.
3. **A bus that takes time to come back is not waited for here** (§3.6). It is for the connection
   to try again: [erlang-dbus#105](https://github.com/jeanparpaillon/erlang-dbus/issues/105), built since. [Method calls](method-calls.md), §8, left this to #6.

## 9. Tasks

Workstream `8 — ex_dbus: server API`, and one task of erlang-dbus's workstream 7.

| Task | Outcome | Requires |
|---|---|---|
| 7.10 (erlang-dbus) | `dbus_bus:release_name/2` gives a name back, and `dbus_bus:unique_name/1` says who the connection is (§2) | none |
| 8.19 | A service gives its name back when it stops: the pin, `DBus.Bus.release_name/2` and `unique_name/1`, `terminate/2` (§3.6) | 7.10 |
| 8.20 | A service has the name it is given at start, or none: the options in both places, their checks (§3.1, §3.5) | 8.19 |
| 8.21 | A service waits for its name or stops without it, and the application is told: `when_taken:`, the two flags, `notify:`, the signals, `restart:` and the reasons (§3.2 to §3.4) | 8.20 |
| 8.22 | The README says how a service has its name; #6 is closed (§6) | 8.21 |
