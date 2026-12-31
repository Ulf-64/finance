defmodule Finance.Umbrella.MixProject do
  use Mix.Project

  def project do
    [
      apps_path: "apps",
      version: "0.3.26",
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      aliases: aliases(),
      releases: releases(),
      listeners: [Phoenix.CodeReloader],
      # Dependency resolution ignores releases younger than a week, so a
      # compromised release has time to be found and retired first.
      hex: [cooldown: "7d"]
    ]
  end

  defp releases do
    [
      # Web server (Linux): Phoenix + DB. Build on the Linux host.
      finance_web: [
        applications: [
          finance: :permanent,
          finance_web: :permanent
        ],
        include_erts: false,
        steps: [:assemble, :tar]
      ],
      # Self-contained macOS app: Phoenix + SQLite in one process with ERTS
      # bundled. Started by rel/macos/launcher-app.
      finance_app: [
        applications: [
          finance: :permanent,
          finance_web: :permanent
        ],
        include_erts: true,
        steps: [:assemble]
      ]
    ]
  end

  def cli do
    [
      preferred_envs: [precommit: :test]
    ]
  end

  # Dependencies can be Hex packages:
  #
  #   {:mydep, "~> 0.3.0"}
  #
  # Or git/path repositories:
  #
  #   {:mydep, git: "https://github.com/elixir-lang/mydep.git", tag: "0.1.0"}
  #
  # Type "mix help deps" for more examples and options.
  #
  # Dependencies listed here are available only for this project
  # and cannot be accessed from applications inside the apps/ folder.
  defp deps do
    [
      # Required to run "mix format" on ~H/.heex files from the umbrella root
      {:phoenix_live_view, ">= 0.0.0"},
      # Static analysis for `mix precommit` and CI
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:sobelow, "~> 0.20", only: [:dev, :test], runtime: false}
    ]
  end

  # Aliases are shortcuts or tasks specific to the current project.
  # For example, to install project dependencies and perform other setup tasks, run:
  #
  #     $ mix setup
  #
  # See the documentation for `Mix` for more info on aliases.
  #
  # Aliases listed here are available only for this project
  # and cannot be accessed from applications inside the apps/ folder.
  defp aliases do
    [
      # run `mix setup` in all child apps
      setup: ["cmd mix setup"],
      # Check-only, like CI: nothing here rewrites files or mix.lock.
      # hex.audit comes first: after compile Mix no longer finds archive tasks.
      precommit: [
        "hex.audit",
        "compile --warnings-as-errors",
        "deps.unlock --check-unused",
        "format --check-formatted",
        # Credo and Sobelow fail only on findings that are new: Credo compares
        # with the branch point from main, Sobelow skips the reviewed findings
        # in .sobelow-baseline.json.
        "credo diff --from-git-merge-base main --strict",
        "sobelow --workspace --baseline .sobelow-baseline.json --exit low --quiet",
        "test"
      ]
    ]
  end
end
