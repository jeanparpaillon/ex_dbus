defmodule DBus.InterfaceTest do
  use ExUnit.Case, async: true
  doctest DBus.Interface

  alias DBus.Interface
  alias DBus.Interface.Arg
  alias DBus.Interface.Method
  alias DBus.Interface.Property
  alias DBus.Interface.Signal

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

  defmodule Player do
    use DBus.Interface, name: "org.example.exdbus.Player"

    @type_of_tracks "a(sx)"
    @uncached [emits_changed: false]

    property "Title", "s", :read

    property "Volume", "d", :readwrite, emits_changed: :invalidates do
      annotation "org.freedesktop.DBus.Deprecated", "true"
      annotation "org.example.exdbus.Unit", "dB"
    end

    # A method of the same name, between two properties.
    method "Title"

    property "Tracks", @type_of_tracks, :read do
      annotation "org.example.exdbus.Unit", "us"
    end

    property "Version", "s", :read, emits_changed: :const
    property "Position", "x", :readwrite, @uncached
    property "Shuffle", "b", :readwrite, emits_changed: true
    property "Secret", "ay", :write
    property "Inline", "v", :read, emits_changed: false, do: annotation("org.example.A", "1")
    annotation "org.example.exdbus.Since", "1.2"
  end

  test "a contract has its properties, in the order they are written" do
    assert Player.__dbus_interface__().properties == [
             %Property{
               name: "Title",
               type: "s",
               dbus_type: :string,
               access: :read,
               emits_changed: true,
               annotations: []
             },
             %Property{
               name: "Volume",
               type: "d",
               dbus_type: :double,
               access: :readwrite,
               emits_changed: :invalidates,
               annotations: [
                 {"org.freedesktop.DBus.Deprecated", "true"},
                 {"org.example.exdbus.Unit", "dB"}
               ]
             },
             %Property{
               name: "Tracks",
               type: "a(sx)",
               dbus_type: {:array, {:struct, [:string, :int64]}},
               access: :read,
               emits_changed: true,
               annotations: [{"org.example.exdbus.Unit", "us"}]
             },
             %Property{
               name: "Version",
               type: "s",
               dbus_type: :string,
               access: :read,
               emits_changed: :const
             },
             %Property{
               name: "Position",
               type: "x",
               dbus_type: :int64,
               access: :readwrite,
               emits_changed: false
             },
             %Property{
               name: "Shuffle",
               type: "b",
               dbus_type: :boolean,
               access: :readwrite,
               emits_changed: true
             },
             # Nobody reads it, so nobody is told.
             %Property{
               name: "Secret",
               type: "ay",
               dbus_type: {:array, :byte},
               access: :write,
               emits_changed: false
             },
             %Property{
               name: "Inline",
               type: "v",
               dbus_type: :variant,
               access: :read,
               emits_changed: false,
               annotations: [{"org.example.A", "1"}]
             }
           ]

    assert Player.__dbus_interface__().annotations == [{"org.example.exdbus.Since", "1.2"}]
    assert Empty.__dbus_interface__().properties == []
  end

  test "a property and a method can have one name" do
    assert {:ok, %Property{name: "Title"}} = Interface.fetch_property(Player, "Title")
    assert {:ok, %Method{name: "Title"}} = Interface.fetch_method(Player, "Title")

    assert Interface.fetch_property(Player, "title") == :error
    assert Interface.fetch_method(Player, "Volume") == :error
    assert Interface.fetch_property(Shapes, "Both") == :error
  end

  defmodule Mover do
    use DBus.Interface, name: "org.example.exdbus.Mover"

    signal "Stopped"

    signal "Moved" do
      arg "to", "(ii)"
      annotation "org.freedesktop.DBus.Deprecated", "true"
      arg "options", "a{sv}"
    end

    method "Moved"
    property "Moved", "b", :read
  end

  test "a signal has its arguments, with no direction, and its signature" do
    assert Enum.map(Mover.__dbus_interface__().signals, & &1.name) == ["Stopped", "Moved"]

    assert Interface.fetch_signal(Mover, "Stopped") ==
             {:ok, %Signal{name: "Stopped", args: [], signature: "", types: []}}

    assert Interface.fetch_signal(Mover, "Moved") ==
             {:ok,
              %Signal{
                name: "Moved",
                args: [%Arg{name: "to", type: "(ii)"}, %Arg{name: "options", type: "a{sv}"}],
                signature: "(ii)a{sv}",
                types: [{:struct, [:int32, :int32]}, {:dict, :string, :variant}],
                annotations: [{"org.freedesktop.DBus.Deprecated", "true"}]
              }}

    assert Interface.fetch_signal(Mover, "moved") == :error
    assert Interface.fetch_signal(Shapes, "Both") == :error
  end

  test "a method, a signal and a property can have one name" do
    assert {:ok, %Method{name: "Moved"}} = Interface.fetch_method(Mover, "Moved")
    assert {:ok, %Property{name: "Moved"}} = Interface.fetch_property(Mover, "Moved")
  end

  describe "the functions for a client" do
    # `state` and `State` are NetworkManager's, `SetStatus` and `status` those of the
    # session manager of GNOME, and `Devices` with `GetDevices` NetworkManager's again.
    defmodule Desktop do
      use DBus.Interface, name: "org.example.exdbus.Desktop"

      property "State", "u", :read
      property "status", "u", :readwrite
      property "Devices", "ao", :read
      property "status-text", "s", :readwrite
      property "Secret", "s", :write

      method "state" do
        arg "state", "u", :out
      end

      method "SetStatus" do
        arg "status", "u", :in
      end

      method "GetDevices" do
        arg "devices", "ao", :out
      end

      # The same function as `state`, and then the same name with another arity.
      method "State"

      method "Status" do
        arg "a", "s", :in
        arg "b", "s", :in
      end
    end

    # What Elixir or the library reserve, and names that are fine after all.
    defmodule Reserved do
      use DBus.Interface, name: "org.example.exdbus.Reserved"

      property "Signal", "s", :read
      property "é", "s", :read
      property "module-info", "s", :read
      signal "Nothing"

      method "Quote" do
        arg "text", "s", :in
      end

      method "Mine"
      method "Def", do: arg("a", "s", :in)
      method "End"
      method "Send", do: arg("a", "s", :in)

      def mine(object), do: {:mine, object}
      def forward(object), do: Kernel.send(self(), {:forwarded, object})
    end

    test "are named after the members, and a method goes before a property" do
      assert functions(Desktop) == [
               devices: 1,
               get_devices: 1,
               set_secret: 2,
               set_status: 2,
               set_status_text: 2,
               state: 1,
               status: 1,
               status: 3,
               status_text: 1
             ]

      # Nothing is sent: the reason names what was called.
      nowhere = DBus.RemoteObject.new(:session, "nowhere", "/")
      assert Desktop.state(nowhere) == {:error, {:invalid_destination, "nowhere"}}
      assert doc(Hello.Interface, :say_hello, 2) =~ "the method `SayHello`"
    end

    test "leave out what Elixir, the library or the module have" do
      assert functions(Reserved) == [def: 2, end: 1, forward: 1, mine: 1, send: 2]
      assert Reserved.mine(1) == {:mine, 1}
    end

    test "have a documentation, with the names and the types of the arguments" do
      assert signature(Hello.Interface, :say_hello, 2) == "say_hello(object, name)"
      assert signature(Hello.Interface, :set_greeting, 2) == "set_greeting(object, value)"
      assert signature(Panel.Interface, :get_layout, 3) =~ "(object, parent_id, property_names)"

      assert doc(Panel.Interface, :get_layout, 3) == """
             Calls the method `GetLayout` of `org.example.exdbus.Panel`.

             It takes `parentId` (`i`), `propertyNames` (`as`).

             It returns `revision` (`u`), `layout` (`(ia{sv})`).

             See `DBus.RemoteObject.call/4`.
             """

      assert doc(Panel.Interface, :attach, 2) =~ "are to be closed, with `:dbus_fd.close/1`"
    end

    test "have a spec, from the types" do
      error = "{:error, DBus.RemoteObject.error()}"
      no_number = ":nan | :infinity | :neg_infinity"

      for {module, function, expected} <- [
            {Hello.Interface, {:say_hello, 2},
             "say_hello(DBus.RemoteObject.t(), String.t()) :: {:ok, String.t()} | #{error}"},
            {Panel.Interface, {:reset, 1}, "reset(DBus.RemoteObject.t()) :: :ok | #{error}"},
            {Panel.Interface, {:paint, 3},
             "paint(DBus.RemoteObject.t(), binary() | [byte()], number() | #{no_number}) :: " <>
               "{:ok, binary()} | #{error}"},
            {Panel.Interface, {:get_layout, 3},
             "get_layout(DBus.RemoteObject.t(), integer(), [String.t()]) :: " <>
               "{:ok, {non_neg_integer(), {integer(), %{optional(String.t()) => term()}}}} | " <>
               error},
            {Panel.Interface, {:attach, 2},
             "attach(DBus.RemoteObject.t(), %{optional(String.t()) => :dbus_fd.fd()}) :: " <>
               "{:ok, {:dbus_fd.fd(), [:dbus_fd.fd()]}} | #{error}"},
            {Panel.Interface, {:set_level, 2},
             "set_level(DBus.RemoteObject.t(), number() | #{no_number}) :: :ok | #{error}"},
            {Panel.Interface, {:level, 1},
             "level(DBus.RemoteObject.t()) :: {:ok, float() | #{no_number}} | #{error}"}
          ] do
        assert spec(module, function) == expected
      end
    end

    test "take any name for an argument" do
      source = """
      defmodule DBus.InterfaceTest.Arguments do
        use DBus.Interface, name: "org.example.exdbus.Arguments"

        method "Frob" do
          arg "", "s", :in
          arg "a & b", "s", :in
          arg "arg1", "s", :in
        end

        for {method, name} <- [{"A", "end"}, {"B", "object"}, {"C", "_x"}, {"D", "same"}] do
          method method do
            arg name, "s", :in
            arg "same", "s", :in
          end
        end
      end
      """

      # ExUnit compiles without the documentation.
      docs = Code.get_compiler_option(:docs)
      Code.put_compiler_option(:docs, true)
      on_exit(fn -> Code.put_compiler_option(:docs, docs) end)

      assert [{module, beam}] = Code.compile_string(source)
      assert functions(module) == [a: 3, b: 3, c: 3, d: 3, frob: 4]
      assert signature(beam, :frob, 4) == "frob(object, arg1, arg2, arg3)"
      assert signature(beam, :d, 3) == "d(object, arg1, arg2)"
    end

    defp functions(module) do
      Enum.sort(module.__info__(:functions)) -- [__dbus_interface__: 0]
    end

    defp doc(module, name, arity),
      do: module |> fetch_doc(name, arity) |> elem(3) |> Map.get("en")

    defp signature(module, name, arity) do
      module |> fetch_doc(name, arity) |> elem(2) |> Enum.join()
    end

    defp fetch_doc(beam, name, arity) when is_binary(beam) do
      {:ok, {_module, [{~c"Docs", docs}]}} = :beam_lib.chunks(beam, [~c"Docs"])
      docs |> :erlang.binary_to_term() |> elem(6) |> List.keyfind!({:function, name, arity}, 0)
    end

    defp fetch_doc(module, name, arity) do
      module |> Code.fetch_docs() |> elem(6) |> List.keyfind!({:function, name, arity}, 0)
    end

    defp spec(module, {name, _arity} = function) do
      {:ok, specs} = Code.Typespec.fetch_specs(module)
      {^function, [spec]} = List.keyfind!(specs, function, 0)

      name
      |> Code.Typespec.spec_to_quoted(spec)
      |> Macro.to_string()
      |> String.replace(~r/\s+/, " ")
    end
  end

  describe "refused when it compiles:" do
    test "a method or a signal whose name cannot be sent" do
      for member <- ["method", "signal"],
          name <- ["", "Two words", "a-b", "a.b", "1st", "Né", String.duplicate("a", 256)] do
        assert %{line: 3, description: description} = refused("#{member} #{inspect(name)}")
        assert description =~ "#{member} #{inspect(name)} is no valid name"
      end

      assert %{line: 3, description: "the name of a signal" <> _} = refused("signal :frob")
    end

    test "a method or a signal in an interface whose name cannot be sent" do
      for name <- ["Hello", "org.example.", "org.1st", "org.a-b"],
          {member, cannot} <- [{"method", "be called on"}, {"signal", "be sent from"}] do
        use = "use DBus.Interface, name: #{inspect(name)}"
        source = ~s(property "a-b", "s", :read\n#{member} "B")
        assert %{line: 4, description: description} = refused(source, use)
        assert description =~ "cannot #{cannot} #{inspect(name)}"
      end
    end

    test "a signal declared twice, at its second declaration" do
      assert %{line: 4, description: description} =
               refused(~s(signal "Frob"\nsignal "Frob", do: arg("a", "s"\)))

      assert description =~ ~s(signal "Frob" is already declared)
    end

    test "an argument of a signal with a direction, or of a method without" do
      for direction <- [":in", ":out"] do
        assert %{line: 4, description: description} =
                 refused(~s(signal "Frob" do\n  arg "a", "s", #{direction}\nend))

        assert description == ~s(argument "a" of signal "Frob" has no direction: it only goes out)
      end

      assert %{line: 4, description: description} =
               refused(~s(method "Frob" do\n  arg "a", "s"\nend))

      assert description == ~s(argument "a" of method "Frob" needs a direction, :in or :out)
    end

    test "an argument of a signal that is not one complete type, or holds a descriptor" do
      for {type, reason} <- [{"ss", "2 complete types"}, {"a{sh}", "file descriptor"}] do
        assert %{line: 4, description: description} =
                 refused(~s(signal "Frob" do\n  arg "a", "#{type}"\nend))

        assert description =~ reason
      end
    end

    test "a declaration inside a signal" do
      assert %{line: 4, description: ~s(signal "In" is declared inside signal "Out")} =
               refused(~s(signal "Out" do\n  signal "In"\nend))
    end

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

    test "a property whose type is not exactly one complete type" do
      for {type, reason} <- [
            {"ss", ~s(property "Bad" has the type "ss", which is 2 complete types)},
            {"", "0 complete types"},
            {"a", "cut short"},
            {"{sv}", "invalid D-Bus signature"},
            {:string, ~s(the type of property "Bad" is a D-Bus signature)}
          ] do
        error = refused(~s(property "Good", "s", :read\nproperty "Bad", #{inspect(type)}, :read))

        assert {type, error.line} == {type, 4}
        assert error.description =~ reason
      end
    end

    test "a property that holds a file descriptor, at any depth" do
      for type <- ["h", "ah", "a{s(ih)}"] do
        assert %{line: 3, description: description} =
                 refused(~s(property "Bad", "#{type}", :read))

        assert description =~ "file descriptor"
      end
    end

    test "another access, or another policy" do
      assert %{line: 3, description: description} = refused(~s(property "Bad", "s", :rw))
      assert description =~ "the access :rw"

      for policy <- [":sometimes", "nil", ~s("const")] do
        assert %{line: 3, description: description} =
                 refused(~s(property "Bad", "s", :read, emits_changed: #{policy}))

        assert description =~ "emits_changed: #{policy}, which is none of"
      end
    end

    test "an option of a property that does not exist" do
      for opts <- ["emit_changed: false", ":const", "emits_changed: false, other: 1"] do
        assert %{line: 3, description: "the only option of property" <> _} =
                 refused(~s(property "Bad", "s", :read, #{opts}))
      end
    end

    test "a constant that can be written" do
      assert %{line: 3, description: description} =
               refused(~s(property "Bad", "s", :readwrite, emits_changed: :const))

      assert description =~ "can be written"
    end

    test "a policy, whatever it is, on a property that cannot be read" do
      for policy <- ["true", ":invalidates", ":const", "false"] do
        assert %{line: 3, description: description} =
                 refused(~s(property "Bad", "s", :write, emits_changed: #{policy}))

        assert description =~ "it cannot be read"
      end
    end

    test "the annotation of the policy written by hand, on a property or on the interface" do
      annotation = ~s(annotation "org.freedesktop.DBus.Property.EmitsChangedSignal", "false")

      assert %{line: 3, description: description} = refused(annotation)
      assert description =~ "emits_changed:"

      assert %{line: 4, description: description} =
               refused(~s(property "Bad", "s", :read do\n  #{annotation}\nend))

      assert description =~ "emits_changed:"
    end

    test "a property declared twice, at its second declaration" do
      assert %{line: 5, description: description} =
               refused("""
               property "Frob", "s", :read
               method "Frob"
               property "Frob", "u", :write
               """)

      assert description =~ ~s(property "Frob" is already declared)
    end

    test "a declaration inside a property, or a property inside a method" do
      for {inside, what} <- [
            {~s(arg "a", "s", :in),
             ~s(argument "a" is declared outside of a method and of a signal)},
            {~s(method "In"), ~s(method "In" is declared inside property "Out")},
            {~s(property "In", "s", :read), ~s(property "In" is declared inside property "Out")}
          ] do
        assert %{line: 4, description: ^what} =
                 refused(~s(property "Out", "s", :read do\n  #{inside}\nend))
      end

      assert %{line: 4, description: ~s(property "In" is declared inside method "Out")} =
               refused(~s(method "Out" do\n  property "In", "s", :read\nend))
    end

    test "a name that is missing or is not a string" do
      assert %{line: 3, description: "the name of a property" <> _} =
               refused("property :frob, \"s\", :read")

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
