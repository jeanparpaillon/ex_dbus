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

  test "an option that is wrong, or is none, is refused" do
    for {options, text} <- [
          {"name: Hello", "name: is the name to request"},
          {~s(nam: "org.example.Hello"), ":nam is not an option"},
          {"bus: :session", ":bus is not an option"},
          {"when_taken: :queue", "when_taken: is :stop or :wait"},
          {"allow_replacement: :yes", "allow_replacement: is true or false"},
          {"replace_existing: 1", "replace_existing: is true or false"},
          {~s(notify: "me"), "notify: is a pid or the name"},
          {~s("org.example.Hello"), "keyword list"}
        ] do
      assert %{line: 2, description: description} = refused("", "use DBus.Service, #{options}")
      assert description =~ text
    end
  end

  test "a service is a child of a supervisor" do
    [{module, _binary}] =
      Code.compile_string("""
      defmodule DBus.ServiceCompileTest.Child do
        use DBus.Service, name: "org.example.Child"
      end
      """)

    assert Supervisor.child_spec({module, bus: :session}, []) == %{
             id: module,
             start: {module, :start_link, [[bus: :session]]},
             restart: :transient,
             shutdown: :infinity
           }
  end

  defp refused(declarations, use \\ ~s(use DBus.Service, name: "org.example.Refused")) do
    source = "defmodule DBus.ServiceCompileTest.Refused do\n#{use}\n#{declarations}\nend\n"
    assert_raise CompileError, fn -> Code.compile_string(source, "refused.ex") end
  end
end
