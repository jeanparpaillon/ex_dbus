# ex_dbus
Elixir DBus project

## Status

The server side is being rewritten on
[erlang-dbus](https://github.com/jeanparpaillon/erlang-dbus) 1.0: see
[the API design](docs/api-design.md) and
[the design of method calls](docs/method-calls.md). Until it is there, this
branch connects to a bus, requests names, adds match rules, builds and reads
messages (`DBus.Message`), declares interfaces (`DBus.Interface`) and serves
an object with them (`DBus.Server`). It has no `DBus.Service` yet, to publish
objects under a name.

`examples/dbus_tray_icon` is written for the previous API. It is not compiled,
and does not work, until it is ported
([#7](https://github.com/jeanparpaillon/ex_dbus/issues/7)).

## Tests

```sh
dbus-run-session -- mix test
```

The tests that cross a bus are excluded, with a warning, when
`DBUS_SESSION_BUS_ADDRESS` is not set. When `CI` is set, the run fails instead.

## Tray icons on Ubuntu

To enable DBUS StatusNotifierItem and DBUS Menu in Ubuntu:
1. sudo apt install libappindicator3-1
2. sudo apt install gnome-shell-extension-appindicator
3. restart shell/session

## License

Copyright (c) 2021 Mihai Potra

Licensed under the Apache License, Version 2.0 (the "License");
you may not use this file except in compliance with the License.
You may obtain a copy of the License at [http://www.apache.org/licenses/LICENSE-2.0](http://www.apache.org/licenses/LICENSE-2.0)

Unless required by applicable law or agreed to in writing, software
distributed under the License is distributed on an "AS IS" BASIS,
WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
See the License for the specific language governing permissions and
limitations under the License.