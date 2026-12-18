defmodule DBus.IntrospectionTest do
  use ExUnit.Case, async: true

  alias DBus.Interface
  alias DBus.Introspection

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

  defmodule Shapes do
    use DBus.Interface, name: "org.example.exdbus.Shapes"

    annotation "org.example.exdbus.Since", "1.2"
    method "Nothing"

    # The arguments are written out of order, around an annotation.
    method "Both" do
      arg "ok", "b", :out
      annotation "org.freedesktop.DBus.Deprecated", "true"
      arg "first", "(ss)", :in
      annotation "org.example.exdbus.Unit", "cm"
      arg "options", "a{sv}", :in
      arg "ids", "au", :out
    end

    annotation "org.example.exdbus.Author", "Ada"
  end

  defmodule Odd do
    use DBus.Interface, name: ~s(a&b <"c"> 'd' é)

    # Not "\r\n": xmerl reads the two references as one line break.
    annotation "&amp;", "two\nlines\tand\rmore"

    method "<>" do
      arg "a & b", "s", :in
    end
  end

  setup_all do
    Mix.ensure_application!(:xmerl)
    :ok
  end

  test "a contract is all in its document, in the order it is declared" do
    assert parse(Interface.to_xml(Shapes)) == {"node", [], [expected(Shapes)]}

    # What `expected/1` makes of a contract, written by hand once.
    assert expected(Shapes) ==
             {"interface", [{"name", "org.example.exdbus.Shapes"}],
              [
                {"annotation", [{"name", "org.example.exdbus.Since"}, {"value", "1.2"}], []},
                {"annotation", [{"name", "org.example.exdbus.Author"}, {"value", "Ada"}], []},
                {"method", [{"name", "Nothing"}], []},
                {"method", [{"name", "Both"}],
                 [
                   {"arg", [{"name", "first"}, {"type", "(ss)"}, {"direction", "in"}], []},
                   {"arg", [{"name", "options"}, {"type", "a{sv}"}, {"direction", "in"}], []},
                   {"arg", [{"name", "ok"}, {"type", "b"}, {"direction", "out"}], []},
                   {"arg", [{"name", "ids"}, {"type", "au"}, {"direction", "out"}], []},
                   {"annotation",
                    [{"name", "org.freedesktop.DBus.Deprecated"}, {"value", "true"}], []},
                   {"annotation", [{"name", "org.example.exdbus.Unit"}, {"value", "cm"}], []}
                 ]}
              ]}
  end

  test "an object has its interfaces in the order given, then its children, sorted" do
    modules = [Shapes, DBus.Interfaces.Introspectable, DBus.Interfaces.Peer]
    xml = Introspection.to_xml(Enum.map(modules, & &1.__dbus_interface__()), ["b", "a_1", "B"])

    assert {"node", [], content} = parse(xml)
    {interfaces, children} = Enum.split(content, 3)

    assert interfaces == Enum.map(modules, &expected/1)
    assert children == for(name <- ["B", "a_1", "b"], do: {"node", [{"name", name}], []})
  end

  test "an object with neither interface nor child is an empty node" do
    assert parse(Introspection.to_xml([], [])) == {"node", [], []}
  end

  test "names and values that are markup come back whole" do
    assert parse(Interface.to_xml(Odd)) == {"node", [], [expected(Odd)]}

    assert {"interface", [{"name", ~s(a&b <"c"> 'd' é)}],
            [{"annotation", [_name, {"value", "two\nlines\tand\rmore"}], []} | _methods]} =
             expected(Odd)
  end

  # The members and types are those of the specification, "Standard Interfaces".
  test "the standard interfaces have their methods" do
    assert {:ok, %{in_signature: "", out_signature: "s"}} =
             Interface.fetch_method(DBus.Interfaces.Introspectable, "Introspect")

    assert {:ok, %{in_signature: "", out_signature: ""}} =
             Interface.fetch_method(DBus.Interfaces.Peer, "Ping")

    assert {:ok, %{in_signature: "", out_signature: "s"}} =
             Interface.fetch_method(DBus.Interfaces.Peer, "GetMachineId")
  end

  # A contract as `parse/1` gives its element.
  defp expected(module) do
    interface = module.__dbus_interface__()

    methods =
      for method <- interface.methods do
        args =
          for {direction, args} <- [{"in", method.in}, {"out", method.out}], arg <- args do
            {"arg", [{"name", arg.name}, {"type", arg.type}, {"direction", direction}], []}
          end

        {"method", [{"name", method.name}], args ++ annotations(method)}
      end

    {"interface", [{"name", interface.name}], annotations(interface) ++ methods}
  end

  defp annotations(%{annotations: annotations}) do
    for {name, value} <- annotations,
        do: {"annotation", [{"name", name}, {"value", value}], []}
  end

  # An element is its name, its attributes and the elements inside.
  defp parse(xml) do
    {root, []} =
      xml
      |> :binary.bin_to_list()
      # The DTD is at an address that a test does not go to.
      |> :xmerl_scan.string(quiet: true, fetch_fun: fn _, state -> {:ok, :not_fetched, state} end)

    simplify(root)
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
