defmodule DBus.ServiceCompileTest do
  use ExUnit.Case, async: true

  test "two objects with one path are refused, at the second" do
    error =
      refused("""
      @path "/org/example/A"
      object "/org/example/A", Hello.Server
      object "/org/example/B", Hello.Server

      object @path, Hello.Server, greeting: "Hi"
      """)

    assert error.line == 7
    assert error.description =~ ~s(object "/org/example/A" is already declared)
  end

  test "a path that is not a string is refused" do
    assert %{line: 3} = refused("object :path, Hello.Server")
  end

  test "a name that is missing or is not a string is refused" do
    for use <- ["use DBus.Service", "use DBus.Service, name: Hello"] do
      assert %{line: 2, description: description} = refused("", use)
      assert description =~ "name:"
    end
  end

  test "a service is a child of a supervisor" do
    [{module, _binary}] =
      Code.compile_string("""
      defmodule DBus.ServiceCompileTest.Child do
        use DBus.Service, name: "org.example.Child"
      end
      """)

    assert %{id: ^module, start: {^module, :start_link, [[bus: :session]]}, shutdown: :infinity} =
             Supervisor.child_spec({module, bus: :session}, [])
  end

  defp refused(declarations, use \\ ~s(use DBus.Service, name: "org.example.Refused")) do
    source = "defmodule DBus.ServiceCompileTest.Refused do\n#{use}\n#{declarations}\nend\n"
    assert_raise CompileError, fn -> Code.compile_string(source, "refused.ex") end
  end
end
