defmodule DBus.IntrospectionTest do
  use ExUnit.Case, async: true

  import DBus.IntrospectionXml

  alias DBus.Interface
  alias DBus.Introspection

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

    property "<>", "s", :read
  end

  # The name of an argument can be anything, and that of a method cannot.
  defmodule OddArgument do
    use DBus.Interface, name: "org.example.exdbus.OddArgument"

    method "Frob" do
      arg "a & b", "s", :in
    end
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

  defmodule Player do
    use DBus.Interface, name: "org.example.exdbus.Player"

    property "Title", "s", :read

    property "Volume", "d", :readwrite, emits_changed: :invalidates do
      annotation "org.freedesktop.DBus.Deprecated", "true"
    end

    method "Stop"
    property "Version", "(uu)", :read, emits_changed: :const
    property "Position", "x", :readwrite, emits_changed: false
    property "Secret", "ay", :write
  end

  test "the properties come after the methods, with their access and their policy" do
    property = fn name, type, access, annotations ->
      {"property", [{"name", name}, {"type", type}, {"access", access}],
       for(
         {name, value} <- annotations,
         do: {"annotation", [{"name", name}, {"value", value}], []}
       )}
    end

    emits_changed = "org.freedesktop.DBus.Property.EmitsChangedSignal"

    assert parse(Interface.to_xml(Player)) ==
             {"node", [],
              [
                {"interface", [{"name", "org.example.exdbus.Player"}],
                 [
                   {"method", [{"name", "Stop"}], []},
                   property.("Title", "s", "read", []),
                   property.("Volume", "d", "readwrite", [
                     {emits_changed, "invalidates"},
                     {"org.freedesktop.DBus.Deprecated", "true"}
                   ]),
                   property.("Version", "(uu)", "read", [{emits_changed, "const"}]),
                   property.("Position", "x", "readwrite", [{emits_changed, "false"}]),
                   property.("Secret", "ay", "write", [{emits_changed, "false"}])
                 ]}
              ]}

    assert parse(Interface.to_xml(Player)) == {"node", [], [expected(Player)]}
  end

  defmodule Mover do
    use DBus.Interface, name: "org.example.exdbus.Mover"

    property "Position", "(ii)", :read

    signal "Moved" do
      arg "to", "(ii)"
      annotation "org.freedesktop.DBus.Deprecated", "true"
      arg "by", "s"
    end

    signal "Stopped"
    method "Stop"
  end

  test "the signals are between the methods and the properties, with no direction" do
    assert parse(Interface.to_xml(Mover)) ==
             {"node", [],
              [
                {"interface", [{"name", "org.example.exdbus.Mover"}],
                 [
                   {"method", [{"name", "Stop"}], []},
                   {"signal", [{"name", "Moved"}],
                    [
                      {"arg", [{"name", "to"}, {"type", "(ii)"}], []},
                      {"arg", [{"name", "by"}, {"type", "s"}], []},
                      {"annotation",
                       [{"name", "org.freedesktop.DBus.Deprecated"}, {"value", "true"}], []}
                    ]},
                   {"signal", [{"name", "Stopped"}], []},
                   {"property", [{"name", "Position"}, {"type", "(ii)"}, {"access", "read"}], []}
                 ]}
              ]}

    assert parse(Interface.to_xml(Mover)) == {"node", [], [expected(Mover)]}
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
    for module <- [Odd, OddArgument] do
      assert parse(Interface.to_xml(module)) == {"node", [], [expected(module)]}
    end

    assert {"interface", [{"name", ~s(a&b <"c"> 'd' é)}],
            [{"annotation", [_name, {"value", "two\nlines\tand\rmore"}], []} | _members]} =
             expected(Odd)
  end

  # The members and types are those of the specification, "Standard Interfaces".
  test "the standard interfaces have their members" do
    for {member, signatures} <- [
          {"Get", {"ss", "v"}},
          {"Set", {"ssv", ""}},
          {"GetAll", {"s", "a{sv}"}}
        ] do
      assert {:ok, method} = Interface.fetch_method(DBus.Interfaces.Properties, member)
      assert {method.in_signature, method.out_signature} == signatures
    end

    assert {:ok, %{signature: "sa{sv}as"}} =
             Interface.fetch_signal(DBus.Interfaces.Properties, "PropertiesChanged")

    assert {:ok, %{in_signature: "", out_signature: "s"}} =
             Interface.fetch_method(DBus.Interfaces.Introspectable, "Introspect")

    assert {:ok, %{in_signature: "", out_signature: ""}} =
             Interface.fetch_method(DBus.Interfaces.Peer, "Ping")

    assert {:ok, %{in_signature: "", out_signature: "s"}} =
             Interface.fetch_method(DBus.Interfaces.Peer, "GetMachineId")
  end
end
