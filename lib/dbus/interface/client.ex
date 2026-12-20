defmodule DBus.Interface.Client do
  @moduledoc false
  # The functions that a contract has for its client: which ones, and their code.
  # `DBus.Interface` generates them, and its documentation says what they are.
  alias DBus.Interface
  alias DBus.Interface.{Method, Property}
  alias DBus.RemoteObject

  @type kind() :: :call | :get | :set

  # The macros that a contract uses: a function of the same name and arity would not
  # compile with a call to the macro in the same module.
  @macros [
    method: 1,
    method: 2,
    signal: 1,
    signal: 2,
    arg: 2,
    arg: 3,
    property: 3,
    property: 4,
    property: 5,
    annotation: 2
  ]

  # Those that the compiler writes in every module.
  @compiler [module_info: 0, module_info: 1, __info__: 1]

  # An argument named so is written `arg1`. `object` is the first parameter of them all.
  @not_parameters ~w(object true false nil when and or not in fn do end catch rescue after else)

  @doc """
  The functions of a contract, each with what it does and its member.

  `defined?` tells those that the module has already.
  """
  @spec functions(Interface.t(), defined? :: ({atom(), arity()} -> boolean())) ::
          [{{atom(), arity()}, kind(), Method.t() | Property.t()}]
  def functions(%Interface{} = interface, defined?) do
    # The methods come first: they have the function that a property wants too.
    wanted =
      Enum.flat_map(interface.methods, &wanted/1) ++
        Enum.flat_map(interface.properties, &wanted/1)

    wanted
    |> Enum.filter(fn {function, _kind, _member} ->
      possible?(function) and not defined?.(function)
    end)
    |> Enum.uniq_by(fn {function, _kind, _member} -> function end)
  end

  defp wanted(%Method{} = method) do
    [{{Interface.function_name(method.name), length(method.in) + 1}, :call, method}]
  end

  defp wanted(%Property{} = property) do
    name = Interface.function_name(property.name)
    get = {{name, 1}, :get, property}
    set = {{:"set_#{name}", 2}, :set, property}

    case property.access do
      :read -> [get]
      :write -> [set]
      :readwrite -> [get, set]
    end
  end

  defp possible?({name, arity} = function) do
    Atom.to_string(name) =~ ~r/\A[a-z_][a-z0-9_]*\z/ and
      function not in @macros and function not in @compiler and
      not Macro.special_form?(name, arity)
  end

  @doc """
  The code of a function, of the contract named `interface`.
  """
  @spec define({{atom(), arity()}, kind(), Method.t() | Property.t()}, interface :: String.t()) ::
          Macro.t()
  def define({{name, _arity}, :call, method}, interface) do
    parameters = parameters(method.in)
    types = Enum.map(method.in_types, &type(&1, :in))

    quote do
      @doc unquote(method_doc(method, interface))
      @spec unquote(name)(unquote(RemoteObject).t(), unquote_splicing(types)) ::
              unquote(result_type(method.out_types))
      def unquote(name)(object, unquote_splicing(parameters)) do
        unquote(__MODULE__).call(object, __MODULE__, unquote(method.name), unquote(parameters))
      end
    end
  end

  def define({{name, _arity}, :get, property}, interface) do
    quote do
      @doc unquote("""
           Reads the property `#{property.name}` of `#{interface}`, of type `#{property.type}`.

           See `DBus.RemoteObject.get/3`.
           """)
      @spec unquote(name)(unquote(RemoteObject).t()) ::
              unquote(result_type([property.dbus_type]))
      def unquote(name)(object) do
        unquote(RemoteObject).get(object, __MODULE__, unquote(property.name))
      end
    end
  end

  def define({{name, _arity}, :set, property}, interface) do
    quote do
      @doc unquote("""
           Writes the property `#{property.name}` of `#{interface}`, of type `#{property.type}`.

           See `DBus.RemoteObject.set/4`.
           """)
      @spec unquote(name)(unquote(RemoteObject).t(), unquote(type(property.dbus_type, :in))) ::
              unquote(result_type([]))
      def unquote(name)(object, value) do
        unquote(RemoteObject).set(object, __MODULE__, unquote(property.name), value)
      end
    end
  end

  @doc """
  Calls a method for its function, which returns the values and not the list of them.
  """
  @spec call(RemoteObject.t(), module(), String.t(), [term()]) ::
          :ok | {:ok, term()} | {:error, RemoteObject.error()}
  def call(object, interface, method, args) do
    case RemoteObject.call(object, interface, method, args) do
      {:ok, []} -> :ok
      {:ok, [value]} -> {:ok, value}
      {:ok, values} -> {:ok, List.to_tuple(values)}
      {:error, reason} -> {:error, reason}
    end
  end

  defp method_doc(method, interface) do
    """
    Calls the method `#{method.name}` of `#{interface}`.
    #{args_doc("It takes", method.in)}#{args_doc("It returns", method.out)}#{fds_doc(method)}
    See `DBus.RemoteObject.call/4`.
    """
  end

  defp args_doc(_verb, []), do: ""

  defp args_doc(verb, args) do
    "\n#{verb} " <> Enum.map_join(args, ", ", &"`#{&1.name}` (`#{&1.type}`)") <> ".\n"
  end

  # The letter means nothing else in a signature.
  defp fds_doc(method) do
    if String.contains?(method.out_signature, "h") do
      "\nThe file descriptors (`h`) that it returns are to be closed, with `:dbus_fd.close/1`.\n"
    else
      ""
    end
  end

  # The names of the arguments are for who reads the documentation. They can be any string,
  # or twice the same, and then the parameters are numbered.
  defp parameters(args) do
    names = Enum.map(args, &(&1.name |> Interface.function_name() |> Atom.to_string()))

    names =
      if names == Enum.uniq(names) and Enum.all?(names, &parameter?/1) do
        names
      else
        Enum.map(1..length(args)//1, &"arg#{&1}")
      end

    Enum.map(names, &Macro.var(String.to_atom(&1), __MODULE__))
  end

  defp parameter?(name), do: name =~ ~r/\A[a-z][a-z0-9_]*\z/ and name not in @not_parameters

  defp result_type(types) do
    error = quote do: {:error, unquote(RemoteObject).error()}

    case Enum.map(types, &type(&1, :out)) do
      [] -> quote do: :ok | unquote(error)
      [type] -> quote do: {:ok, unquote(type)} | unquote(error)
      types -> quote do: {:ok, {unquote_splicing(types)}} | unquote(error)
    end
  end

  # What a value is in Elixir, given (`:in`) or returned (`:out`): `DBus.Message` takes a
  # little more than it returns.
  defp type(type, _direction) when type in [:string, :object_path, :signature] do
    quote do: String.t()
  end

  defp type(:boolean, _direction), do: quote(do: boolean())
  defp type(:byte, _direction), do: quote(do: byte())
  # A NaN and the infinities are values of D-Bus, and no float of Erlang.
  defp type(:double, :in), do: quote(do: number() | :nan | :infinity | :neg_infinity)
  defp type(:double, :out), do: quote(do: float() | :nan | :infinity | :neg_infinity)
  defp type(type, _direction) when type in [:int16, :int32, :int64], do: quote(do: integer())

  defp type(type, _direction) when type in [:uint16, :uint32, :uint64] do
    quote do: non_neg_integer()
  end

  defp type(:unix_fd, _direction), do: quote(do: :dbus_fd.fd())
  defp type(:variant, _direction), do: quote(do: term())
  defp type({:array, :byte}, :in), do: quote(do: binary() | [byte()])
  defp type({:array, :byte}, :out), do: quote(do: binary())
  defp type({:array, type}, direction), do: [type(type, direction)]

  defp type({:struct, types}, direction) do
    quote do: {unquote_splicing(Enum.map(types, &type(&1, direction)))}
  end

  defp type({:dict, key, value}, direction) do
    quote do: %{optional(unquote(type(key, direction))) => unquote(type(value, direction))}
  end
end
