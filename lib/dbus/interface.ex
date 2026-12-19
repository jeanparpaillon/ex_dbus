defmodule DBus.Interface do
  @moduledoc """
  The contract of a D-Bus interface: its name, its methods and its properties.

      defmodule Hello.Interface do
        use DBus.Interface, name: "org.example.Hello"

        property "Greeting", "s", :readwrite
        property "Version", "s", :read, emits_changed: :const

        method "Ping"

        method "SayHello" do
          arg "name", "s", :in
          arg "message", "s", :out
        end
      end

  It is data, and no behaviour. It names no object path and no handler, so the
  process that serves the interface and the one that calls it can share it.

  ## Declarations

    * `method/1` and `method/2` declare a method, without or with arguments;
    * `arg/3`, inside a method, declares an argument. The arguments of each
      direction are in the order they are written;
    * `property/3`, `property/4` and `property/5` declare a property: its type, who
      can read and write it, and what a client is told when it changes;
    * `annotation/2` says something of the method or the property it is written in,
      or of the interface outside of any, to whoever reads the contract.

  A type is one complete type, as D-Bus writes it: `"s"`, `"a{sv}"`, `"(ss)"`. Two
  strings are two arguments, and not one of type `"ss"`.

  A contract is checked when it compiles. A type that is not one complete type, a
  direction that is neither `:in` nor `:out`, or a method declared twice is a
  `CompileError` at the line of the declaration. D-Bus has no overloading here:
  one member, one signature. A property and a method can have one name, since
  D-Bus never takes one for the other.

  ## Properties

  The access of a property is `:read`, `:write` or `:readwrite`. `emits_changed:`
  is what a client is told when the value changes, and so how long it can keep one
  it has read:

  | `emits_changed:` | When the value changes |
  |---|---|
  | `true`, the default | the new value is sent |
  | `:invalidates` | the name of the property is sent, without the value |
  | `:const` | it never does, as long as the object lives |
  | `false` | nothing is sent |

  These do not compile either:

    * `:const` on a property that can be written;
    * `emits_changed:` on a `:write` property: its value cannot be read, so it is
      never announced;
    * the annotation `org.freedesktop.DBus.Property.EmitsChangedSignal` on a
      property or on the interface: the library writes it, from `emits_changed:`;
    * a type with an `h`: a property cannot hold a file descriptor.

  `c:DBus.Server.handle_get/3` gives their values, and `c:DBus.Server.handle_set/4`
  takes new ones. Telling a client that one changed is not there yet.

  ## XML

  `to_xml/1` writes a contract in the format of D-Bus introspection, which is
  what the tools that generate bindings for other languages read.

  ## Formatting

  For `mix format` to keep the declarations without parentheses, import the
  configuration of this library in the `.formatter.exs` of the project:

      [import_deps: [:ex_dbus]]
  """
  alias DBus.Message

  defmodule Arg do
    @moduledoc """
    An argument of a method: its name, and its type as D-Bus writes it.
    """
    @enforce_keys [:name, :type]
    defstruct [:name, :type]

    @type t() :: %__MODULE__{name: String.t(), type: String.t()}
  end

  defmodule Method do
    @moduledoc """
    A method of an interface.

    `in` and `out` are the arguments of the call and of its reply. The signature
    of each is there written (`in_signature`, `"su"`) and parsed (`in_types`,
    `[:string, :uint32]`). `annotations` are pairs of a name and a value.
    """
    alias DBus.Interface.Arg
    alias DBus.Message

    @enforce_keys [:name]
    defstruct [
      :name,
      in: [],
      in_signature: "",
      in_types: [],
      out: [],
      out_signature: "",
      out_types: [],
      annotations: []
    ]

    @type t() :: %__MODULE__{
            name: String.t(),
            in: [Arg.t()],
            in_signature: String.t(),
            in_types: [Message.dbus_type()],
            out: [Arg.t()],
            out_signature: String.t(),
            out_types: [Message.dbus_type()],
            annotations: [{name :: String.t(), value :: String.t()}]
          }
  end

  defmodule Property do
    @moduledoc """
    A property of an interface.

    Its type is there as D-Bus writes it (`type`, `"as"`) and parsed (`dbus_type`,
    `{:array, :string}`). `emits_changed` is `false` for a property that can only be
    written. `annotations` are pairs of a name and a value, without the one that
    says `emits_changed` in the XML.
    """
    alias DBus.Message

    @enforce_keys [:name, :type, :dbus_type, :access]
    defstruct [:name, :type, :dbus_type, :access, emits_changed: true, annotations: []]

    @typedoc """
    What a client can do with the value.
    """
    @type access() :: :read | :write | :readwrite

    @typedoc """
    What a client is told when the value changes, as `DBus.Interface` lists it.
    """
    @type emits_changed() :: true | :invalidates | :const | false

    @type t() :: %__MODULE__{
            name: String.t(),
            type: String.t(),
            dbus_type: Message.dbus_type(),
            access: access(),
            emits_changed: emits_changed(),
            annotations: [{name :: String.t(), value :: String.t()}]
          }
  end

  @enforce_keys [:name]
  defstruct [:name, methods: [], properties: [], annotations: []]

  @typedoc """
  A contract, with its methods, its properties and its annotations, each in the
  order they are declared.
  """
  @type t() :: %__MODULE__{
          name: String.t(),
          methods: [Method.t()],
          properties: [Property.t()],
          annotations: [{name :: String.t(), value :: String.t()}]
        }

  # What is declared so far, in the module being compiled: the interface, and the
  # method or the property whose block is being evaluated or `nil`. Both hold their
  # lists in reverse order.
  @interface :__dbus_interface__
  @open_member :__dbus_open_member__

  @emits_changed_annotation "org.freedesktop.DBus.Property.EmitsChangedSignal"

  @doc """
  Returns the method of a contract with a given name.

      iex> {:ok, method} = DBus.Interface.fetch_method(Hello.Interface, "SayHello")
      iex> method.in_signature
      "s"
      iex> DBus.Interface.fetch_method(Hello.Interface, "SayGoodbye")
      :error
  """
  @spec fetch_method(module(), member :: String.t()) :: {:ok, Method.t()} | :error
  def fetch_method(module, member) do
    case Enum.find(module.__dbus_interface__().methods, &(&1.name == member)) do
      nil -> :error
      method -> {:ok, method}
    end
  end

  @doc """
  Returns the property of a contract with a given name.

      iex> {:ok, property} = DBus.Interface.fetch_property(Hello.Interface, "Greeting")
      iex> {property.type, property.access}
      {"s", :readwrite}
      iex> DBus.Interface.fetch_property(Hello.Interface, "SayHello")
      :error
  """
  @spec fetch_property(module(), name :: String.t()) :: {:ok, Property.t()} | :error
  def fetch_property(module, name) do
    case Enum.find(module.__dbus_interface__().properties, &(&1.name == name)) do
      nil -> :error
      property -> {:ok, property}
    end
  end

  @doc """
  Writes a contract as a document of D-Bus introspection.

      iex> DBus.Interface.to_xml(Hello.Interface)
      \"\"\"
      <!DOCTYPE node PUBLIC "-//freedesktop//DTD D-BUS Object Introspection 1.0//EN"
       "http://www.freedesktop.org/standards/dbus/1.0/introspect.dtd">
      <node>
        <interface name="org.example.Hello">
          <method name="SayHello">
            <arg name="name" type="s" direction="in"/>
            <arg name="message" type="s" direction="out"/>
          </method>
          <property name="Greeting" type="s" access="readwrite"/>
        </interface>
      </node>
      \"\"\"

  Saved in a file, it is what `gdbus-codegen` or `qdbusxml2cpp` takes.
  """
  @spec to_xml(module()) :: String.t()
  def to_xml(module), do: DBus.Introspection.to_xml([module.__dbus_interface__()], [])

  @doc false
  defmacro __using__(opts) do
    quote do
      import DBus.Interface,
        only: [
          method: 1,
          method: 2,
          arg: 3,
          property: 3,
          property: 4,
          property: 5,
          annotation: 2
        ]

      @before_compile DBus.Interface

      DBus.Interface.__start__(__MODULE__, unquote(opts), unquote(location(__CALLER__)))
    end
  end

  @doc false
  defmacro __before_compile__(env) do
    interface = Module.get_attribute(env.module, @interface)

    interface = %{
      interface
      | methods: Enum.reverse(interface.methods),
        properties: Enum.reverse(interface.properties),
        annotations: Enum.reverse(interface.annotations)
    }

    quote do
      @doc false
      def __dbus_interface__, do: unquote(Macro.escape(interface))
    end
  end

  @doc """
  Declares a method with no argument, that returns nothing.
  """
  defmacro method(name) do
    declare_method(name, nil, __CALLER__)
  end

  @doc """
  Declares a method, whose arguments are declared in the block with `arg/3`.
  """
  defmacro method(name, do: block) do
    declare_method(name, block, __CALLER__)
  end

  @doc """
  Declares an argument of the method it is written in.

  `direction` is `:in` for an argument of the call, and `:out` for a value the
  method returns.
  """
  defmacro arg(name, type, direction) do
    quote do
      DBus.Interface.__arg__(
        __MODULE__,
        unquote(name),
        unquote(type),
        unquote(direction),
        unquote(location(__CALLER__))
      )
    end
  end

  @doc """
  Declares a property: its name, its type, and its access, which is `:read`, `:write`
  or `:readwrite`.
  """
  defmacro property(name, type, access) do
    declare_property(name, type, access, [], nil, __CALLER__)
  end

  @doc """
  Declares a property with options, or with a block for `annotation/2`.

      property "Version", "s", :read, emits_changed: :const

  `emits_changed:` is the only option. The module documentation lists its values.
  """
  defmacro property(name, type, access, opts) do
    # A block alone takes the place of the options, and one written `do:` is among
    # them.
    {block, opts} = if Keyword.keyword?(opts), do: Keyword.pop(opts, :do), else: {nil, opts}
    declare_property(name, type, access, opts, block, __CALLER__)
  end

  @doc """
  Declares a property with options, and with a block for `annotation/2`.

      property "Volume", "d", :readwrite, emits_changed: :invalidates do
        annotation "org.freedesktop.DBus.Deprecated", "true"
      end
  """
  defmacro property(name, type, access, opts, do: block) do
    declare_property(name, type, access, opts, block, __CALLER__)
  end

  @doc """
  Annotates the method or the property it is written in or, outside of any, the
  interface.

      method "SayHi" do
        annotation "org.freedesktop.DBus.Deprecated", "true"
        arg "name", "s", :in
      end

  The name and the value are strings, and an element has one annotation of a name.
  The specification lists the well-known ones, in "Introspection Data Format".

  An annotation is for whoever reads the contract, and changes nothing to how a
  method is served: one with `org.freedesktop.DBus.Method.NoReply` is answered.
  What a property announces is not said with one, but with `emits_changed:`.
  """
  defmacro annotation(name, value) do
    quote do
      DBus.Interface.__annotation__(
        __MODULE__,
        unquote(name),
        unquote(value),
        unquote(location(__CALLER__))
      )
    end
  end

  # The macros only say where a declaration is. The functions below do the work
  # when the body of the module is evaluated, so that a name or a type can be any
  # expression there, such as a module attribute.
  defp declare_method(name, block, caller) do
    location = location(caller)

    quote do
      DBus.Interface.__open_method__(__MODULE__, unquote(name), unquote(location))
      unquote(block)
      DBus.Interface.__close_method__(__MODULE__, unquote(location))
    end
  end

  defp declare_property(name, type, access, opts, block, caller) do
    location = location(caller)

    quote do
      DBus.Interface.__open_property__(
        __MODULE__,
        unquote(name),
        unquote(type),
        unquote(access),
        unquote(opts),
        unquote(location)
      )

      unquote(block)
      DBus.Interface.__close_property__(__MODULE__)
    end
  end

  defp location(env), do: [file: env.file, line: env.line]

  @doc false
  def __start__(module, opts, location) do
    name =
      case Keyword.fetch(opts, :name) do
        {:ok, name} -> name
        :error -> error!(location, "use DBus.Interface needs the name of the interface, name:")
      end

    check_name!(name, "an interface", location)
    Module.put_attribute(module, @interface, %__MODULE__{name: name})
    Module.put_attribute(module, @open_member, nil)
  end

  @doc false
  def __open_method__(module, name, location) do
    check_name!(name, "a method", location)

    check_not_inside!(module, "method #{inspect(name)}", location)

    if Enum.any?(Module.get_attribute(module, @interface).methods, &(&1.name == name)) do
      error!(location, "method #{inspect(name)} is already declared: a member has one signature")
    end

    Module.put_attribute(module, @open_member, %Method{name: name})
  end

  @doc false
  def __open_property__(module, name, type, access, opts, location) do
    check_name!(name, "a property", location)
    what = "property #{inspect(name)}"
    check_not_inside!(module, what, location)

    if Enum.any?(Module.get_attribute(module, @interface).properties, &(&1.name == name)) do
      error!(location, "#{what} is already declared")
    end

    dbus_type = check_type!(what, type, location)

    # The letter means nothing else in a signature.
    if String.contains?(type, "h") do
      error!(
        location,
        "#{what} has the type #{inspect(type)}, with a file descriptor (h), " <>
          "which a property cannot hold"
      )
    end

    if access not in [:read, :write, :readwrite] do
      error!(
        location,
        "#{what} has the access #{inspect(access)}, " <>
          "which is none of :read, :write and :readwrite"
      )
    end

    Module.put_attribute(module, @open_member, %Property{
      name: name,
      type: type,
      dbus_type: dbus_type,
      access: access,
      emits_changed: emits_changed!(what, access, opts, location)
    })
  end

  @doc false
  def __close_property__(module) do
    property = Module.get_attribute(module, @open_member)
    property = %{property | annotations: Enum.reverse(property.annotations)}

    interface = Module.get_attribute(module, @interface)
    interface = %{interface | properties: [property | interface.properties]}
    Module.put_attribute(module, @interface, interface)
    Module.put_attribute(module, @open_member, nil)
  end

  defp emits_changed!(_what, :write, [], _location), do: false
  defp emits_changed!(_what, _access, [], _location), do: true

  defp emits_changed!(what, :write, [emits_changed: _policy], location) do
    error!(
      location,
      "#{what} has emits_changed:, but it cannot be read: its value is never announced"
    )
  end

  defp emits_changed!(what, :readwrite, [emits_changed: :const], location) do
    error!(location, "#{what} can be written, so it cannot have emits_changed: :const")
  end

  defp emits_changed!(_what, _access, [emits_changed: policy], _location)
       when policy in [true, :invalidates, :const, false],
       do: policy

  defp emits_changed!(what, _access, [emits_changed: policy], location) do
    error!(
      location,
      "#{what} has emits_changed: #{inspect(policy)}, " <>
        "which is none of true, :invalidates, :const and false"
    )
  end

  defp emits_changed!(what, _access, opts, location) do
    error!(location, "the only option of #{what} is emits_changed:, got: #{inspect(opts)}")
  end

  @doc false
  def __arg__(module, name, type, direction, location) do
    check_name!(name, "an argument", location)
    method = Module.get_attribute(module, @open_member)

    if not is_struct(method, Method) do
      error!(location, "argument #{inspect(name)} is declared outside of a method")
    end

    if direction not in [:in, :out] do
      error!(
        location,
        "argument #{inspect(name)} has the direction #{inspect(direction)}, " <>
          "which is neither :in nor :out"
      )
    end

    check_type!("argument #{inspect(name)}", type, location)
    method = Map.update!(method, direction, &[%Arg{name: name, type: type} | &1])
    Module.put_attribute(module, @open_member, method)
  end

  @doc false
  def __annotation__(module, name, value, location) do
    check_name!(name, "an annotation", location)

    if not is_binary(value) do
      error!(
        location,
        "the value of annotation #{inspect(name)} is a string, got: #{inspect(value)}"
      )
    end

    member = Module.get_attribute(module, @open_member)
    annotated = member || Module.get_attribute(module, @interface)

    # It would say something else than what the library does. On a method it means
    # nothing.
    if name == @emits_changed_annotation and not is_struct(annotated, Method) do
      error!(
        location,
        "annotation #{inspect(name)} is written by the library: " <>
          "declare the property with emits_changed:"
      )
    end

    if List.keymember?(annotated.annotations, name, 0) do
      error!(
        location,
        "annotation #{inspect(name)} is already declared on #{inspect(annotated.name)}"
      )
    end

    annotated = %{annotated | annotations: [{name, value} | annotated.annotations]}
    Module.put_attribute(module, if(member, do: @open_member, else: @interface), annotated)
  end

  @doc false
  def __close_method__(module, location) do
    method = Module.get_attribute(module, @open_member)
    {ins, in_signature, in_types} = close_args(method.in, location)
    {outs, out_signature, out_types} = close_args(method.out, location)

    method = %{
      method
      | in: ins,
        in_signature: in_signature,
        in_types: in_types,
        out: outs,
        out_signature: out_signature,
        out_types: out_types,
        annotations: Enum.reverse(method.annotations)
    }

    interface = Module.get_attribute(module, @interface)
    interface = %{interface | methods: [method | interface.methods]}
    Module.put_attribute(module, @interface, interface)
    Module.put_attribute(module, @open_member, nil)
  end

  # Types that are each valid may still make a signature that is not: it is
  # limited to 255 bytes.
  defp close_args(reversed, location) do
    args = Enum.reverse(reversed)
    signature = Enum.map_join(args, & &1.type)
    {args, signature, parse!(signature, location)}
  end

  defp check_name!(name, _what, _location) when is_binary(name), do: :ok

  defp check_name!(name, what, location) do
    error!(location, "the name of #{what} is a string, got: #{inspect(name)}")
  end

  defp check_not_inside!(module, what, location) do
    case Module.get_attribute(module, @open_member) do
      nil ->
        :ok

      %Method{name: open} ->
        error!(location, "#{what} is declared inside method #{inspect(open)}")

      %Property{name: open} ->
        error!(location, "#{what} is declared inside property #{inspect(open)}")
    end
  end

  # Returns the type, parsed.
  defp check_type!(what, type, location) when is_binary(type) do
    case parse!(type, location) do
      [dbus_type] ->
        dbus_type

      types ->
        error!(
          location,
          "#{what} has the type #{inspect(type)}, " <>
            "which is #{length(types)} complete types and not one"
        )
    end
  end

  defp check_type!(what, type, location) do
    error!(
      location,
      "the type of #{what} is a D-Bus signature such as \"s\", " <>
        "got: #{inspect(type)}"
    )
  end

  defp parse!(signature, location) do
    Message.parse_signature!(signature)
  rescue
    error in ArgumentError -> error!(location, error.message)
  end

  @spec error!(keyword(), String.t()) :: no_return()
  defp error!(location, description) do
    raise CompileError, [description: description] ++ location
  end
end
