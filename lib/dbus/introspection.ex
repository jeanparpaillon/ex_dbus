defmodule DBus.Introspection do
  @moduledoc false
  # What an object says of itself to `org.freedesktop.DBus.Introspectable`: the
  # document of "Introspection Data Format" in the specification.

  alias DBus.Interface
  alias DBus.Interface.Arg
  alias DBus.Interface.Method

  # The public identifier is how a reader knows the format. Nothing fetches the
  # address.
  @doctype """
  <!DOCTYPE node PUBLIC "-//freedesktop//DTD D-BUS Object Introspection 1.0//EN"
   "http://www.freedesktop.org/standards/dbus/1.0/introspect.dtd">
  """

  @doc """
  Writes the document of an object, from its contracts and the names of the objects
  below it: the next element of their paths.

  The root has no name: it "can omit the node name, as it's known to be the object
  that was introspected". A child has nothing but its name, so that a reader
  introspects it in turn.
  """
  @spec to_xml([Interface.t()], children :: [String.t()]) :: String.t()
  def to_xml(interfaces, children) do
    nodes = children |> Enum.sort() |> Enum.map(&element("node", [name: &1], []))
    root = element("node", [], Enum.map(interfaces, &interface/1) ++ nodes)
    IO.iodata_to_binary([@doctype, write(root, "")])
  end

  defp interface(%Interface{} = interface) do
    element(
      "interface",
      [name: interface.name],
      Enum.map(interface.annotations, &annotation/1) ++ Enum.map(interface.methods, &method/1)
    )
  end

  defp method(%Method{} = method) do
    element(
      "method",
      [name: method.name],
      Enum.map(method.in, &arg(&1, "in")) ++
        Enum.map(method.out, &arg(&1, "out")) ++ Enum.map(method.annotations, &annotation/1)
    )
  end

  defp arg(%Arg{} = arg, direction) do
    element("arg", [name: arg.name, type: arg.type, direction: direction], [])
  end

  defp annotation({name, value}), do: element("annotation", [name: name, value: value], [])

  defp element(tag, attributes, content), do: {tag, attributes, content}

  defp write({tag, attributes, content}, indent) do
    opening = [indent, ?<, tag, for({name, value} <- attributes, do: attribute(name, value))]

    case content do
      [] ->
        [opening, "/>\n"]

      _ ->
        inside = Enum.map(content, &write(&1, [indent, "  "]))
        [opening, ">\n", inside, indent, "</", tag, ">\n"]
    end
  end

  defp attribute(name, value), do: [?\s, Atom.to_string(name), ~s(="), escape(value), ?"]

  # The names of a contract are any string. A reader takes a line break or a tab
  # in an attribute for a space, unless it is written as a reference.
  defp escape(value) do
    String.replace(value, ["&", "<", ">", "\"", "\n", "\r", "\t"], fn
      "&" -> "&amp;"
      "<" -> "&lt;"
      ">" -> "&gt;"
      "\"" -> "&quot;"
      "\n" -> "&#10;"
      "\r" -> "&#13;"
      "\t" -> "&#9;"
    end)
  end
end
