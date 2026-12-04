defmodule Aprs.MixProject do
  use Mix.Project

  @source_url "https://github.com/aprsme/aprs"
  @version "2.1.0"

  def project do
    [
      app: :aprs,
      version: @version,
      elixir: "~> 1.17",
      start_permanent: Mix.env() == :prod,
      compilers: Mix.compilers(),
      elixirc_options: [warnings_as_errors: true],
      deps: deps(),
      description: "APRS packet parser for Elixir (aprs)",
      package: package(),
      docs: docs(),
      # The mix tasks in lib/mix reference Mix, which is not in the default PLT.
      dialyzer: [plt_add_apps: [:mix]],
      source_url: @source_url,
      aliases: aliases()
    ]
  end

  def cli do
    [preferred_envs: [laws: :test]]
  end

  def application do
    [
      extra_applications: [:logger]
    ]
  end

  defp deps do
    [
      {:ex_doc, "~> 0.40", only: :dev, runtime: false},
      {:stream_data, "~> 1.4", only: [:dev, :test]},
      {:mix_test_watch, "~> 1.4", only: [:dev, :test]},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:dialyxir, "~> 1.4", only: :dev, runtime: false},
      {:styler, "~> 1.12", only: [:dev, :test], runtime: false},
      {:muex, "~> 0.13", only: [:dev, :test], runtime: false},
      {:lynx, "~> 0.2", only: [:dev, :test]}
    ]
  end

  defp aliases do
    [
      muex: [&use_bsd_cp_on_macos/1, "muex"],
      # Lean proofs need `lake` on PATH, so the default `mix test` skips them.
      laws: ["test --only laws"]
    ]
  end

  # muex copies its sandboxes with `cp -Rc` on macOS, a BSD-only flag. The nix
  # elixir wrapper prepends GNU coreutils to PATH, so that `cp` rejects `-c`.
  # Dropping coreutils from this VM's PATH lets /bin/cp win again.
  defp use_bsd_cp_on_macos(_args) do
    if match?({:unix, :darwin}, :os.type()) do
      path =
        "PATH"
        |> System.get_env("")
        |> String.split(":")
        |> Enum.reject(&String.contains?(&1, "-coreutils-"))
        |> Enum.join(":")

      System.put_env("PATH", path)
    end
  end

  defp package do
    [
      maintainers: ["Graham McIntire"],
      licenses: ["GPL-3.0-or-later"],
      links: %{
        "GitHub" => @source_url,
        "HexDocs" => "https://hexdocs.pm/aprs"
      },
      files: ["lib", "mix.exs", "README.md", "CHANGELOG.md", "LICENSE"]
    ]
  end

  defp docs do
    [
      main: "readme",
      extras: ["README.md", "CHANGELOG.md", "LICENSE"],
      source_url: @source_url,
      source_ref: "v#{@version}",
      formatters: ["html"]
    ]
  end
end
