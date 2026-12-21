defmodule DBus.Descriptors do
  @moduledoc false
  # The file descriptors among the values of a message.
  #
  # On the wire, an `h` is an index in the list of descriptors that goes with the message.
  # In the values of a contract, it is the descriptor itself: this is where one becomes the
  # other.
  #
  # An `h` inside of a variant is left as it is: a contract does not say what a variant
  # holds, and one that was received is a bare number.

  alias DBus.Message

  require Message

  # That of an `int`. The transport writes 32 bits, and a larger number would be another
  # descriptor.
  @max_fd 0x7FFFFFFF

  # It has the shape of no type: a structure has one field at least.
  @refused {}

  @doc """
  Takes the descriptors out of values that are to be sent: each is replaced by its index in
  the list.

  One that is there twice is twice in the list, so that the two that arrive can be closed
  each on its own.

  What does not fit its type is for the marshaller to refuse. A value that has an `h` where
  no descriptor is found is made one that it does refuse: a number would pass for an index.
  """
  @spec take([Message.dbus_type()], values :: [term()]) ::
          {values :: [term()], fds :: [:dbus_fd.fd()]}
  def take(types, values) do
    {values, {fds, _count}} = walk_each(types, values, {[], 0}, &take_one/2)
    {values, Enum.reverse(fds)}
  end

  defp take_one(fd, {fds, count}) when is_integer(fd) and fd >= 0 and fd <= @max_fd do
    {count, {[fd | fds], count + 1}}
  end

  defp take_one(_other, acc), do: {@refused, acc}

  @doc """
  Puts the descriptors in values that were received, in the place of their indexes.

  `claimed` has those that are now in the values, each once. The others of `fds` are for
  nobody.
  """
  @spec put([Message.dbus_type()], values :: [term()], fds :: [:dbus_fd.fd()]) ::
          {:ok, values :: [term()], claimed :: [:dbus_fd.fd()]}
          | {:error, {:bad_fd_index, non_neg_integer()}}
  def put(types, values, fds) do
    {values, claimed} =
      walk_each(types, values, [], fn index, claimed ->
        case Enum.fetch(fds, index) do
          {:ok, fd} -> {fd, [fd | claimed]}
          :error -> throw({:bad_fd_index, index})
        end
      end)

    {:ok, values, claimed |> Enum.reverse() |> Enum.uniq()}
  catch
    {:bad_fd_index, _index} = reason -> {:error, reason}
  end

  @doc """
  Puts the descriptors in values as `put/3` does, for who closes each of them.

  An index that is there twice gives a copy the second time, which is in `claimed` too:
  closing one number twice may close another file. Without such a copy, as when too many
  files are open, it is `{:error, {:unix_fd, reason}}`, and none is left.
  """
  @spec put_own([Message.dbus_type()], values :: [term()], fds :: [:dbus_fd.fd()]) ::
          {:ok, values :: [term()], claimed :: [:dbus_fd.fd()]}
          | {:error, {:bad_fd_index, non_neg_integer()} | {:unix_fd, reason :: atom()}}
  def put_own(types, values, fds) do
    with {:ok, values, _claimed} <- put(types, values, fds) do
      {values, {claimed, error}} = walk_each(types, values, {[], nil}, &own_one/2)

      if error do
        Enum.each(claimed -- fds, &:dbus_fd.close/1)
        {:error, {:unix_fd, error}}
      else
        {:ok, values, Enum.reverse(claimed)}
      end
    end
  end

  defp own_one(fd, {claimed, error}) do
    with true <- fd in claimed, {:ok, copy} <- :dbus_fd.dup(fd) do
      {copy, {[copy | claimed], error}}
    else
      false -> {fd, {[fd | claimed], error}}
      {:error, reason} -> {fd, {claimed, reason}}
    end
  end

  # The values of several types, be they arguments or the fields of a structure. What is
  # left of a list that has not their number is not looked at.
  defp walk_each([type | types], [value | values], acc, fun) do
    {value, acc} = walk(type, value, acc, fun)
    {values, acc} = walk_each(types, values, acc, fun)
    {[value | values], acc}
  end

  defp walk_each(_types, values, acc, _fun), do: {values, acc}

  defp walk(type, value, acc, fun) do
    if holds_fd?(type), do: walk_type(type, value, acc, fun), else: {value, acc}
  end

  # These are the shapes that the marshaller takes, but for the `:dict` of Erlang. Any other
  # is made one that it refuses: passed on, it would send a descriptor as an index.
  #
  # A structure comes first, as there: a variant is a tuple too.
  defp walk_type({:struct, types}, value, acc, fun) when is_tuple(value) do
    {values, acc} = walk_each(types, Tuple.to_list(value), acc, fun)
    {List.to_tuple(values), acc}
  end

  defp walk_type({:struct, types}, value, acc, fun) when is_list(value) do
    walk_each(types, value, acc, fun)
  end

  # A value may be given with its type, when it is the one that is expected.
  defp walk_type(type, Message.dbus_variant(type: type, value: value), acc, fun) do
    walk_type(type, value, acc, fun)
  end

  defp walk_type({:dict, key, value_type}, value, acc, fun) do
    walk_pairs({:struct, [key, value_type]}, value, acc, fun)
  end

  defp walk_type({:array, {:struct, [_key, _value]} = type}, value, acc, fun) do
    walk_pairs(type, value, acc, fun)
  end

  defp walk_type({:array, type}, value, acc, fun) when is_list(value) do
    walk_items(type, value, acc, fun)
  end

  defp walk_type(:unix_fd, value, acc, fun), do: fun.(value, acc)
  defp walk_type(_type, _value, acc, _fun), do: {@refused, acc}

  defp walk_pairs(pair, value, acc, fun) when is_map(value) do
    {pairs, acc} = walk_items(pair, Map.to_list(value), acc, fun)
    {Map.new(pairs), acc}
  end

  defp walk_pairs(pair, value, acc, fun) when is_list(value) do
    walk_items(pair, value, acc, fun)
  end

  defp walk_pairs(_pair, _value, acc, _fun), do: {@refused, acc}

  defp walk_items(type, [value | values], acc, fun) do
    {value, acc} = walk(type, value, acc, fun)
    {values, acc} = walk_items(type, values, acc, fun)
    {[value | values], acc}
  end

  defp walk_items(_type, rest, acc, _fun), do: {rest, acc}

  defp holds_fd?(:unix_fd), do: true
  defp holds_fd?({:array, type}), do: holds_fd?(type)
  defp holds_fd?({:dict, key, value}), do: holds_fd?(key) or holds_fd?(value)
  defp holds_fd?({:struct, types}), do: Enum.any?(types, &holds_fd?/1)
  defp holds_fd?(_type), do: false
end
