defmodule DBus.IntrospectionXml do
  @moduledoc """
  Reads the introspection data of an object, to compare it with contracts.

  An element is `{name, attributes, elements}`. `parse/1` reads it from the XML with
  the parser of OTP, and `expected/1` writes it from a contract.
  """
  require Record

  Record.defrecordp(
    :xml_element,
    :xmlElement,
    Record.extract(:xmlElement, from_lib: "xmerl/include/xmerl.hrl")
  )

  Record.defrecordp(
    :xml_attribute,
    :xmlAttribute,
    Record.extract(:xmlAttribute, from_lib: "xmerl/include/xmerl.hrl")
  )

  @type element() ::
          {name :: String.t(), attributes :: [{String.t(), String.t()}], [element()]}

  @doc """
  The root element of a document.
  """
  @spec parse(String.t()) :: element()
  def parse(xml) do
    {root, []} =
      xml
      |> :binary.bin_to_list()
      # The DTD is at an address that a test does not go to.
      |> :xmerl_scan.string(quiet: true, fetch_fun: fn _, state -> {:ok, :not_fetched, state} end)

    simplify(root)
  end

  @doc """
  The element of the interface that a contract declares.
  """
  @spec expected(module()) :: element()
  def expected(module) do
    interface = module.__dbus_interface__()

    methods =
      for method <- interface.methods do
        args =
          for {direction, args} <- [{"in", method.in}, {"out", method.out}], arg <- args do
            {"arg", [{"name", arg.name}, {"type", arg.type}, {"direction", direction}], []}
          end

        {"method", [{"name", method.name}], args ++ annotations(method)}
      end

    signals =
      for signal <- interface.signals do
        args =
          for arg <- signal.args, do: {"arg", [{"name", arg.name}, {"type", arg.type}], []}

        {"signal", [{"name", signal.name}], args ++ annotations(signal)}
      end

    properties =
      for property <- interface.properties do
        {"property",
         [
           {"name", property.name},
           {"type", property.type},
           {"access", Atom.to_string(property.access)}
         ], emits_changed(property) ++ annotations(property)}
      end

    {"interface", [{"name", interface.name}],
     annotations(interface) ++ methods ++ signals ++ properties}
  end

  defp emits_changed(%{emits_changed: true}), do: []

  defp emits_changed(%{emits_changed: policy}) do
    name = "org.freedesktop.DBus.Property.EmitsChangedSignal"
    [{"annotation", [{"name", name}, {"value", Atom.to_string(policy)}], []}]
  end

  defp annotations(%{annotations: annotations}) do
    for {name, value} <- annotations,
        do: {"annotation", [{"name", name}, {"value", value}], []}
  end

  defp simplify(element) do
    attributes =
      for xml_attribute(name: name, value: value) <- xml_element(element, :attributes),
          do: {Atom.to_string(name), List.to_string(value)}

    inside =
      for child <- xml_element(element, :content),
          Record.is_record(child, :xmlElement),
          do: simplify(child)

    {Atom.to_string(xml_element(element, :name)), attributes, inside}
  end
end
