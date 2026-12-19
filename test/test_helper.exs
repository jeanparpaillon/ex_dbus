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

# The tests tagged `:dbus_send` and `:busctl` have another implementation of D-Bus
# call a service, under the same rule.
missing =
  for {tag, program} <- [dbus_send: "dbus-send", busctl: "busctl"],
      System.find_executable(program) == nil do
    message = "#{program} is not on the PATH: the tests that need it cannot run."

    if System.get_env("CI") in [nil, "", "false"] do
      IO.warn(message, [])
      tag
    else
      Mix.raise(message)
    end
  end

ExUnit.start(exclude: missing ++ exclude)
