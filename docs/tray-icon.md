# The tray-icon example: an icon and its menu on the three layers

**Feature:** [#7](https://github.com/jeanparpaillon/ex_dbus/issues/7),
part of the story [#1](https://github.com/jeanparpaillon/ex_dbus/issues/1)
**Repository:** ex_dbus only
**State:** agreed on 2026-12-19, and implemented. §8 has the decisions.
Baseline: ex_dbus `next` at `90722ed`, which pins erlang-dbus at `189377f`

This is the design of F6.1 to F6.3 in [the API design](api-design.md). It adds nothing to the
library: it shows what the library does on an interface that others defined.

## 1. Goal

```sh
mix run --no-halt examples/tray_icon.exs
```

puts an icon in the tray of the desktop. Its menu has a check box, "Paused", which changes the
icon, and "Quit", which ends the program. A guide explains the program, and its code is that of
the example.

Out of scope:

| What | Where |
|---|---|
| Contracts read from the XML files that these interfaces ship as | F1.3, later |
| Calling the watcher, and hearing of its restarts, through a generated proxy | [#8](https://github.com/jeanparpaillon/ex_dbus/issues/8) and [#9](https://github.com/jeanparpaillon/ex_dbus/issues/9), built since ([receiving signals](receiving-signals.md)) |
| A library to write tray icons, with submenus and images | not planned |

## 2. What is there

- **The old example never worked as it is written**: it calls `RegisterStatusMotifierItem`. It is
  not compiled, and the modules that it uses are gone.
- **No module of the previous API is left in `lib/`.** 8.1 and 8.2 removed them. What remains is
  the example, and sections of three documents (§3.5).

Read in the sources of the hosts on 2026-12-19: Waybar, the AppIndicator extension of GNOME, and
the watcher of KDE Plasma.

- **An item needs no well-known name.** The three take the unique name of a connection, and then
  look at `/StatusNotifierItem`. They also take a path, for the connection that calls.
- **The watcher forgets its items when it restarts**: Waybar is reloaded, or the extension is
  disabled. An item that does not register again is gone.
- **GNOME shows no item that has no `Menu`**, and reads `Introspect` to know whether `Activate` is
  there.
- An item says that it changed with signals of its own (`NewIcon`), and not with
  `PropertiesChanged`.

Tried on 2026-12-19, with a draft of this example on a private bus. The host was a script that uses
`libdbusmenu`, the library by which Waybar reads menus.

- **The library lacks nothing.** The structures, the variants inside of variants, the signals and
  a service without a name work as they are.
- **The version that the menu declares decides how it is clicked.** At 3, `libdbusmenu` calls
  `EventGroup`: a menu without it opens, and nothing happens on a click. At 2, it calls `Event`, as
  GNOME always does, and the two `…Group` methods are not needed.
- The item comes back when the watcher restarts, and when its connection is killed.
- "Quit" ends the program with the status 0, and the bus says that the item is gone.

## 3. Design

### 3.1 One script

`examples/tray_icon.exs`, like `examples/hello.exs`, takes the place of `examples/dbus_tray_icon/`.
It has nothing to install, and the guide can show all of it.

| Module | Is |
|---|---|
| `Tray.ItemInterface` | the contract `org.kde.StatusNotifierItem` |
| `Tray.MenuInterface` | the contract `com.canonical.dbusmenu` |
| `Tray.Status` | the state of the application: paused or not |
| `Tray.Item` | the server of `/StatusNotifierItem` |
| `Tray.Menu` | the server of `/MenuBar` |
| `Tray.Service` | the two objects, with no name |
| `Tray.Registration` | who tells the watcher |

They are started in that order, after `DBus`, under a `:rest_for_one` supervisor.

### 3.2 The state is the application's

The icon and the menu show the same thing, and are two processes. Neither holds the state for the
other: `Tray.Status` does, and knows nothing of D-Bus. Each server subscribes to it in `init/1`, and
receives a message when it changes. `handle_info/2` then emits the signal:

| Server | Signal |
|---|---|
| `Tray.Item` | `NewIcon` and `NewToolTip`, after which the host reads the properties again |
| `Tray.Menu` | `ItemsPropertiesUpdated`, with the new state of the check box |

A click on the check box, or on the icon (`Activate`), only asks `Tray.Status` to change.

### 3.3 The contracts

They have what the hosts read or call, and not all that the interfaces define. `WindowId`, the
icons of attention and the overlays are left out: an item without them is accepted by the three
hosts.

The properties of the item are `emits_changed: false`, or `:const` for those that do not change:
no `PropertiesChanged` is sent for them, and the contract says so.

The menu declares the version 2, and has `Event` and `AboutToShow` without their `…Group` forms
(§2). The guide says why, since a 3 there breaks the clicks of one host and not of the other.

`Event` is answered before the click is acted on: "Quit" stops the VM, and the connection could go
before the reply.

### 3.4 The registration

`Tray.Registration` is a `DBus.Proxy`. It calls `RegisterStatusNotifierItem` with
`DBus.Bus.unique_name/1` when it starts, and each time `NameOwnerChanged` says that the watcher has
a new owner.

- It starts after the service, so the objects are there when the watcher reads them.
- It is not one of the two servers: the watcher may call the item before it answers, and a server
  that waits for the watcher would not reply.
- The call is made in a task, since a proxy does not wait for a reply in its own loop.
- Without a watcher, it logs that there is no tray, and waits for one. It is not an error: a program
  may start before the panel.
- A `DBus.Proxy` closes the file descriptors of the signals it receives, and stops with its
  connection. Its supervisor starts it again after the service.

[#9](https://github.com/jeanparpaillon/ex_dbus/issues/9) came after this ([receiving signals](receiving-signals.md)): with `DBus.RemoteObject.subscribe/3`, it can be
shorter.

### 3.5 The documents

- **`guides/tray-icon.md`** is the guide: what an item and a menu are, then the program, one module
  at a time, and how to see it on each desktop. It is in the documentation of the package, next to
  the README, which stays the first guide, on the smallest service.
- **The README** links to it in place of its section "Tray icons". Its "Status" says what works.
- **Design documents**: what describes the previous API goes. In the API design, the section
  "Motivation: state of `next`", F6.2 and the status "not yet implemented"; in
  [method calls](method-calls.md), §3.9. One sentence says that a previous API existed, and that
  the history of the repository has it.

## 4. Checked against the model

1. **Repository and layer.** An example and documents of ex_dbus. Nothing in `lib/`.
2. **Specification.** `org.kde.StatusNotifierItem` and `com.canonical.dbusmenu` are not those of
   D-Bus. The specification of the item says one thing and the hosts another: the hosts win, and
   the guide says where.
3. **Public API.** None. Only public functions of ex_dbus are used, so the example is a test of
   them.
4. **Processes and delivery.** §3.2 and §3.4.
5. **Wire.** `(ia{sv}av)`, with the type of each variant written in the server. No descriptor.
6. **The chain.** Nothing is needed of erlang-dbus.
7. **Failure.** No watcher, a watcher that restarts, a lost connection: §3.4.
8. **Tests and docs.** §5.

## 5. Tests

`test/tray_icon_test.exs` runs the example in another VM, on the bus of the tests. The test plays the
host: it owns `org.kde.StatusNotifierWatcher`, with a `DBus.Service` of its own, and calls the item
as the hosts do.

- The item registers with the name of its connection, and `GetAll` has the properties that the
  hosts read.
- `GetLayout` and `GetGroupProperties` give the menu, the first with the arguments of GNOME.
- A click by `Event` changes the icon and the check box, with their signals, and `Version` is 2.
- The item registers again when the watcher restarts, and when it starts after the item.
- "Quit" ends the program with the status 0.

The program of a test has ended before the next test starts. One that is still stopping sees the
watcher of the next test, and registers with it.

The guide is compared with the example, as the README is with `examples/hello.exs`.

CI does not run `libdbusmenu`: it would bring Python and GTK libraries for one test. What it calls is
in the cases above. The trial of §2 is done again by hand before the feature is closed.

**A person looks at a real desktop** for the first line of the *Done when* (§8).

Every task passes `mix compile --warnings-as-errors`, `mix format --check-formatted`,
`dbus-run-session -- mix test`, `mix credo --strict`, `mix dialyzer` and
`mix docs --warnings-as-errors`.

## 6. Prior art

Read on 2026-12-19 in the sources of KStatusNotifierItem (KDE) and `libayatana-appindicator`.

| Question | What they do | Taken |
|---|---|---|
| The name of the item | the specification asks for `org.kde.StatusNotifierItem-PID-ID`, and neither has it. KDE registers the unique name of its connection, `libayatana-appindicator` a path | the unique name |
| A watcher that restarts | both register again when its name has a new owner | the same |
| The menu | KDE: `Event` and `AboutToShow` only. `libayatana-appindicator` uses `libdbusmenu` | `Event` and `AboutToShow` only |

## 7. Departures

None from the design. The issue lists "the old schema, router and handler modules removed" as a
step: 8.1 and 8.2 did it.

## 8. Decisions

Taken on 2026-12-19.

1. **The real tray is that of GNOME with the AppIndicator extension**, one of the three hosts of the
   *Done when*. The example is run there once the tests pass, and a person says whether the icon
   shows and the menu opens. #7 is closed after that, and not before.
2. **The two contracts stay in the example.** In `lib/`, as `DBus.Interfaces.…`, others could use
   them, but the library would then promise interfaces that it does not own, whose hosts differ, and
   only a part of which is tried here.

## 9. Tasks

Workstream `8 — ex_dbus: server API`.

| Task | Outcome | Requires |
|---|---|---|
| 8.23 | An icon and its menu are served by the three layers: `examples/tray_icon.exs` and its test, `examples/dbus_tray_icon/` removed (§3.1 to §3.4) | none |
| 8.24 | The guide shows the example, and no document describes the previous API (§3.5) | 8.23 |

#7 is closed after 8.24 and the look at a real desktop. It is the last of the features that the
`server-api` skill of erlang-dbus serves: the skill is then removed, as it says itself.
