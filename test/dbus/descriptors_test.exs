defmodule DBus.DescriptorsTest do
  use ExUnit.Case, async: true

  require DBus.Message

  alias DBus.{Descriptors, Message}

  defp take(signature, values), do: Descriptors.take(Message.parse_signature!(signature), values)

  defp put(signature, values, fds) do
    Descriptors.put(Message.parse_signature!(signature), values, fds)
  end

  # What a peer reads of values, with the descriptors that go with them.
  defp sent(signature, values) do
    types = Message.parse_signature!(signature)
    {values, fds} = Descriptors.take(types, values)

    binary =
      "/a"
      |> Message.method_call("M", signature: types, args: values)
      |> Message.dbus_message(fds: fds)
      |> then(&:dbus_message.set_serial(1, &1))
      |> :dbus_marshaller.marshal_message()

    {:ok, [message], "", []} = :dbus_marshaller.unmarshal_data(binary, fds)
    {Message.args(message), fds}
  end

  describe "take/2" do
    test "replaces each descriptor by its index" do
      assert take("shuh", ["a", 11, 12, 13]) == {["a", 0, 12, 1], [11, 13]}
    end

    test "leaves values without any as they are" do
      for {signature, values} <- [{"", []}, {"u", [3]}, {"a{sv}", [%{"a" => 3}]}, {"ay", ["a"]}] do
        assert take(signature, values) == {values, []}
      end
    end

    test "gives the same one twice, when it is there twice" do
      assert take("hah", [11, [11, 12]]) == {[0, [1, 2]], [11, 11, 12]}
    end

    test "leaves what a variant holds" do
      variant = Message.dbus_variant(type: :unix_fd, value: 11)
      assert take("vh", [variant, 12]) == {[variant, 0], [12]}
    end
  end

  # A shape that the walk does not know would send the descriptor for its index.
  test "the shapes that the marshaller takes are walked" do
    typed = fn type, value -> Message.dbus_variant(type: type, value: value) end
    pair = {:struct, [:string, :unix_fd]}

    for {signature, value, read} <- [
          {"h", 11, 0},
          {"h", typed.(:unix_fd, 11), 0},
          {"ah", [11, 12], [0, 1]},
          {"ah", typed.({:array, :unix_fd}, [11]), [0]},
          {"(sh)", {"a", 11}, {"a", 0}},
          {"(sh)", ["a", 11], {"a", 0}},
          {"(s(uh))", {"a", {3, 11}}, {"a", {3, 0}}},
          {"a{sh}", %{"a" => 11}, %{"a" => 0}},
          {"a{sh}", [{"a", 11}], %{"a" => 0}},
          {"a{sh}", [["a", 11]], %{"a" => 0}},
          {"a{sh}", typed.({:dict, :string, :unix_fd}, %{"a" => 11}), %{"a" => 0}},
          {"a{hs}", %{11 => "a"}, %{0 => "a"}},
          {"a(sh)", [{"a", 11}, ["b", 12]], [{"a", 0}, {"b", 1}]},
          {"a(sh)", %{"a" => 11}, [{"a", 0}]},
          {"a(sh)", typed.({:array, pair}, [{"a", 11}]), [{"a", 0}]},
          {"aa{s(ah)}", [%{"a" => {[11, 12]}}], [%{"a" => {[0, 1]}}]}
        ] do
      assert {[^read], fds} = sent(signature, [value])
      assert fds == Enum.take([11, 12], length(fds)) and fds != []
    end
  end

  test "what is no descriptor is refused by the marshaller, and does not pass for an index" do
    for value <- [-1, 0x80000000, 0xFFFFFFFF, nil, :a, "a", 1.5, [11], {11}] do
      assert catch_error(sent("h", [value]))
    end

    for {signature, value} <- [
          {"ah", 11},
          {"a{sh}", 11},
          {"a{sh}", [11]},
          {"(sh)", 11},
          {"a{sh}", :dict.from_list([{"a", 11}])}
        ] do
      assert catch_error(sent(signature, [value]))
    end

    for values <- [[], [11, 12]], do: assert(catch_error(sent("h", values)))
  end

  describe "put/3" do
    test "replaces each index by its descriptor" do
      assert put("shuh", ["a", 1, 12, 0], [11, 13]) == {:ok, ["a", 13, 12, 11], [13, 11]}
    end

    test "does so at any depth" do
      values = [%{"a" => {[0, 1]}}, %{2 => "b"}]

      assert put("a{s(ah)}a{hs}", values, [11, 12, 13]) ==
               {:ok, [%{"a" => {[11, 12]}}, %{13 => "b"}], [11, 12, 13]}
    end

    test "claims each descriptor once, and those that are in the values only" do
      assert put("hh", [1, 1], [11, 12, 13]) == {:ok, [12, 12], [12]}
      assert put("vh", [0, 1], [11, 12]) == {:ok, [0, 12], [12]}
      assert put("u", [0], [11]) == {:ok, [0], []}
    end

    test "does not see a descriptor that a variant holds as one that is missing" do
      assert put("vh", [7, 0], [11]) == {:ok, [7, 11], [11]}
    end

    test "says which index has no descriptor" do
      assert put("h", [0], []) == {:error, {:bad_fd_index, 0}}
      assert put("ah", [[0, 5]], [11]) == {:error, {:bad_fd_index, 5}}
    end
  end

  describe "put_own/3" do
    test "gives a copy of a descriptor that is there twice" do
      types = [{:array, :unix_fd}]
      {fd, other_end} = DBus.BusCase.open_fd()

      assert {:ok, [[^fd, copy, third]], [^fd, copy, third]} =
               Descriptors.put_own(types, [[0, 0, 0]], [fd])

      assert Enum.uniq([fd, copy, third]) == [fd, copy, third]
      for one <- [fd, copy, third], do: assert(:ok = :dbus_fd.close(one))
      assert :socket.recv(other_end, 0, 5_000) == {:error, :closed}
    end

    test "gives those that are there once as they are" do
      assert Descriptors.put_own([:unix_fd, :unix_fd], [1, 0], [11, 12]) ==
               {:ok, [12, 11], [12, 11]}
    end

    test "is an error when there is no copy, or no descriptor" do
      never_open = 0x7FFFFFFE
      types = [:unix_fd, :unix_fd]
      assert Descriptors.put_own(types, [0, 0], [never_open]) == {:error, {:unix_fd, :ebadf}}
      assert Descriptors.put_own(types, [0, 1], [11]) == {:error, {:bad_fd_index, 1}}
    end

    test "leaves no copy open when the next one fails" do
      {fd, other_end} = DBus.BusCase.open_fd()

      assert Descriptors.put_own([{:array, :unix_fd}], [[0, 0, 1, 1]], [fd, 0x7FFFFFFE]) ==
               {:error, {:unix_fd, :ebadf}}

      # The caller closes those that came with the message.
      assert :ok = :dbus_fd.close(fd)
      assert :socket.recv(other_end, 0, 5_000) == {:error, :closed}
    end
  end
end
