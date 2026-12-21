# Rules for coding agents, shipped with the package

**Feature:** [erlang-dbus#112](https://github.com/jeanparpaillon/erlang-dbus/issues/112)
**Repository:** ex_dbus. The part of erlang-dbus is in
[its own document](https://github.com/jeanparpaillon/erlang-dbus/blob/master/docs/coding-agents.md)
**State:** in place since [#39](https://github.com/jeanparpaillon/ex_dbus/issues/39) and
[#40](https://github.com/jeanparpaillon/ex_dbus/issues/40), tried with usage_rules 1.3.1

A package may ship a file, `usage-rules.md`, that tells a coding agent how to use it.
[usage_rules](https://usage-rules.hexdocs.pm/readme.html) gathers those of the dependencies of a
project into its `AGENTS.md` or `CLAUDE.md`. This is the design of that file for `ex_dbus`.

## 1. Goal

```elixir
# mix.exs of an application, with {:usage_rules, "~> 1.3", only: :dev}
usage_rules: [file: "AGENTS.md", usage_rules: [:ex_dbus]]
```

After `mix usage_rules.sync`, an agent that is asked to expose the application on D-Bus writes a
contract, a server and a service, and calls another program through a contract too. It does not
write for `ex_dbus` 0.1, which is what Hex has and has nothing in common with this one.

It works from a git dependency: usage_rules reads the directory of the dependency, wherever it comes
from. Publishing on Hex is not needed, and stays undecided.

usage_rules reads only the dependencies that a project lists itself, so the rules of `dbus` do not
come with those of `ex_dbus`. This file says what its reader needs of the values of erlang-dbus.

Out of scope: a dependency on usage_rules, and the guides for people. `dbus` is the only dependency
at run time here, so for work on this library one line in a `CLAUDE.md`, `@deps/dbus/usage-rules.md`,
does the same without igniter, req and what they bring.

## 2. Design

### 2.1 One file

`usage-rules.md`, at the root, in the `files` of the package and in the `extras` of the
documentation. No sub-rules and no skills: who takes the rules of all their dependencies gets
everything anyway, and usage_rules makes a skill of the file for who asks.

At most 150 lines, code included. A line stays if an agent gets it wrong without it. No relative
link: the file is read from another project.

### 2.2 What it says

| Subject | The rule |
|---|---|
| Version | `DBus.Schema`, `DBus.Router` and the `ExDBus` modules are the previous API. Nothing of it works here |
| The layers | The contract has no path and no handler, the server has no name and no path, the service has no handler. One process for each object |
| Starting | `{DBus, [:session]}`, then the service with `bus: :session`, in the tree of the application. With a name, for a library: a bus starts once in a VM |
| Formatting | `import_deps: [:ex_dbus]` in `.formatter.exs` |
| Handlers | Arguments and replies are lists, `["Hi Ada"]` and not `"Hi Ada"`. A handler never states a type |
| What is answered already | `Introspectable`, `Properties` and `Peer`, and the calls that do not fit the contract. Never declare those interfaces, nor write a clause for an unknown method |
| Errors | `{:error, name, text, state}`, or raise a `DBus.Error` |
| Slow work | `{:noreply, state}`, then `DBus.Server.reply/2` from a task. A slow handler holds its object |
| Signals | `DBus.Server.emit/3` and `properties_changed/2`, from the process of the server only. Match on `:ok`: what does not fit is not sent |
| The name | Requested last, by the service. Never with `DBus.Bus` as well. `when_taken:` and `notify:` for what happens next |
| Variants | `DBus.Message.dbus_variant/1` states the type. A bare string goes as a string, so bytes need their type, and an integer too. A bare list or map is refused |
| Tests | `DBus.Server.Testing`, without a bus |
| Calling a service | Through its contract, with `DBus.RemoteObject`, in the process that waits. An object that calls itself waits for itself. |
| Receiving signals | `subscribe/3` and `watch/2` of `DBus.RemoteObject`, and the three messages that they give. No match rule by hand. Watch first, then read. Both end with the connection ([receiving signals](receiving-signals.md)) |
| File descriptors | A handler closes none, and copies one that it keeps. Who calls closes what it receives ([file descriptors](file-descriptors.md)) |
| Not there | `ObjectManager`, objects added at run time, a contract read from XML. Say so rather than invent it |

The rule on calling a service has the code of the README that makes a call, reads and writes a
property, and looks at an error ([client.md](client.md)). The file ends with `examples/hello.exs`.

### 2.3 What keeps it true

- **The names.** CI runs `mix docs --warnings-as-errors`, with `MIX_ENV=dev`, on one line of its
  matrix. It checks the rest of the documentation too.
- **The code.** Nothing reads a fenced block, neither ex_doc nor usage_rules.
  `test/example_test.exs` compares those of this file with the README and with
  `examples/hello.exs`, which it runs on a bus.
- **The rest is prose.** A task that changes what the README tells an application to write changes
  this file too.

## 3. Checked against the model

1. **Repository and layer.** A file of the package. No module of `lib/` changes.
2. **Specification, public API, processes, wire.** Nothing changes.
3. **The chain.** Nothing is needed of erlang-dbus, and `mix.lock` does not move.
4. **Failure.** A rule that is wrong is worse than none, for an agent follows it: hence §2.3.
5. **Tests and docs.** §2.3.
