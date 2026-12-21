defmodule DBus.ErrorTest do
  use ExUnit.Case, async: true

  defmodule TooLong do
    use DBus.Error, name: "org.example.Error.TooLong"
  end

  test "an error has a name and a message" do
    error =
      assert_raise DBus.Error, "Come back", fn ->
        raise DBus.Error, name: "org.example.Error.Busy", message: "Come back"
      end

    assert error.name == "org.example.Error.Busy"
  end

  test "a module is the exception of one name" do
    error = assert_raise TooLong, "One name", fn -> raise TooLong, message: "One name" end
    assert error.name == "org.example.Error.TooLong"

    assert_raise TooLong, "One name", fn -> raise TooLong, "One name" end
  end

  test "the message is the name when there is none" do
    assert_raise TooLong, "org.example.Error.TooLong", fn -> raise TooLong end

    assert_raise DBus.Error, "org.example.Error.Busy", fn ->
      raise DBus.Error, name: "org.example.Error.Busy"
    end
  end

  test "the library has the common ones" do
    for {module, name} <- [
          {DBus.Error.Failed, "org.freedesktop.DBus.Error.Failed"},
          {DBus.Error.InvalidArgs, "org.freedesktop.DBus.Error.InvalidArgs"},
          {DBus.Error.NotSupported, "org.freedesktop.DBus.Error.NotSupported"},
          {DBus.Error.AccessDenied, "org.freedesktop.DBus.Error.AccessDenied"},
          {DBus.Error.InteractiveAuthorizationRequired,
           "org.freedesktop.DBus.Error.InteractiveAuthorizationRequired"}
        ] do
      assert module.exception([]).name == name
    end
  end

  # "Error names have the same restrictions as interface names."
  test "a name that a bus does not take is refused" do
    long = "org." <> String.duplicate("a", 251)
    assert DBus.Error.valid_name?(long)
    assert DBus.Error.valid_name?("_a.B_2")

    for name <-
          [nil, "", "TooLong", "org.too long", "org..a", ".org.a", "org.a.", "org.2a"] ++
            ["org.a-b", "org.a\n", "org.é", long <> "a"] do
      assert_raise ArgumentError, ~r/needs a name such as/, fn ->
        raise DBus.Error, name: name, message: "text"
      end
    end
  end

  test "a module with no valid name does not compile" do
    for opts <- ["", ", name: \"TooLong\""] do
      assert_raise ArgumentError, ~r/needs a name such as/, fn ->
        Code.compile_string("defmodule DBus.ErrorTest.Bad do\nuse DBus.Error#{opts}\nend")
      end
    end
  end
end
