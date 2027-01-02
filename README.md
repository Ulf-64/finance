# Finance

[![pipeline](https://gitlab.com/elixir7442752/finance/badges/main/pipeline.svg)](https://gitlab.com/elixir7442752/finance/-/pipelines)
[![release](https://gitlab.com/elixir7442752/finance/-/badges/release.svg)](https://gitlab.com/elixir7442752/finance/-/releases)
[![license: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

Self-hosted personal finance for German bank accounts, built with Elixir and
Phoenix LiveView. It talks to banks directly through its own FinTS/HBCI client,
no aggregator in between, and keeps everything in a single SQLite file.

**Documentation:** [finance-showcase-85834a.gitlab.io](https://finance-showcase-85834a.gitlab.io/de/) ·
**Deutsch:** [README.de.md](README.de.md)

Development happens on [GitLab](https://gitlab.com/elixir7442752/finance);
[GitHub](https://github.com/Ulf-64/finance) is a read-only mirror. Please open
issues and merge requests on GitLab.

> Finance handles real bank access and real money. It comes without any
> warranty (see [LICENSE](LICENSE)); test transfers with small amounts first.

![Tour through the app: dashboard, transactions, monthly report and liquidity forecast](docs/screenshots/demo-tour.gif)

## Features

- **Banking:** native FinTS/HBCI client (PIN/TAN with decoupled app approval,
  Verification of Payee) for balances, transactions, SEPA transfers and PDF
  statements; comdirect and Trade Republic depots; optional PSD2 via
  Enable Banking.
- **Imports:** CSV, QIF, OFX/QFX, MT940, camt and MoneyMoney databases.
- **Organising:** categories, rules in a MoneyMoney-style syntax
  (AND/OR/NOT, wildcards, regex), splits, notes, duplicate detection.
- **Insights:** dashboard and reports, cash flow, budgets, savings goals,
  liquidity forecast, detection of subscriptions, contracts and unusual
  bookings, capital income for the tax return.
- **Payments:** transfers, standing orders, templates, direct debit mandates.
- **Privacy:** runs on your own machine or server, optional SQLCipher
  encryption, automatic session lock, nightly backups.
- **Runs as** a Docker container (linux/amd64 and linux/arm64) or a self-contained macOS app.

The app's user interface is in German.

## Screenshots

<table>
  <tr>
    <td width="50%"><img src="docs/screenshots/transactions.png" alt="Transactions grouped by day, with categories and saved filters"><br><sub>Transactions grouped by day, with categories and saved filters</sub></td>
    <td width="50%"><img src="docs/screenshots/reports.png" alt="Monthly report: spending by category, last 12 months"><br><sub>Monthly report: spending by category, last 12 months</sub></td>
  </tr>
  <tr>
    <td width="50%"><img src="docs/screenshots/liquidity.png" alt="Liquidity forecast from contracts, subscriptions and usual spending"><br><sub>Liquidity forecast from contracts, subscriptions and usual spending</sub></td>
    <td width="50%"><img src="docs/screenshots/tax.png" alt="Capital gains tax estimate with exemption order per depot"><br><sub>Capital gains tax estimate with exemption order per depot</sub></td>
  </tr>
  <tr>
    <td width="50%"><img src="docs/screenshots/depots.png" alt="Depot value over 12 months and asset classes"><br><sub>Depot value over 12 months and asset classes</sub></td>
  </tr>
</table>

<img src="docs/screenshots/dashboard-dark.png" alt="Dark mode">

All screenshots use the demo data from `scripts/demo_data.exs`.

## Quick start

### Try the demo

```bash
docker run --rm -p 4000:4000 -e DEMO_MODE=true registry.gitlab.com/elixir7442752/finance:0.3.29
```

Open http://localhost:4000 – the log-in page already holds the demo login.
Every start begins with fresh sample data. Demo mode switches off everything
that reaches outside or changes the login: bank connections, payments,
uploads, MCP, notifications, quote and logo downloads, registration and the
account and security settings.

### Development

Requirements: Elixir 1.20 / Erlang 28 (see `.tool-versions`).

```bash
mix setup                                 # deps, database, assets
mix run --no-start scripts/demo_data.exs  # optional: demo user with sample data
mix phx.server                            # http://localhost:4000
```

Register a user at `/users/register`. The demo script prints its login.

### Docker

```bash
mkdir finance && cd finance
curl -fsSL -o docker-compose.yml \
  https://gitlab.com/elixir7442752/finance/-/raw/main/docker-compose.example.yml
mkdir data && sudo chown 1000:1000 data   # the app runs as uid 1000
docker compose up -d
```

Open http://localhost:4000 and register; the first user owns the instance.
No `.env` is needed: on first start the app generates `SECRET_KEY_BASE` and
keeps it in `data/secret_key_base`. Setting `SECRET_KEY_BASE` yourself
overrides the file.

On a server, set `PHX_HOST` in `docker-compose.yml` to the hostname you open
the app under. If it does not match, pages load but never update live, and the
log (`docker compose logs finance`) names the `PHX_HOST` that fixes it.

The SQLite database lives in `./data` (mounted to `/app/data`); migrations run
on every start. Released images are published as
`registry.gitlab.com/elixir7442752/finance:<version>`; to build your own, run
`docker build --platform linux/amd64 -t finance .` and set `image: finance`.
All environment variables are listed at the end of the [Dockerfile](Dockerfile).

## FinTS product ID

Banks only accept FinTS/HBCI access from registered software. Every program
that talks FinTS identifies itself with a product ID, issued by the Deutsche
Kreditwirtschaft. This project does **not** ship one: an ID belongs to whoever
registered it and must not be passed on. To connect your bank accounts via
FinTS, register your own product. Registration is free.

### What works without an ID

You can start right away and add FinTS later:

- try the app with the demo data (`scripts/demo_data.exs`)
- import files: CSV, QIF, OFX/QFX, MT940, camt and MoneyMoney databases
- Trade Republic and Hanseatic Bank via web login (no FinTS involved)
- optional PSD2 via Enable Banking (needs its own registration there)

### Registering

1. Fill in the form at
   [fints.org → Produktregistrierung](https://www.fints.org/de/hersteller/produktregistrierung):
   product name (e.g. `Finance`), version, manufacturer (your name) and
   contact details.
2. Wait for the reply by email. Plan for two to three weeks.
3. Set the ID as `FINTS_PRODUCT_ID`, never in Git:
   - server/Docker: in the `.env` next to `docker-compose.yml`, then
     `docker compose up -d`
   - macOS app: in `~/Library/Application Support/finance/fints.env`
     (see [FinTS in the bundle](#fints-in-the-bundle)), then restart the app
   - development: in a local `.env` in the project directory
4. Connect your bank under *Konten → Bank verbinden*.

### Troubleshooting

| Message | Cause |
| --- | --- |
| `FINTS_PRODUCT_ID ist nicht gesetzt.` | The app does not see the ID: check the file and restart. |
| Bank code `9078` ("FinTS-Produkt ist nicht registriert") | The ID has a typo or is not activated yet. |

Recorded bank dialogs for test fixtures go through
`apps/fints/scripts/fints_anonymize_logs.py`, which also masks the ID in the
HKVVB segment.

## Project structure

| App | Contents |
| --- | --- |
| [`apps/fints`](apps/fints) | Standalone FinTS 3.0 client library (MIT), usable outside this project |
| `apps/finance` | Domain logic: accounts, transactions, rules, sync, reports, depots |
| `apps/finance_web` | Phoenix LiveView interface, MCP endpoint |

Further reading in [`docs/`](docs) (German): banking and imports
([banking.md](docs/banking.md)), step-by-step bank access setup
([bankzugaenge-konfiguration.md](docs/bankzugaenge-konfiguration.md)),
SQLCipher ([sqlcipher.md](docs/sqlcipher.md)), the MoneyMoney schema
([moneymoney-schema-kompatibilitaet.md](docs/moneymoney-schema-kompatibilitaet.md))
and the FinTS architecture ([fints_architektur.md](docs/fints_architektur.md)).

## Database

The app runs on SQLite (one file, no database server). Development and test
create `finance_dev.db` / `finance_test.db` in the project root; production
reads `DATABASE_PATH` and expects a mounted volume there.

```bash
mix ecto.setup                      # create + migrate
mix ecto.reset                      # drop + create + migrate + seed
```

Encryption with SQLCipher (opt-in via `DATABASE_KEY_FILE`), including the
conversion of an existing file: [docs/sqlcipher.md](docs/sqlcipher.md).

## Session lock

Signed-in sessions lock automatically:

- after 15 minutes without activity (`SESSION_LOCK_TIMEOUT_MINUTES`; per user
  under Einstellungen → Sicherheit),
- after 30 seconds in a hidden or unfocused window. That covers minimised
  windows, the screen saver and the system lock, as far as the browser reports
  them. This lock can be switched off per user as well.

Locked sessions are redirected to `/users/locked` and show no application data
there. Unlocking takes the user's password; only then does the app return to
the page that was open. The lock lives in the session, so it survives a reload.
Opening a URL of a locked session directly lands on the lock page too.
Locking replaces the session token, so a copy of the cookie taken before the
lock no longer works. After 10 wrong passwords within 15 minutes, log-in (per
email) and unlocking (per user) pause until the window ends.

Only the first user can register on a production instance. Set
`ALLOW_REGISTRATION=true` to let more people create accounts.

Closing the last tab or the app window ends the session: the next new tab or
window asks for the password again. A reload stays signed in. The macOS app
locks when its window is closed, even though the server keeps running.

## macOS app

```bash
# just the bundle: the fastest way to look at a change
make osx_app
open _build/prod/Finance.app

# local test bundle using the repository's database
make osx_app_dev

# DMG for installing or passing on
make dmg_app
```

`make osx_app` builds `_build/prod/Finance.app` (Phoenix and SQLite in one
node, ERTS embedded). `make dmg_app` packs the same bundle into
`_build/prod/finance-<version>.dmg`: mount it, drag it to `/Applications`,
start it. Requires the Xcode Command Line Tools (`swiftc`), because the app
host is compiled natively. The DMG is built for Apple Silicon and is not
signed, so macOS asks for confirmation on first launch (right-click → Open).

`make osx_app_dev` builds the same bundle, but the launcher uses
`finance_dev.db` from the repository instead of the database under
`~/Library/Application Support/finance/`. Stop `mix phx.server` first: two
writing instances on the same SQLite file are not a good idea. A later
`make osx_app` removes the dev marker again.

The bundle is a small native program with a Dock icon and a menu bar item. It
shows its own window with a WKWebView (no browser tab), starts the server as a
child process and stops it on quit.

### FinTS in the bundle

The FinTS client runs inside the Elixir app. The product ID (see
[FinTS product ID](#fints-product-id)) is not baked into the bundle; store it
once in the app's state directory:

```bash
mkdir -p "$HOME/Library/Application Support/finance"
echo 'FINTS_PRODUCT_ID=<your registered ID>' \
  > "$HOME/Library/Application Support/finance/fints.env"
chmod 600 "$HOME/Library/Application Support/finance/fints.env"
```

- Quit with ⌘Q, Dock → Quit or the menu bar item → Quit; this stops the
  server too. Closing the window does not quit the app; clicking the Dock icon
  opens it again.
- If the app is killed (Activity Monitor, crash), a watchdog in the launcher
  stops the server within seconds. Should a start still find an orphaned
  Finance server on the port, it stops it and starts normally.
- The server runs without Erlang distribution, so no `epmd` is left behind.
- Database, secret and scratch directory live in
  `~/Library/Application Support/finance/`.
- Migrations run on every start; the interface opens in its own window at
  `http://localhost:4100` and listens on `127.0.0.1` only (`FINANCE_BIND_IP`).
- Log: `~/Library/Logs/finance.log`.
- If port 4100 is taken, the app says so and quits. It deliberately does not
  start a second server on another port: another port would be another cookie
  domain and thus a new login. Port 4000 stays free for `mix phx.server`.
  Another port only when started from a terminal:
  `FINANCE_PORT=4101 ./Finance.app/Contents/MacOS/Finance`.

### When the start fails

**"Finance läuft bereits"**: another copy is still running, usually the
installed `/Applications/Finance.app` while the new version was started from
the mounted DMG. Both want port 4100. Quit and start again:

```bash
osascript -e 'quit app "Finance"'
hdiutil detach /Volumes/Finance-<version>
open _build/prod/Finance.app          # or mount the fresh DMG
```

**"Port 4100 ist belegt: … (PID)"**: the process is not a Finance instance,
usually `mix phx.server` or another web server. Stop the reported PID:

```bash
kill <PID>        # check with: lsof -nP -iTCP:4100 -sTCP:LISTEN
```

**The DMG is old although it was just built**: `make osx_app` only produces
`_build/prod/Finance.app`, no DMG. A new image only comes from
`make dmg_app && open _build/prod/finance-<version>.dmg`.

Replacing `/Applications/Finance.app` keeps database and secret
(`~/Library/Application Support/finance/`); pending migrations run on the next
start.

### Dock icon

The bundle ships `rel/macos/finance_ml.icns` (source: `rel/macos/icon.svg`).
To rebuild it after changing the motif:

    rsvg-convert ... rel/macos/icon.svg  # one file per size into icon.iconset/
    iconutil -c icns rel/macos/icon.iconset -o rel/macos/finance_ml.icns

If the Dock still shows the old or a generic icon after a rebuild, that is the
macOS icon cache: copy a fresh .app to /Applications, `killall Dock` if needed.

## Deployment

The Docker image is built on the development machine and shipped to the
server over SSH; the server never builds:

```bash
make docker_image    # build the linux/amd64 image finance:latest
make docker_deploy   # build, transfer via ssh, restart the container
```

`docker_deploy` transfers the image with `docker save | ssh … docker load`,
restarts the container with `docker compose up -d finance` in `/opt/finance`
and removes the old image. Set the server as `DOCKER_HOST_SSH=root@<host>` in
`.env`, or once with `make docker_deploy DOCKER_HOST_SSH=root@<host>`.

On the server in `/opt/finance`:

| File / directory | Contents |
| --- | --- |
| `docker-compose.yml` | service `finance` (see [docker-compose.example.yml](docker-compose.example.yml)) |
| `.env` | secrets (`SECRET_KEY_BASE`, `FINTS_PRODUCT_ID`, `TELEGRAM_BOT_TOKEN`, …), mode 600 |
| `data/finance.db` | SQLite database, mounted to `/app/data`, owned by uid 1000 |

Database backup: `docker compose stop finance`, copy `data/finance.db`,
`docker compose start finance`. The app also writes nightly backups to
`DATABASE_BACKUP_PATH`.

Building the image on Apple Silicon:

- The image is built under amd64 emulation. Without `ERL_FLAGS="+JMsingle true"`
  the BEAM JIT crashes there, so the build stage sets the flag.
- CSS and JS are built in a separate, native `assets` stage. Under emulation
  the Tailwind scanner misses most classes without reporting an error.

### Environment variables

Set secrets in `.env`, everything else in `.env` or under `environment:` in
`docker-compose.yml`. The values are read at start (`config/runtime.exs`), so
restart the container after a change.

| Variable | Purpose | Default |
| --- | --- | --- |
| **Required** | | |
| `PHX_HOST` | hostname the app is opened under; LiveView checks the origin | `localhost` |
| `DATABASE_PATH` | SQLite database on the mounted volume | `/app/data/finance.db` (image) |
| **Web server** | | |
| `SECRET_KEY_BASE` | signs and encrypts cookies, generate with `mix phx.gen.secret` | generated once in `<db dir>/secret_key_base` |
| `PORT` | port the app listens on | `4000` |
| `PHX_SCHEME` | scheme of generated URLs, `https` behind a TLS proxy | `http` |
| `PHX_URL_PORT` | port of generated URLs, `443` behind a TLS proxy | `PORT` |
| `FINANCE_BIND_IP` | bind address | `0.0.0.0` |
| **Database and files** | | |
| `DATABASE_KEY_FILE` | key file on the volume, enables SQLCipher (see [Database](#database)) | unencrypted |
| `DATABASE_BACKUP_PATH` | directory of the nightly backups | `<db dir>/backups` |
| `DATABASE_BACKUP_KEEP` | number of backups kept | `7` |
| `POOL_SIZE` | database connections | `5` |
| `STATEMENTS_DIR` | statement PDFs, not covered by the database backup | `/app/data/statements` (image) |
| `LOG_FILE` | log file shown on the Interna page | `<db dir>/logs/finance.log` |
| **Access** | | |
| `ADMIN_EMAILS` | comma-separated users who may open `/einstellungen/datenbank` | nobody |
| `ALLOW_REGISTRATION` | `true` lets more than the first user register | off |
| `SESSION_LOCK_TIMEOUT_MINUTES` | default inactivity lock | `15` |
| `DEMO_MODE` | `true` starts the demo with sample data and no outside access | off |
| **Banks** | | |
| `FINTS_PRODUCT_ID` | registered FinTS product ID (see [FinTS product ID](#fints-product-id)) | – |
| `FINTS_BANKINFO` | own `banks.data` for the FinTS bank list | bundled copy |
| `COMDIRECT_CLIENT_ID`, `COMDIRECT_CLIENT_SECRET` | comdirect API (depot sync) | – |
| `PSD2_ENABLED` | `true` offers PSD2 via Enable Banking | off |
| `ENABLE_BANKING_APP_ID` | application ID from the Enable Banking control panel | – |
| `ENABLE_BANKING_PRIVATE_KEY_PATH` | path to the PEM key; alternatively `ENABLE_BANKING_PRIVATE_KEY` with the PEM itself | – |
| `ENABLE_BANKING_REDIRECT_URL` | callback URL, must be registered with Enable Banking | `http://localhost:4000/banking/callback` |
| `ENABLE_BANKING_BASE_URL` | API endpoint | `https://api.enablebanking.com` |
| `STRIKE_API_KEY` | Strike API key for the balance sync; scopes `partner.balances.read` and `partner.rates.ticker` | – (sync off) |
| `STRIKE_API_URL` | API endpoint | `https://api.strike.me` |
| `WISE_API_TOKEN` | Wise API token; the client is not yet part of sync or payments | – |
| `WISE_API_URL` | API endpoint, sandbox: `https://api.wise-sandbox.com/2026Q4` | `https://api.wise.com/2026Q4` |
| **Notifications and diagnosis** | | |
| `TELEGRAM_BOT_TOKEN`, `TELEGRAM_CHAT_ID` | Telegram bot for alerts; without them notifications are off | – |
| `GITLAB_TOKEN`, `GITLAB_PROJECT_ID` | enable the ErrorHealer (diagnosis issues in GitLab) | off |

Overrides for the Trade Republic and Hanseatic web logins
(`TRADE_REPUBLIC_*`, `HANSEATIC_*`) are only needed when the bank changes its
frontend; they are described in `config/runtime.exs`.

### Releases

```bash
# once: personal access token with read_registry and write_registry
docker login registry.gitlab.com

# bump the version in mix.exs, commit, push main, then:
make gitlab_release
```

`gitlab_release` builds the image and the DMG, pushes the image as
`registry.gitlab.com/elixir7442752/finance:<version>`, tags `v<version>` and
creates the GitLab release with the DMG (in the package registry) and the
changes since the last tag. It stops if the working tree is not clean, `main`
differs from the remote or the tag exists. It does not deploy.

## Contributing

Contributions are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md); for the
FinTS library also [apps/fints/CONTRIBUTING.md](apps/fints/CONTRIBUTING.md).
Please report security issues as described in [SECURITY.md](SECURITY.md), not
in public issues.

## License

[MIT](LICENSE)
