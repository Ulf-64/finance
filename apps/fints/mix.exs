defmodule FinTS.MixProject do
  use Mix.Project

  @version "0.3.0"
  @repo_url "https://gitlab.com/elixir7442752/finance"
  @source_url "#{@repo_url}/-/tree/main/apps/fints"
  # Library releases are tagged separately from the app: fints-v<version>.
  @source_ref "fints-v#{@version}"

  def project do
    [
      app: :fints,
      version: @version,
      elixir: "~> 1.15",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      description: "FinTS 3.0 client (PIN/TAN) for German banks",
      package: package(),
      docs: docs(),
      source_url: @source_url
    ] ++ umbrella_paths()
  end

  def application do
    [extra_applications: [:logger, :xmerl, :crypto]]
  end

  # Inside the umbrella the library shares build, deps and lockfile with the
  # other apps; extracted into its own repository it builds on its own.
  # Checks the parent directory name, so a Hex dependency inside some other
  # umbrella (deps/fints) does not pick up that project's paths.
  defp umbrella_paths do
    if Path.basename(Path.dirname(__DIR__)) == "apps" do
      [
        build_path: "../../_build",
        config_path: "../../config/config.exs",
        deps_path: "../../deps",
        lockfile: "../../mix.lock"
      ]
    else
      []
    end
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_env), do: ["lib"]

  defp deps do
    [
      {:req, "~> 0.7"},
      {:decimal, "~> 2.0 or ~> 3.0"},
      {:ex_doc, "~> 0.40", only: :dev, runtime: false}
    ]
  end

  defp package do
    [
      licenses: ["MIT"],
      links: %{
        "Source" => @source_url,
        "Changelog" => "#{@repo_url}/-/blob/main/apps/fints/CHANGELOG.md"
      },
      files: ~w(lib priv mix.exs README.md CHANGELOG.md CONTRIBUTING.md LICENSE)
    ]
  end

  defp docs do
    [
      main: "readme",
      source_ref: @source_ref,
      # The library lives in a subdirectory of the repository.
      source_url_pattern: "#{@repo_url}/-/blob/#{@source_ref}/apps/fints/%{path}#L%{line}",
      extras: ["README.md", "CHANGELOG.md", "CONTRIBUTING.md", "LICENSE"],
      # Internal modules stay out of the docs; references to them are plain text.
      skip_code_autolink_to: [
        "FinTS.Wire",
        "FinTS.Segments",
        "FinTS.Envelope",
        "FinTS.Segments.decode_raw/1",
        "t:FinTS.Wire.segment/0"
      ],
      groups_for_modules: [
        Dialog: [FinTS.Dialog, FinTS.Params, FinTS.Transport, FinTS.Transport.Req],
        "Business transactions": [
          FinTS.Sync,
          FinTS.Transactions,
          FinTS.Statements,
          FinTS.Depots,
          FinTS.StandingOrders,
          FinTS.Transfers
        ],
        "Data types": [FinTS.Challenge, FinTS.Transaction, FinTS.Balance],
        "Payload formats": [FinTS.Camt, FinTS.Mt940, FinTS.Sepa, FinTS.VoP],
        "Bank specifics": [FinTS.Quirks]
      ]
    ]
  end
end
