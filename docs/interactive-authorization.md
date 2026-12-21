# Interactive authorization: a caller allows it, a server answers that it needs it

**Repository:** ex_dbus. The part of erlang-dbus is in
[its plan](https://github.com/jeanparpaillon/erlang-dbus/blob/master/docs/plans/interactive-authorization.md)
**Feature:** [erlang-dbus#152](https://github.com/jeanparpaillon/erlang-dbus/issues/152)
**State:** planned

## 1. Goal

A client says, on a call, that it can wait while the service asks the user, through polkit or the
like. A server reads whether the call says so, and refuses one that does not with
`org.freedesktop.DBus.Error.InteractiveAuthorizationRequired`, as the specification allows
("Message Format", the flag `ALLOW_INTERACTIVE_AUTHORIZATION`).

Out of scope: asking the user. ex_dbus does not talk to polkit.

## 2. Design

### 2.1 The error (task 8.25)

```elixir
defmodule DBus.Error.InteractiveAuthorizationRequired do
  use DBus.Error, name: "org.freedesktop.DBus.Error.InteractiveAuthorizationRequired"
end
```

beside `DBus.Error.AccessDenied`, which it is the alternative of. Its documentation says when to raise
it: the call has no flag, and the operation would be allowed after asking the user. The moduledoc of
`DBus.Error`, which lists the errors that are shipped, lists it too.

It needs nothing of erlang-dbus: a handler can raise it on 1.0.0.

### 2.2 The flag (task 11.18)

- **`DBus.Message.method_call/3` takes `allow_interactive_authorization: true`**, beside
  `:no_auto_start`, and passes it to `:dbus_method_call.build/4`.
- **`DBus.Message.allow_interactive_authorization?/1`** delegates to
  `:dbus_method_call.allow_interactive_authorization/1`, as `no_reply_expected?/1` does. A handler
  reads it on `call.message`.
- **`DBus.RemoteObject` has a field `allow_interactive_authorization`**, `false` by default, set as
  the timeout is: `%{object | allow_interactive_authorization: true, timeout: 120_000}`, or by the
  option of the same name of `DBus.RemoteObject.new/4`. Each call to the object then has the flag:
  `call/4`, and `get/3`, `set/4` and `get_all/2`, as a `Set` may need an authorization as much as a
  method does. The `AddMatch` of `subscribe/3` is a call to the bus, and has none. Its documentation says to give a timeout
  long enough for a person. An option of each function that a contract generates was not taken: it
  would change the arity of all of them.

**It asks for `{:dbus, "~> 1.1"}`.** On 1.0.0, `:dbus_method_call.build/4` ignores an option that it
does not know: the flag would not be sent, and nothing would say so.

## 3. Tests

- `error_test.exs`: the row of the new module, as for the four others.
- `message_test.exs`: a call built with the option, and one without, read with
  `allow_interactive_authorization?/1` once through the marshaller, with the `received/1` of the file,
  as `no_reply_expected?/1` is.
- `remote_object_test.exs`, on a bus: a call through an object with the field reaches a server whose
  handler reads the flag, and one without it does not have it; the same handler raises
  `InteractiveAuthorizationRequired`, which the client gets as `%DBus.Error{}` with that name.

The checks: `mix compile --warnings-as-errors`, `mix test` under `dbus-run-session`,
`mix credo --strict`, `mix dialyzer`, and `mix docs --warnings-as-errors`.

## 4. Tasks

Task 8.25 is in workstream `8 — ex_dbus: server API`, and 11.18 in `11 — ex_dbus: client API`.

| Task | Outcome | Requires |
|---|---|---|
| 8.25 ([#58](https://github.com/jeanparpaillon/ex_dbus/issues/58)) | A handler refuses a call that needs interactive authorization: `DBus.Error.InteractiveAuthorizationRequired` (§2.1) | none |
| 11.18 ([#59](https://github.com/jeanparpaillon/ex_dbus/issues/59)) | A client allows interactive authorization, and a server reads it: the option of `DBus.Message.method_call/3`, `allow_interactive_authorization?/1`, the field of `DBus.RemoteObject`, `{:dbus, "~> 1.1"}` (§2.2) | 7.11 of erlang-dbus, published as 1.1.0; 8.25 |
