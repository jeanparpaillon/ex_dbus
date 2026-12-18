defmodule DBus.InterfaceTest do
  use ExUnit.Case, async: true
  doctest DBus.Interface

  alias DBus.Interface
  alias DBus.Interface.Arg
  alias DBus.Interface.Method

  defmodule Shapes do
    use DBus.Interface, name: "org.example.exdbus.Shapes"

    @options "a{sv}"

    method "Nothing"

    method "Takes" do
      arg "count", "i", :in
    end

    method "Gives" do
      arg "pair", "(ss)", :out
    end

    # The directions are mixed: the order is that of each one.
    method "Both" do
      arg "first", "s", :in
      arg "ok", "b", :out
      arg "options", @options, :in
      arg "ids", "au", :out
    end
  end

  defmodule Empty do
    use DBus.Interface, name: "org.example.exdbus.Empty"
  end

  test "a contract is its name and its methods, in the order they are written" do
    assert %Interface{name: "org.example.exdbus.Shapes", methods: methods} =
             Shapes.__dbus_interface__()

    assert Enum.map(methods, & &1.name) == ["Nothing", "Takes", "Gives", "Both"]

    assert Empty.__dbus_interface__() ==
             %Interface{name: "org.example.exdbus.Empty", methods: []}
  end

  test "a method has its arguments and its signatures, written and parsed" do
    assert Interface.fetch_method(Shapes, "Nothing") ==
             {:ok,
              %Method{
                name: "Nothing",
                in: [],
                in_signature: "",
                in_types: [],
                out: [],
                out_signature: "",
                out_types: []
              }}

    assert {:ok, %Method{in: [%Arg{name: "count", type: "i"}], out: []} = takes} =
             Interface.fetch_method(Shapes, "Takes")

    assert {takes.in_signature, takes.in_types} == {"i", [:int32]}
    assert {takes.out_signature, takes.out_types} == {"", []}

    # A structure is one argument.
    assert {:ok, %Method{in: [], out: [%Arg{name: "pair", type: "(ss)"}]} = gives} =
             Interface.fetch_method(Shapes, "Gives")

    assert {gives.out_signature, gives.out_types} == {"(ss)", [{:struct, [:string, :string]}]}

    assert {:ok, both} = Interface.fetch_method(Shapes, "Both")

    assert both == %Method{
             name: "Both",
             in: [%Arg{name: "first", type: "s"}, %Arg{name: "options", type: "a{sv}"}],
             in_signature: "sa{sv}",
             in_types: [:string, {:dict, :string, :variant}],
             out: [%Arg{name: "ok", type: "b"}, %Arg{name: "ids", type: "au"}],
             out_signature: "bau",
             out_types: [:boolean, {:array, :uint32}]
           }
  end

  defmodule Annotated do
    use DBus.Interface, name: "org.example.exdbus.Annotated"

    @deprecated_name "org.freedesktop.DBus.Deprecated"

    annotation "org.example.exdbus.First", "1"

    method "Old" do
      annotation @deprecated_name, "true"
      annotation "org.example.exdbus.First", "2"
    end

    method "New"
    annotation @deprecated_name, "false"
  end

  test "an annotation is on the method it is written in, or on the interface" do
    assert Annotated.__dbus_interface__().annotations ==
             [{"org.example.exdbus.First", "1"}, {"org.freedesktop.DBus.Deprecated", "false"}]

    assert {:ok, %Method{annotations: annotations}} = Interface.fetch_method(Annotated, "Old")

    assert annotations ==
             [{"org.freedesktop.DBus.Deprecated", "true"}, {"org.example.exdbus.First", "2"}]

    assert {:ok, %Method{annotations: []}} = Interface.fetch_method(Annotated, "New")
  end

  test "fetch_method/2 is :error for a member that is not there" do
    assert Interface.fetch_method(Shapes, "both") == :error
    assert Interface.fetch_method(Empty, "Both") == :error
  end

  describe "refused when it compiles:" do
    test "a type that is not exactly one complete type" do
      for {type, reason} <- [
            {"ss", "2 complete types"},
            {"", "0 complete types"},
            {"a", "cut short"},
            {"{sv}", "invalid D-Bus signature"}
          ] do
        error =
          refused("""
          method "Frob" do
            arg "good", "s", :in
            arg "bad", #{inspect(type)}, :in
          end
          """)

        assert {type, error.line} == {type, 5}
        assert error.description =~ reason
      end

      assert refused(~s|method "Frob", do: arg("bad", :string, :in)|).description =~ ":string"
    end

    test "a direction that is neither :in nor :out" do
      error =
        refused("""
        method "Frob" do
          arg "good", "s", :in

          arg "bad", "s", :inout
        end
        """)

      assert error.line == 6
      assert error.description =~ ":inout"
    end

    # Whatever their arguments: a contract has no overloading.
    test "a member declared twice, at its second declaration" do
      error =
        refused("""
        method "Frob"
        method "Other"

        method "Frob" do
          arg "name", "s", :in
        end
        """)

      assert error.line == 6
      assert error.description =~ ~s(method "Frob" is already declared)
    end

    test "a signature that is too long, though each type is valid" do
      args = for n <- 1..256, do: ~s(arg "a#{n}", "s", :in\n)
      error = refused(~s(method "Frob" do\n#{args}end))

      assert error.line == 3
      assert error.description =~ "too_long"
    end

    test "a declaration that is not at its place" do
      assert %{line: 3, description: "argument \"a\" is declared outside" <> _} =
               refused(~s(arg "a", "s", :in))

      assert %{line: 4, description: "method \"In\" is declared inside" <> _} =
               refused(~s(method "Out" do\n  method "In"\nend))
    end

    test "an annotation written twice on one element, at the second" do
      assert %{line: 5, description: description} =
               refused("""
               annotation "org.example.A", "1"
               method "Frob", do: annotation("org.example.A", "1")
               annotation "org.example.A", "2"
               """)

      assert description =~ ~s(annotation "org.example.A" is already declared on "org.example.)

      assert %{line: 5, description: description} =
               refused("""
               method "Frob" do
                 annotation "org.example.A", "1"
                 annotation "org.example.A", "1"
               end
               """)

      assert description =~ ~s(is already declared on "Frob")
    end

    test "an annotation whose name or value is not a string" do
      assert %{line: 3, description: "the name of an annotation" <> _} =
               refused(~s(annotation :deprecated, "true"))

      assert %{line: 4, description: "the value of annotation" <> _} =
               refused(~s(method "Frob" do\n  annotation "org.example.A", true\nend))
    end

    test "a name that is missing or is not a string" do
      assert %{line: 2, description: missing} = refused("", "use DBus.Interface")
      assert missing =~ "name:"

      assert %{line: 2} = refused("", "use DBus.Interface, name: Frob")
      assert %{line: 3} = refused("method :frob")
      assert %{line: 3} = refused(~s|method "Frob", do: arg(:a, "s", :in)|)
    end
  end

  # `use` is on line 2, and the declarations start on line 3.
  defp refused(declarations, use \\ ~s(use DBus.Interface, name: "org.example.exdbus.Refused")) do
    source = "defmodule DBus.InterfaceTest.Refused do\n#{use}\n#{declarations}\nend\n"
    error = assert_raise CompileError, fn -> Code.compile_string(source, "refused.ex") end

    assert Path.basename(error.file) == "refused.ex"
    error
  end
end
