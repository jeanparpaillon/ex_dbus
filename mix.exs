defmodule DBus.MixProject do
  use Mix.Project

  @source_url "https://github.com/mpotra/ex_dbus"

  def project do
    [
      app: :ex_dbus,
      version: "0.1.4",
      elixir: "~> 1.18",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      source_url: @source_url,
      description: "Elixir implementation of D-Bus",
      package: package(),
      deps: deps(),
      dialyzer: [
        # CI runs Dialyzer in the test environment, which compiles test/support.
        plt_add_apps: [:ex_unit],
        plt_local_path: "priv/plts",
        plt_core_path: "priv/plts"
      ],
      name: "ExDBus",
      source_url: @source_url,
      homepage_url: @source_url,
      docs: &docs/0
    ]
  end

  # Run "mix help compile.app" to learn about applications.
  def application do
    [
      extra_applications: extra_applications(Mix.env())
    ]
  end

  # The tests read the introspection XML with the parser of OTP.
  defp extra_applications(:test), do: [:logger, :xmerl]
  defp extra_applications(_), do: [:logger]

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  # Run "mix help deps" to learn about dependencies.
  defp deps do
    [
      # The option allow_interactive_authorization of :dbus_method_call.build/4 is in
      # erlang-dbus since 7.11, and on Hex from 1.1.0: until it is published, the commit.
      # 1.0.0 ignores the option, and the flag would not be sent.
      {:dbus,
       github: "jeanparpaillon/erlang-dbus", ref: "ee3e5ec1829cc809d3a48030a00b61bc6479297f"},

      # Development
      {:dialyxir, "~> 1.4.0", only: [:dev, :test], runtime: false},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:ex_doc, "~> 0.34", only: :dev, runtime: false, warn_if_outdated: true}
    ]
  end

  defp package do
    [
      maintainers: ["Mihai Potra"],
      licenses: ["Apache-2.0"],
      links: %{"GitHub" => @source_url},
      files: ~w(lib .formatter.exs LICENSE.md mix.exs README.md usage-rules.md)
    ]
  end

  defp docs do
    [
      main: "readme",
      # The rules for coding agents are a page, so that ex_doc checks what they refer to.
      extras: ["README.md", "guides/tray-icon.md", "usage-rules.md"],
      groups_for_modules: [
        Contract: [
          DBus.Interface,
          DBus.Interface.Arg,
          DBus.Interface.Method,
          DBus.Interface.Property,
          DBus.Interface.Signal,
          ~r/^DBus\.Interfaces\./
        ],
        Server: [DBus.Server, DBus.Call, DBus.Server.Testing],
        Errors: [~r/^DBus\.Error/],
        Service: [DBus.Service],
        Client: [DBus.RemoteObject],
        "Bus and messages": [
          DBus,
          DBus.Bus,
          DBus.Connection,
          DBus.Message,
          DBus.Proxy,
          DBus.RPC
        ]
      ]
    ]
  end
end
