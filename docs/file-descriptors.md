# File descriptors: a method takes or returns one through the contract

**Feature:** [#41](https://github.com/jeanparpaillon/ex_dbus/issues/41),
part of the story [#1](https://github.com/jeanparpaillon/ex_dbus/issues/1)
**Repository:** ex_dbus. One bug of erlang-dbus is to be fixed beside it (§6)
**State:** agreed on 2026-12-19, and built in tasks 11.6 to 11.8. §7 has the decisions.
Baseline: ex_dbus `next` at `33d7a1e`, which pins erlang-dbus at `189377f`

## 1. Goal

```elixir
login = DBus.RemoteObject.new(:system, "org.freedesktop.login1", "/org/freedesktop/login1")

{:ok, lock} = Login.Interface.inhibit(login, "sleep", "Backup", "Copying the files", "delay")
# … the machine does not go to sleep before the copy is done
:ok = :dbus_fd.close(lock)
```

`Inhibit` is declared as any other method, with `arg "lock", "h", :out`. A server takes and returns
descriptors in the same way.

Out of scope: descriptors in signals and in properties, which a contract refuses; and one inside of a
variant, whose type the contract does not know.

## 2. What was there

- On the wire, an `h` is an index in the list of descriptors that goes with the message. A
  handler got that index, read the descriptor with `DBus.Message.fd/2`, and closed it.
- A handler could not return a descriptor, nor a client call such a method through the contract.

Tried on 2026-12-19, on a private bus:

| Case | What happened |
|---|---|
| A descriptor that is closed is sent | `{:error, :ebadf}`, nothing is sent, and the connection goes on |
| 17 descriptors are sent | `{:error, {:marshal, {:too_many_fds, 17}}}`, the same |
| The index of a call has no descriptor behind it | the bus lets it through, and the handler gets it |
| One descriptor is sent twice in a message | two descriptors arrive |
| The caller ends before the reply, which brings a descriptor | **it stays open**: one more for each call |

## 3. Design

### 3.1 The value of an `h` is the descriptor

Never the index, on either side, and at any depth: in an array, a structure or a dictionary. The
library writes and reads the indexes, in one internal module that walks the values with their types.

- **Sending:** each `h` adds its descriptor to the list, also when it is there already, so that each
  one that arrives can be closed on its own. A value that does not fit its type is left for
  erlang-dbus to refuse, as `{:marshal, reason}`.
- **Receiving:** two `h` may have the same index. For a client, the second gets a duplicate, or a
  program that closes both would close one number twice, which may be another file by then. A handler
  closes nothing (§3.2), and gets the same number twice.
- **Descriptors that no `h` of the contract stands for are closed at once.** That includes one inside
  of a variant.
- **An index without a descriptor** never reaches the application (§3.2, §3.3).

A method without any `h` costs nothing more: its values are not walked.

### 3.2 A server: the handler closes nothing

```elixir
def handle_method("Open", [name], _call, state) do
  {:ok, fd} = :dbus_fd.dup(state.files[name])
  {:reply, [fd], state}
end
```

**What a handler is given, and what it returns, the library closes**, once the answer is sent. It does
so too when the handler refuses the call, raises, exits or throws, when the reply does not fit the
contract, and when the caller asked for no reply.

- To keep a descriptor that came with a call, the handler keeps a copy: `:dbus_fd.dup/1`. So does one
  that returns `{:noreply, state}` and hands the descriptor to a task.
- To return one that it goes on using, it returns a copy. The descriptor of a socket,
  `:socket.getopt(socket, {:otp, :fd})`, is always such a one: the VM uses it.
- To return one that came with the call is fine: it is closed once.
- In values that do not fit the contract, only what is in the place of an `h` is known to be a
  descriptor. What a handler returns beyond the last type, or not in a list, is not closed.
- `call.message` has no descriptor any more, so `DBus.Message.fd/2` finds none.

A call with an index that has no descriptor gets `InvalidArgs`, and no handler sees it.

`DBus.Server.reply/2` is a function, and follows the rule of functions: **what is given to it stays
the caller's**, who closes it when it returns. After `{:reply, values, state}` there is no such moment,
which is why the library does it there.

### 3.3 A client: it closes what it receives

| | Whose it is |
|---|---|
| A descriptor given to a call | the caller's, before and after. The service gets a copy |
| One that a call returned | the caller's, who closes it with `:dbus_fd.close/1` |

Nothing closes it when the process ends: it is a number, as in erlang-dbus. The documentation says so,
since `Inhibit` holds its lock for as long as the descriptor is open.

The contract has a function for these methods. `h` is `:dbus_fd.fd()` in its spec. The error
`{:unix_fd, name}` goes, and there are three others:

| `{:error, reason}` | When |
|---|---|
| `{:unix_fd, :ebadf}` | a descriptor of the arguments is not open, and nothing was sent |
| `{:unix_fd, :unix_fd_not_negotiated}` | the bus does not carry descriptors, as over TCP, and nothing was sent |
| `{:bad_fd_index, index}` | the reply has an index without a descriptor. The method ran |

`{:unix_fd, reason}` also says why a duplicate could not be made (§3.1), as `:emfile` when too many files
are open. The method ran then.

**A call that fails leaves none open:** for the last one, as for `{:bad_reply, signature}`, the
descriptors of the reply are closed. Those of an error, and of a reply that comes after the timeout, are
closed by erlang-dbus already.

### 3.4 Tests without a bus

`DBus.Server.Testing.call/5` gives the handler the descriptors as they are, and returns those that it
returned. It closes none: they are the test's.

## 4. Checked against the model

1. **Repository and layer.** Values typed by a contract are ex_dbus's. The list of a message, its limit
   and `dbus_fd` are erlang-dbus's, and do not change.
2. **Specification.** "Summary of types", `UNIX_FD`, and the header field `UNIX_FDS`.
3. **Public API.** What changes for who serves a method with an `h` today: the argument is the
   descriptor, and the handler must no longer close it. Nothing of this API is on Hex.
4. **Processes.** The server closes after it has sent: `DBus.Connection.reply/3` returns once the
   message is written. A server that is killed while it handles a call closes nothing.
5. **Wire.** §3.1. At most 16 descriptors go with a message.
6. **The chain.** Nothing here waits for erlang-dbus (§6).
7. **Failure.** §3.2 and §3.3.
8. **Tests.** §5.

## 5. Tests

On a bus, with one end of a pair of sockets. The other end reads `:closed` only once every copy is
closed, so a test sees a leak without waiting:

- **a generated function sends a descriptor, and the server writes to it**;
- **a generated function returns a descriptor, and the test reads from it**;
- **for each failure, none is left open**: the handler refuses, raises, throws or returns what does not
  fit; a reply of other types; a reply with a wrong index; a timeout; no reply asked for;
- a descriptor given to a call, or to `DBus.Server.reply/2`, is open afterwards;
- a handler that kept a copy can use it after the call.

Those in bold are the *Done when* of #41. Without a bus: the walk, at any depth, with the same index
twice, an index too high, and values that do not fit.

Once by hand, with the code of the README: `Inhibit` of logind, where `systemd-inhibit --list` shows the
lock come and go.

Every task passes the checks of [client.md](client.md), §5.

## 6. The bug of erlang-dbus

A process that ends while it waits for a reply is still the one the connection sends it to, and the
descriptors of that reply stay open. It is in
[`dispatch_return/4`](https://github.com/jeanparpaillon/erlang-dbus/blob/e5a6864bf731735d156933480e9d54c919bc2666/src/dbus_connection.erl#L600),
and the same without ex_dbus. The fix is to close them when the caller is no longer alive. One that ends
just after the delivery still leaves them open, and nothing can be done about it.

It is [erlang-dbus#117](https://github.com/jeanparpaillon/erlang-dbus/issues/117). #41 does not wait for it, but
a test of this case does.

## 7. Decided on review

The questions this plan left open, as answered on 2026-12-19.

1. **A handler gets the descriptor, and closes nothing** (§3.2). It changes what `next` does today, where
   it gets the index and must close. There are three reasons: an exception can no longer leave a
   descriptor open, it is already the rule of `dbus_proxy` in erlang-dbus, and a handler that could
   return a descriptor but received an index would be a trap.
   Not taken: to leave the handler in charge of those it is given. A handler that raises would leave
   them open, and the third point of *Done when* would not hold for a server.
   What it costs: a handler that keeps a descriptor and forgets to copy it holds a number that may soon
   be another file.
2. **The bug of §6 is filed in erlang-dbus.**

## 8. Prior art

Read on 2026-12-19, in the manual of sd-bus and the sources of GLib and dbus-fast.

| Question | What they do | Taken |
|---|---|---|
| The value of an `h` | sd-bus: the descriptor. GDBus: the index, beside a list. dbus-fast: the descriptor, in its services | the descriptor |
| One that was received | sd-bus: the message's, to be duplicated to keep it. GDBus: the list gives a duplicate | sd-bus's, for a handler. A client has no message to hold, so it is its own |
| One that is sent | sd-bus, and the list of GDBus: duplicated, and the caller keeps its own | the same, for a function that is called |

## 9. Tasks

In workstream 11, `ex_dbus: client API`, each with #41 as its parent.

| Task | Outcome | Requires |
|---|---|---|
| 11.6 | A handler is given descriptors and returns them, and closes none (§3.1, §3.2, §3.4) | none |
| 11.7 | A method with a descriptor is called through its function, and a call that fails leaves none open (§3.3) | 11.6 |
| 11.8 | The README and the rules for coding agents say who closes what; #41 is closed | 11.7, and 13.2, which edits the same files |
