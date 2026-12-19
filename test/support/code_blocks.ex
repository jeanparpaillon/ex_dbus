defmodule DBus.CodeBlocks do
  @moduledoc """
  Compares the code of a document with the example that it shows.
  """

  @doc """
  The blocks of code of a language, in a document or in a part of one.
  """
  @spec blocks(markdown :: String.t(), language :: String.t()) :: [String.t()]
  def blocks(markdown, language) do
    ~r/^```#{language}\n(.*?)^```$/ms
    |> Regex.scan(markdown, capture: :all_but_first)
    |> List.flatten()
  end

  @doc """
  The code of a script as a document shows it: without the comments outside of the modules, nor
  the line that keeps the script alive.
  """
  @spec script(Path.t()) :: String.t()
  def script(path) do
    path
    |> File.read!()
    |> String.replace(~r/^#.*\n/m, "")
    |> String.replace_suffix("\nProcess.sleep(:infinity)\n", "")
    |> String.trim_leading()
  end
end
