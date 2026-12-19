defmodule DBus.Service.Options do
  @moduledoc false

  # The options of a service that are given to `use DBus.Service`, when it starts, or
  # both. `DBus.Service` documents them.

  @type t() :: keyword()

  @defaults [name: nil]

  @doc """
  Checks the options of `use DBus.Service`.
  """
  @spec check(term()) :: :ok | {:error, String.t()}
  def check(opts) do
    if Keyword.keyword?(opts) do
      Enum.find_value(opts, :ok, &check_one/1)
    else
      {:error, "the options are a keyword list, got: #{inspect(opts)}"}
    end
  end

  @doc """
  All the options of a service that starts: those it is given, then those of its
  module, then the default ones. Raises an `ArgumentError` for one that is wrong.
  """
  @spec merge!(module :: t(), given :: t()) :: t()
  def merge!(module, given) do
    with {:error, text} <- check(given), do: raise(ArgumentError, text)
    @defaults |> Keyword.merge(module) |> Keyword.merge(given)
  end

  # `nil` is a service without a name, also at start for one whose module has a name.
  defp check_one({:name, name}) when is_binary(name) or is_nil(name), do: nil

  defp check_one({:name, other}),
    do: {:error, "name: is the name to request, a string, got: #{inspect(other)}"}

  defp check_one({option, _value}) do
    known = Enum.map_join(Keyword.keys(@defaults), ", ", &"#{&1}:")
    {:error, "#{inspect(option)} is not an option of a service, which are #{known}"}
  end
end
