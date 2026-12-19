# Rules for coding agents, shipped with the package

**Feature:** [erlang-dbus#112](https://github.com/jeanparpaillon/erlang-dbus/issues/112)
**Repository:** ex_dbus. The part of erlang-dbus is in
[its own document](https://github.com/jeanparpaillon/erlang-dbus/blob/master/docs/coding-agents.md),
and the order of the two in
[the plan](https://github.com/jeanparpaillon/erlang-dbus/blob/master/docs/plans/usage-rules.md)
**State:** agreed on 2026-12-19, in tasks 13.1 and 13.2
([#39](https://github.com/jeanparpaillon/ex_dbus/issues/39) and [#40](https://github.com/jeanparpaillon/ex_dbus/issues/40))
**Baseline:** `next` at `fd5d36c`, usage_rules 1.3.1, ex_doc 0.40.5

A package may ship a file, `usage-rules.md`, that tells a coding agent how to use it.
[usage_rules](https://usage-rules.hexdocs.pm/readme.html) gathers those of the dependencies of a
project into its `AGENTS.md` or `CLAUDE.md`. This is the design of that file for `ex_dbus`.

## 1. Goal

```elixir
# mix.exs of an application, with {:usage_rules, "~> 1.3", only: :dev}
usage_rules: [file: "AGENTS.md", usage_rules: [:ex_dbus]]
```

After `mix usage_rules.sync`, an agent that is asked to expose the application on D-Bus writes a
contract, a server and a service. It does not write for `ex_dbus` 0.1, which is what Hex has and
has nothing in common with this one.

It works today from a git dependency: usage_rules reads the directory of the dependency, wherever it
comes from. Publishing on Hex is not needed, and stays undecided.

Out of scope: a dependency on usage_rules, and the guides for people.

## 2. What was found

Tried with copies of both repositories, and a new project that depends on this one.

- **The rules of `dbus` do not come with those of `ex_dbus`.** Only the dependencies that a project
  lists itself are read. So this file says what its reader needs of the values of erlang-dbus.
- `mix docs --warnings-as-errors` passes today. With the file among the `extras`, it fails on a
  function that does not exist, and on a module that is hidden.
- CI does not run it: ex_doc is a dependency of `:dev` only, and CI runs in `:test`.
- A fenced block of code is checked by nothing. `test/example_test.exs` already compares those of the
  README with `examples/hello.exs`.

## 3. Design

### 3.1 One file

`usage-rules.md`, at the root, in the `files` of the package and in the `extras` of the
documentation. No sub-rules and no skills: who takes the rules of all their dependencies gets
everything anyway, and usage_rules makes a skill of the file for who asks.

At most 150 lines, code included. A line stays if an agent gets it wrong without it. No relative
link: the file is read from another project.

### 3.2 What it says

| Subject | The rule |
|---|---|
| Version | `DBus.Schema`, `DBus.Router` and the `ExDBus` modules are the previous API. Nothing of it works here |
| The layers | The contract has no path and no handler, the server has no name and no path, the service has no handler. One process for each object |
| Starting | `{DBus, [:session]}`, then the service with `bus: :session`, in the tree of the application |
| Formatting | `import_deps: [:ex_dbus]` in `.formatter.exs` |
| Handlers | Arguments and replies are lists, `["Hi Ada"]` and not `"Hi Ada"`. A handler never states a type |
| What is answered already | `Introspectable`, `Properties` and `Peer`, and the calls that do not fit the contract. Never declare those interfaces, nor write a clause for an unknown method |
| Errors | `{:error, name, text, state}`, or raise a `DBus.Error` |
| Slow work | `{:noreply, state}`, then `DBus.Server.reply/2` from a task. A slow handler holds its object |
| Signals | `DBus.Server.emit/3` and `properties_changed/2`, from the process of the server only. Match on `:ok`: what does not fit is not sent |
| The name | Requested last, by the service. Never with `DBus.Bus` as well. `when_taken:` and `notify:` for what happens next |
| Variants | `DBus.Message.dbus_variant/1` states the type. A bare string in a variant goes as an array of bytes |
| Tests | `DBus.Server.Testing`, without a bus |
| Calling a service | Through its contract, with `DBus.RemoteObject`, in the process that waits. An object that calls itself waits for itself |
| Not there | Receiving signals through a contract ([#9](https://github.com/jeanparpaillon/ex_dbus/issues/9)), `ObjectManager`, objects added at run time. Say so rather than invent it |

The row on calling a service is written with 13.2, when `DBus.RemoteObject` is there
([client.md](client.md)). Until then, "Not there" says that a call is built with
`DBus.Message.method_call/3` and sent with `DBus.RPC.call/3`.

Then the four blocks of `examples/hello.exs`.

### 3.3 What keeps it true

- **The names.** CI runs `mix docs --warnings-as-errors`, with `MIX_ENV=dev`, on one line of its
  matrix. It checks the rest of the documentation too, which CI does not do today.
- **The code.** The test that compares the README with `examples/hello.exs` compares this file too.
  The example runs on a bus in CI.
- **The rest is prose.** A task that changes what the README tells an application to write changes
  this file too. #9 is the next one.

## 4. Checked against the model

1. **Repository and layer.** A file of the package. No module of `lib/` changes.
2. **Specification, public API, processes, wire.** Nothing changes.
3. **The chain.** Nothing is needed of erlang-dbus, and `mix.lock` does not move.
4. **Failure.** A rule that is wrong is worse than none, for an agent follows it: hence §3.3.
5. **Tests and docs.** §3.3.

## 5. Tasks

A new workstream, **13 — ex_dbus: usage rules**. Each task passes
`mix compile --warnings-as-errors`, `mix format --check-formatted`, `dbus-run-session -- mix test`,
`mix credo --strict`, `mix dialyzer` and `mix docs --warnings-as-errors`.

| Task | Outcome | Requires |
|---|---|---|
| 13.1 | `usage-rules.md` says how to serve an object, and CI fails when it names a function that does not exist or shows other code than the example (§3.1 to §3.3) | none |
| 13.2 | The rules say how to call a service, and the README how to give them to an agent | 13.1, and 8.24 and 11.5, which edit the README; 11.5 completes the client |
