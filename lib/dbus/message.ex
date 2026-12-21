defmodule DBus.Message do
  @moduledoc """
  D-Bus messages: how to build one, and how to read one.

  A call is built from a path and a member, and its reply from the call:

      call =
        DBus.Message.method_call("/org/example/Hello", "SayHello",
          interface: "org.example.Hello",
          destination: "org.example.Hello",
          signature: "s",
          args: ["Ada"]
        )

      DBus.Message.method_return(call, "s", ["Hello Ada"])
      DBus.Message.error(call, "org.example.Hello.Error.TooLong", "One name at a time")

  A signal answers nothing: `signal/4` builds it from the object that emits it.

  The connection gives a message its serial when it sends it
  (`DBus.Connection.send/2`, `DBus.Connection.reply/3`). It is there too that
  arguments which do not fit their signature are refused, with
  `{:error, {:marshal, reason}}`.

  ## Signatures

  A signature is written as D-Bus writes it, `"a{sv}"`. Its parsed form,
  `[{:dict, :string, :variant}]`, is accepted wherever the written one is.

  ## Values

  Arguments are the terms of erlang-dbus: binaries for strings, tuples for
  structures, maps for dictionaries. The type of a variant is stated with a
  `dbus_variant` record:

      require DBus.Message
      DBus.Message.dbus_variant(type: :uint32, value: 3)

  Without one, a binary is sent as a string, and an integer with a type chosen from its value.
  A list and a map are refused, and what holds them is not sent: a call, a signal or a reply.
  Their type is stated too:

      DBus.Message.dbus_variant(type: {:array, :string}, value: ["a", "b"])

  A double (`d`) is a float, or one of the atoms `:nan`, `:infinity` and `:neg_infinity`: Erlang
  has no float for these values, and any program may send them, to a server as to a client.
  **Arithmetic on one raises**, so a value that comes from the bus is checked first, with
  `is_float/1` for example. In a variant, an atom without a type is sent as a string, `:nan` as
  `"nan"`:

      DBus.Message.dbus_variant(type: :double, value: :nan)

  It is `:dbus_message` and the builders of erlang-dbus, for Elixir.
  """
  require Record

  Record.defrecord(
    :dbus_message,
    Record.extract(:dbus_message, from_lib: "dbus/include/dbus.hrl")
  )

  @type t() :: record(:dbus_message)

  Record.defrecord(
    :dbus_variant,
    Record.extract(:dbus_variant, from_lib: "dbus/include/dbus.hrl")
  )

  @typedoc "A single complete type, parsed."
  @type dbus_type() ::
          :byte
          | :boolean
          | :int16
          | :uint16
          | :int32
          | :uint32
          | :int64
          | :uint64
          | :double
          | :unix_fd
          | :string
          | :object_path
          | :signature
          | :variant
          | {:array, dbus_type()}
          | {:struct, [dbus_type()]}
          | {:dict, dbus_type(), dbus_type()}

  @typedoc "A signature, written (`\"su\"`) or parsed (`[:string, :uint32]`)."
  @type signature() :: String.t() | [dbus_type()]

  @type message_type() :: :invalid | :method_call | :method_return | :error | :signal

  @type method_call_option() ::
          {:interface, String.t() | nil}
          | {:destination, String.t() | nil}
          | {:signature, signature()}
          | {:args, [term()]}
          | {:no_reply_expected, boolean()}
          | {:no_auto_start, boolean()}
          | {:allow_interactive_authorization, boolean()}

  @type signal_option() ::
          {:destination, String.t() | nil}
          | {:signature, signature()}
          | {:args, [term()]}

  # "Header Fields" of the specification. They are macros in `dbus.hrl`, which
  # Elixir cannot read.
  @field_path 1
  @field_interface 2
  @field_member 3
  @field_error_name 4
  @field_reply_serial 5
  @field_destination 6
  @field_sender 7

  ###
  ### Builders
  ###

  @doc """
  Builds a method call.

  Options:

    * `:interface` - the interface of the member. D-Bus lets a call name none;
    * `:destination` - the name of the connection that serves the object. A bus
      needs it to route the call;
    * `:signature` - the types of the arguments, `""` by default;
    * `:args` - the list of the arguments, one element per complete type of the
      signature, `[]` by default;
    * `:no_reply_expected` - ask for no reply, neither a return nor an error;
    * `:no_auto_start` - ask the bus not to start a service to take the call;
    * `:allow_interactive_authorization` - tell the service that the caller can
      wait while it asks the user, through polkit or the like, before it allows
      the call. Give such a call a timeout long enough for a person to answer.
      Without it, a service may answer
      `org.freedesktop.DBus.Error.InteractiveAuthorizationRequired` where it
      would have asked. The specification asks a client not to set it unless it
      is asked to ("Message Format").

  An unknown option, or a signature that does not parse, raises `ArgumentError`.
  """
  @spec method_call(path :: String.t(), member :: String.t(), [method_call_option()]) :: t()
  def method_call(path, member, opts \\ []) do
    opts =
      Keyword.validate!(opts, [
        :interface,
        :destination,
        signature: "",
        args: [],
        no_reply_expected: false,
        no_auto_start: false,
        allow_interactive_authorization: false
      ])

    {body, options} = Keyword.split(opts, [:signature, :args])
    # erlang-dbus takes an option that is there as set: `nil` would be a name.
    options = Enum.reject(options, fn {_name, value} -> is_nil(value) end)

    :dbus_method_call.build(
      member,
      path,
      {parse_signature!(body[:signature]), body[:args]},
      options
    )
  end

  @doc """
  Builds the successful reply to `call`.

  `values` is the list of what the method returns, one element per complete type
  of `signature`. A method that returns nothing is still answered, with `""` and
  `[]`.
  """
  @spec method_return(call :: t(), signature(), values :: [term()]) :: t()
  def method_return(call, signature, values) do
    :dbus_method_return.build(call, parse_signature!(signature), values)
  end

  @doc """
  Builds the error that replies to `call`.

  `name` is the name of the error, formed like an interface name, and `text` the
  message a person reads.
  """
  @spec error(call :: t(), name :: String.t(), text :: String.t()) :: t()
  defdelegate error(call, name, text), to: :dbus_error, as: :build

  @doc """
  Builds a signal, which the object at `path` emits.

  `DBus.Server.emit/3` builds and sends those of a contract.

  Options:

    * `:destination` - the one connection that gets the signal. Without it, the signal
      is a broadcast: the bus gives it to every connection that has a match rule for it
      (`DBus.Bus.add_match/2`);
    * `:signature` - the types of the arguments, `""` by default;
    * `:args` - the list of the arguments, `[]` by default.

  An unknown option, or a signature that does not parse, raises `ArgumentError`.
  """
  @spec signal(
          path :: String.t(),
          interface :: String.t(),
          member :: String.t(),
          [signal_option()]
        ) :: t()
  def signal(path, interface, member, opts \\ []) do
    opts = Keyword.validate!(opts, [:destination, signature: "", args: []])
    body = {parse_signature!(opts[:signature]), opts[:args]}
    destination = if name = opts[:destination], do: [destination: name], else: []
    :dbus_signal.build(path, interface, member, body, destination)
  end

  ###
  ### Readers
  ###

  @doc """
  The type of a message.
  """
  @spec type(t()) :: message_type()
  defdelegate type(message), to: :dbus_message, as: :get_type

  @doc """
  The serial of a message, which its connection gives it: 0 until it is sent.
  """
  @spec serial(t()) :: non_neg_integer()
  defdelegate serial(message), to: :dbus_message, as: :get_serial

  @doc """
  The arguments of a message, as a list: one element per complete type of its
  signature.
  """
  @spec args(t()) :: [term()]
  defdelegate args(message), to: :dbus_message, as: :get_args

  @doc """
  The arguments of a message, as `args/1` gives them, with the type of each variant.

  A received variant is its bare value in `args/1`: an `int32` 5 and a `uint32` 5 are
  both `5`. Here each one, at any depth, is the `dbus_variant` record that a builder
  takes. The arguments are decoded a second time for it.
  """
  @spec typed_args(t()) :: [term()]
  defdelegate typed_args(message), to: :dbus_message, as: :get_typed_args

  @doc """
  The body of a message, as erlang-dbus holds it.

  For a received message it is `:undefined` without argument, the bare value for
  one argument, and a tuple for several. Two strings and one structure of two
  strings have the same body: read the arguments with `args/1`.
  """
  @spec body(t()) :: term()
  defdelegate body(message), to: :dbus_message, as: :get_body

  @doc """
  The file descriptor that an `h` value of the body stands for.

  The value is an index in the descriptors that come with the message. A
  descriptor belongs to the process that received the message, which closes it.

  This is for a message that is read by hand. A handler of a `DBus.Server` has the
  descriptors in its arguments, and its `call.message` has none.
  """
  @spec fd(index :: non_neg_integer(), t()) ::
          {:ok, non_neg_integer()} | {:error, {:bad_fd_index, term()}}
  defdelegate fd(index, message), to: :dbus_message

  @doc """
  The object path a call is made to, or a signal is emitted from.
  """
  @spec path(t()) :: String.t() | nil
  def path(message), do: field(message, @field_path)

  @doc """
  The interface of the member, or `nil`: a method call may name none.
  """
  @spec interface(t()) :: String.t() | nil
  def interface(message), do: field(message, @field_interface)

  @doc """
  The name of the method or of the signal.
  """
  @spec member(t()) :: String.t() | nil
  def member(message), do: field(message, @field_member)

  @doc """
  The unique name of the connection that sent the message.

  The bus writes it: it is `nil` in a message that did not go through one.
  """
  @spec sender(t()) :: String.t() | nil
  def sender(message), do: field(message, @field_sender)

  @doc """
  The name of the connection the message is for, or `nil`.
  """
  @spec destination(t()) :: String.t() | nil
  def destination(message), do: field(message, @field_destination)

  @doc """
  The name of an error, or `nil` for a message that is not one.
  """
  @spec error_name(t()) :: String.t() | nil
  def error_name(message), do: field(message, @field_error_name)

  @doc """
  The serial of the call a message replies to, or `nil` if it is not a reply.
  """
  @spec reply_serial(t()) :: pos_integer() | nil
  def reply_serial(message), do: field(message, @field_reply_serial)

  @doc """
  The signature of the arguments, as D-Bus writes it. It is `""` without
  argument.
  """
  @spec signature(t()) :: String.t()
  defdelegate signature(message), to: :dbus_message, as: :get_signature

  @doc """
  Tells whether the caller asked for no reply.

  `DBus.Connection.reply/3` looks at it, and sends nothing.
  """
  @spec no_reply_expected?(t()) :: boolean()
  defdelegate no_reply_expected?(message), to: :dbus_method_call, as: :no_reply_expected

  @doc """
  Tells whether the caller can wait while the service asks the user, through
  polkit or the like, before it allows the call.

  A handler reads it on `call.message` before it asks. On a call without it, an
  operation that asking would allow is refused with
  `DBus.Error.InteractiveAuthorizationRequired`, which tells the caller that it
  may call again with the flag. The library never asks, and never refuses.
  """
  @spec allow_interactive_authorization?(t()) :: boolean()
  defdelegate allow_interactive_authorization?(message),
    to: :dbus_method_call,
    as: :allow_interactive_authorization

  ###
  ### Signatures
  ###

  @doc """
  Parses a signature into the list of its complete types.

      iex> DBus.Message.parse_signature!("sa{sv}")
      [:string, {:dict, :string, :variant}]

  A signature that is parsed already is returned as it is. One that does not
  parse raises `ArgumentError`.
  """
  @spec parse_signature!(signature()) :: [dbus_type()]
  def parse_signature!(types) when is_list(types), do: types

  def parse_signature!(signature) when is_binary(signature) do
    case :dbus_message.parse_signature(signature) do
      {:ok, types} ->
        types

      {:error, {:bad_signature, :truncated}} ->
        raise ArgumentError, "invalid D-Bus signature #{inspect(signature)}: it is cut short"

      {:error, reason} ->
        raise ArgumentError, "invalid D-Bus signature #{inspect(signature)}: #{inspect(reason)}"
    end
  end

  ###
  ### Private
  ###

  # A field of a built message is the variant the marshaller writes. Reading a
  # variant gives its value alone, so a field of a received message is bare.
  defp field(message, code) do
    case :dbus_message.find_field(code, message) do
      :undefined -> nil
      dbus_variant(value: value) -> value
      value -> value
    end
  end

  # The type codes of the specification, "Summary of types". erlang-dbus exports
  # the parser of a signature, and not its writer.
  @type_codes %{
    byte: "y",
    boolean: "b",
    int16: "n",
    uint16: "q",
    int32: "i",
    uint32: "u",
    int64: "x",
    uint64: "t",
    double: "d",
    unix_fd: "h",
    string: "s",
    object_path: "o",
    signature: "g",
    variant: "v"
  }

  @doc false
  # The signature of a list of types, as D-Bus writes it.
  @spec write_types([dbus_type()]) :: String.t()
  def write_types(types), do: Enum.map_join(types, &write_type/1)

  defp write_type({:array, type}), do: "a" <> write_type(type)
  defp write_type({:struct, types}), do: "(" <> write_types(types) <> ")"
  defp write_type({:dict, key, value}), do: "a{" <> write_type(key) <> write_type(value) <> "}"
  defp write_type(type), do: Map.fetch!(@type_codes, type)
end
