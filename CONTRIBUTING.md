# Contributing

Thanks for considering a contribution. Bug reports, bank compatibility reports,
documentation and code are all welcome.

## Before you start

- For anything larger than a small fix, open an issue first so we can agree on
  the approach.
- Changes to the FinTS client follow
  [apps/fints/CONTRIBUTING.md](apps/fints/CONTRIBUTING.md): which module a
  change belongs in, how to add a business transaction and how to record
  anonymized fixtures.
- Security issues go through [SECURITY.md](SECURITY.md), never into a public
  issue.

## Development setup

```bash
mix setup                                 # deps, database, assets
mix run --no-start scripts/demo_data.exs  # optional demo data
mix phx.server                            # http://localhost:4000
```

Before the first test run, create the test database once (the FinTS tests run
first and start the app, so the database has to exist already):

```bash
MIX_ENV=test mix do ecto.create, ecto.migrate
```

The versions of Elixir and Erlang are pinned in `.tool-versions`.

## Making a change

1. Create a branch from `main`.
2. Write a test that shows the bug or the new behaviour, then make it pass.
3. Run `mix precommit` (compile with warnings as errors, unused deps, format,
   tests) and fix everything it reports. CI runs the same checks.
4. Open a merge request against `main` and describe what changes and why.

Conventions:

- Commit messages, code comments and test comments are in English.
- The user interface is in German.
- Keep changes focused: no unrelated refactoring or reformatting.
- LiveView and Phoenix conventions are summarised in [CLAUDE.md](CLAUDE.md).

## Never commit personal data

This is a finance app; test data is easy to copy from real life by accident.

- No real IBANs, account numbers, names, balances or bank logs. Use made-up
  values (for example `DE89370400440532013000`, "Max Mustermann").
- No FinTS product ID, tokens, PINs or TANs. Configuration comes from
  environment variables (`.env` is ignored by Git).
- Recorded bank dialogs only after running
  `apps/fints/scripts/fints_anonymize_logs.py`, and read the result before
  committing it.

## License

By contributing you agree that your contribution is licensed under the
[MIT License](LICENSE).
