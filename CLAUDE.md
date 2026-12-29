Phoenix 1.8 umbrella app for personal finance (bank sync, categorisation, reports).

## Project

- Apps: `apps/finance` (domain, Ecto, Oban), `apps/finance_web` (Phoenix, LiveView, MCP server), `apps/fints` (FinTS client, published on Hex on its own).
- Database is SQLite via `ecto_sqlite3`. Migrations live in `apps/finance/priv/repo/migrations`; create them with `mix ecto.gen.migration`.
- SQLite allows one writer, so tests that touch the database use `async: false`.
- The UI is German: write user-facing text in German directly in templates. Code, comments, tests, commits and changelog are English.
- Record user-visible changes under `## Unreleased` in `CHANGELOG.md`.
- Finish every change with `mix precommit` (compile with warnings as errors, unused locks, formatting check, `hex.audit`, Credo and Sobelow on new findings, tests). It only checks, so run `mix format` first.
- Use `Req` for HTTP requests.

## Phoenix 1.8 and LiveView

- Wrap every LiveView template in `<Layouts.app flash={@flash} current_view={__MODULE__}>`. `current_view` highlights the nav entry (without it the page has no navigation); add `wide` for wide tables. `Layouts` is already aliased.
- `<.flash_group>` belongs to `layouts.ex` only.
- Use `<.icon name="hero-...">` for icons and `<.input>` for form fields from `core_components.ex`. A custom `class` on `<.input>` replaces the default classes, so style it fully.
- Build forms from `to_form/2` assigned in the LiveView and render them with `<.form for={@form} id="...">` and `@form[:field]`.
- Give forms, buttons and other key elements unique DOM ids; tests select by them.
- Use streams for collections (`stream/3`, `phx-update="stream"` on a parent with an id). To filter, refetch and re-stream with `reset: true`. Track counts or empty state in separate assigns.
- JS goes into hooks in `assets/js` imported by `app.js`; a hook that manages its own DOM also needs `phx-update="ignore"`. Vendor code is imported into `app.js`/`app.css`, never linked from layouts.
- Navigate with `<.link navigate>`/`<.link patch>` and `push_navigate`/`push_patch`.
- Router `scope` blocks prefix their alias, so `live "/x", XLive` inside `scope "/", FinanceWeb` is enough.
- Tailwind v4 is configured in `app.css` via `@import "tailwindcss" source(none)` and `@source` lines; keep that syntax and write plain CSS instead of `@apply`. Match the look of existing components.

## HEEx

- Interpolate attributes with `{...}` and values in bodies with `{...}`; wrap block constructs (`if`, `case`, `for`) in `<%= ... %>`.
- Use `cond` or `case` for more than two branches.
- Pass multiple classes as a list: `class={["base", @flag && "x", if(@y, do: "a", else: "b")]}`.
- Comments use `<%!-- --%>`. Literal braces inside `<pre>`/`<code>` need `phx-no-curly-interpolation` on the parent.

## Elixir and Ecto

- Bind the result of `if`/`case`/`cond` to a variable; rebinding inside the block has no effect outside.
- Access list elements with `Enum.at/2` or pattern matching, struct fields with `struct.field`, changeset fields with `Ecto.Changeset.get_field/2`.
- One module per file.
- Predicates end in `?`; `is_` prefixes are for guards.
- Convert external strings with `String.to_existing_atom/1` or explicit mappings.
- Preload associations used in templates.
- Set programmatic fields such as owner ids on the struct, outside `cast`.

## Tests

- LiveView tests use `Phoenix.LiveViewTest` with `element/2` and `has_element?/2` against the DOM ids above, and test outcomes rather than raw HTML.
- Run one file with `mix test path/to/test.exs`, or `mix test --failed` after a failure.
