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

  require DBus.Message

  @timeout 5_000
  # Read when this is compiled: Mix is not an application of the library, for Dialyzer.
  @mix_env to_charlist(Mix.env())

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
    message =
      DBus.Message.method_call(path, member,
        interface: interface,
        destination: destination,
        signature: signature,
        args: args
      )

    DBus.RPC.call(client.conn, message, @timeout)
  end

  @doc """
  Calls a method as `call/7` does, giving one end of a connected pair of sockets with
  the call. Returns the result, and the other end.

  That one reads `{:error, :closed}` only once every copy of the first is closed, the
  one that came with the call included.
  """
  def call_with_socket(client, destination, path, interface, member, opts) do
    {given, other_end} = socket_pair()
    {:ok, fd} = :socket.getopt(given, {:otp, :fd})

    message =
      path
      |> DBus.Message.method_call(
        member,
        [interface: interface, destination: destination] ++ opts
      )
      |> DBus.Message.dbus_message(fds: [fd])

    result = DBus.RPC.call(client.conn, message, @timeout)
    :ok = :socket.close(given)
    {result, other_end}
  end

  @doc """
  Sends a message as the client, as `call_with_socket/6` does a call, and returns the
  other end.
  """
  def send_with_socket(client, message) do
    {given, other_end} = socket_pair()
    {:ok, fd} = :socket.getopt(given, {:otp, :fd})
    message = DBus.Message.dbus_message(message, fds: [fd])
    {:ok, _serial} = DBus.Connection.send(client.conn, message)
    :ok = :socket.close(given)
    other_end
  end

  @doc """
  Returns a connected pair of sockets.
  """
  def socket_pair do
    {:ok, listener} = :socket.open(:inet, :stream, :tcp)
    :ok = :socket.bind(listener, %{family: :inet, addr: :loopback, port: 0})
    :ok = :socket.listen(listener)
    {:ok, address} = :socket.sockname(listener)
    {:ok, given} = :socket.open(:inet, :stream, :tcp)
    :ok = :socket.connect(given, address)
    {:ok, other_end} = :socket.accept(listener, @timeout)
    :ok = :socket.close(listener)
    {given, other_end}
  end

  @doc """
  Writes to a file descriptor of a socket, and leaves it open.
  """
  # A socket that is opened on a descriptor has a copy of it.
  def write(fd, data) do
    {:ok, socket} = :socket.open(fd)
    :ok = :socket.send(socket, data)
    :socket.close(socket)
  end

  @doc """
  Reads from a file descriptor of a socket, as `write/2` writes to it.
  """
  def read(fd, length) do
    {:ok, socket} = :socket.open(fd)
    {:ok, data} = :socket.recv(socket, length, @timeout)
    :ok = :socket.close(socket)
    data
  end

  @doc """
  Returns a file descriptor, and the socket at its other end.

  It reads `{:error, :closed}` once the descriptor is closed, and every copy of it.
  """
  def open_fd do
    {given, other_end} = socket_pair()
    {:ok, fd} = :socket.getopt(given, {:otp, :fd})
    {:ok, copy} = :dbus_fd.dup(fd)
    :ok = :socket.close(given)
    {copy, other_end}
  end

  @doc """
  Starts a command of the shell, which ends with the test at the latest.

  Returns its port: what the command prints comes to the calling process, as
  `{port, {:data, data}}`, and then `{port, {:exit_status, status}}`.
  """
  # `exec`, for the process of the port to be the program, and not a shell that would
  # leave it behind.
  def start_program(command) do
    port =
      Port.open({:spawn_executable, System.find_executable("sh")}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        args: ["-c", "exec " <> command],
        env: [{~c"MIX_ENV", @mix_env}]
      ])

    {:os_pid, pid} = Port.info(port, :os_pid)

    # `-9`, since the port is closed by now: a VM whose logger finds its output closed may
    # lose its handler of SIGTERM, and go on. Then until it has ended: it would be on the bus
    # of the next test.
    ExUnit.Callbacks.on_exit(fn ->
      stop = "kill -9 #{pid}; while kill -0 #{pid}; do sleep 0.05; done"
      System.cmd("sh", ["-c", stop], stderr_to_stdout: true)
    end)

    port
  end

  @doc """
  Starts another program on the bus, as `client` is one.
  """
  # The address is resolved here and not by `DBus`, which has one connection per
  # address. `:dbus_bus` says `Hello`, without which the bus routes nothing.
  def start_client(name \\ :client, address \\ System.fetch_env!("DBUS_SESSION_BUS_ADDRESS")) do
    {:ok, addresses} = :dbus_address.parse(address)

    conn = start_supervised!({DBus.Connection, [addresses]}, id: {name, :conn})

    bus =
      start_supervised!(%{
        id: {name, :bus},
        start: {DBus.Proxy, :start_link, [:dbus_bus, [], conn, []]}
      })

    %{conn: conn, bus: bus}
  end
end
