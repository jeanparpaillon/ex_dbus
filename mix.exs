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
      {:dbus, github: "jeanparpaillon/erlang-dbus", branch: "master"},
      # {:dbus, "~> 0.8.0"},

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
