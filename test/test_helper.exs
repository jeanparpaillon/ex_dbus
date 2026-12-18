# The tests tagged `:bus` (`DBus.BusCase`) need a session bus:
#
#     dbus-run-session -- mix test
#
# Without one they are excluded, and the run says which. In CI it fails instead:
# a green run there is a run that crossed the bus.
exclude =
  if System.get_env("DBUS_SESSION_BUS_ADDRESS") in [nil, ""] do
    files =
      "test/**/*_test.exs"
      |> Path.wildcard()
      |> Enum.filter(&(&1 |> File.read!() |> String.contains?("use DBus.BusCase")))

    message = """
    DBUS_SESSION_BUS_ADDRESS is not set: the tests that need a session bus cannot run.
    Run them with `dbus-run-session -- mix test`. They are in:
    #{Enum.map_join(files, "\n", &"  * #{&1}")}
    """

    if System.get_env("CI") in [nil, "", "false"] do
      IO.warn(message, [])
      [:bus]
    else
      Mix.raise(message)
    end
  else
    []
  end

# The test tagged `:dbus_send` has another implementation of D-Bus call a service,
# under the same rule.
exclude =
  cond do
    System.find_executable("dbus-send") ->
      exclude

    System.get_env("CI") in [nil, "", "false"] ->
      IO.warn("dbus-send is not on the PATH: the test that needs it cannot run.", [])
      [:dbus_send | exclude]

    true ->
      Mix.raise("dbus-send is not on the PATH: the test that needs it cannot run.")
  end

ExUnit.start(exclude: exclude)
