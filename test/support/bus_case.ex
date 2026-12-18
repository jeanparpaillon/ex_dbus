defmodule DBus.BusCase do
  @moduledoc """
  A case template for the tests that cross a session bus.

  Each test gets two connections to the bus of `DBUS_SESSION_BUS_ADDRESS`:

    * the one under test, started as an application starts it, with
      `{DBus, [:session]}`;
    * `client`, in the context of the test, which stands for another program on
      the bus. Its `conn` and `bus` are what `DBus.get_conn/1` and
      `DBus.get_proxy/1` give for the first.

  The tests are tagged `:bus`, which `test/test_helper.exs` excludes when there
  is no bus. They are not `async`: `DBus` registers one name per address.

  Non-delivery is never shown by waiting: send what must not arrive before
  something that must, and look at what arrives first.
  """
  use ExUnit.CaseTemplate

  @timeout 5_000

  using do
    quote do
      import DBus.BusCase

      @moduletag :bus
      # Each connection logs its start and its end. Printed if the test fails.
      @moduletag :capture_log
    end
  end

  setup tags do
    if tags[:async], do: raise("a test that uses DBus.BusCase cannot be async")

    start_supervised!({DBus, [:session]})
    {:ok, client: start_client()}
  end

  @doc """
  Calls a method as the client, and returns `{:ok, body}` or
  `{:error, {name, text}}`.

  `signature` is written as D-Bus writes it, and `args` is the list of the
  arguments. The reply comes to the calling process.
  """
  def call(client, destination, path, interface, member, signature \\ "", args \\ []) do
    {:ok, types} = :dbus_marshaller.unmarshal_signature(signature)
    options = [interface: interface, destination: destination]
    message = :dbus_method_call.build(member, path, {types, args}, options)

    DBus.RPC.call(client.conn, message, @timeout)
  end

  # The address is resolved here and not by `DBus`, which has one connection per
  # address. `:dbus_bus` says `Hello`, without which the bus routes nothing.
  defp start_client do
    {:ok, addresses} =
      "DBUS_SESSION_BUS_ADDRESS" |> System.fetch_env!() |> :dbus_address.parse()

    conn = start_supervised!({DBus.Connection, [addresses]}, id: :client_conn)

    bus =
      start_supervised!(%{
        id: :client_bus,
        start: {DBus.Proxy, :start_link, [:dbus_bus, [], conn, []]}
      })

    %{conn: conn, bus: bus}
  end
end
