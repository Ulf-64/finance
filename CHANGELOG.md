# Changelog

Notable changes per release. Versions follow the `version` in `mix.exs`; each
release is tagged `v<version>`.

## Unreleased

- Setup: the first start of a new database no longer logs a harmless
  "database is locked" error while the migrations run.

## 0.3.28

- Setup: `SECRET_KEY_BASE` is optional. Without it the app generates one on
  first start and keeps it next to the database. The compose example runs
  without changes on http://localhost:4000, and the Docker quick start uses
  the released image. When a page is opened under a host other than
  `PHX_HOST`, the log names the `PHX_HOST` that fixes it.
- Taxes: the sale simulation includes fees. Enter them, or it takes those
  of the depot's latest sale in the same currency; they reduce the
  proceeds and the gain. The MCP tool `simulate_sale` accepts `fees` too.
- Taxes: the estimate includes the Vorabpauschale of accumulating and
  low-distributing funds (Basiszins up to 2026: 3.20 %). It counts in the
  year it is received (first working day of the following year) with the
  fund's Teilfreistellung, reduced by the year's distributions and by 1/12
  per full month before a purchase, and it reduces the gain when the units
  are sold later. The year-end prices it needs are fetched daily by ISIN
  from Yahoo; missing or wrong ones can be entered under tax settings.
  Units without trade history count from the day the depot first held the
  position (remembered across syncs); positions already there at the
  depot's first sync count from the start of that year.

## 0.3.27

- FinTS: the PIN prompt works with password managers. The PIN field is
  marked as the current password (TAN fields stay one-time codes), and the
  dialog shows the FinTS login read-only above it, so it's clear which bank
  asks and the manager offers the PIN saved for that login. Nothing changes
  on the server: the PIN is still kept in memory only.
- Rules: `local_account:` also matches the own account's name, not only its
  IBAN, e.g. `local_account:*Tagesgeld*`. Like the IBAN, the name is
  compared as a whole value, ignoring spaces and case.
- Bank sync: bookings around the year end get the right booking date. The
  MT940 parser (fints 0.6.1) takes the year of the entry date from the
  booking's value date instead of the statement's or the current year.
- Logging: successful requests to /mcp are no longer logged, so polling MCP
  clients don't flood the log. Failed MCP responses (status 400 and above)
  are still logged.

## 0.3.26

- Contracts: a term end, notice period (to the end of the term or to any
  month end) and auto-renewal can be entered per contract. /contracts shows
  the next cancellation deadline, and a daily job sends a reminder through
  the notifiers N days before it (default 30, set in /benachrichtigungen).
- Tax: categories can be mapped to tax items (donations, household
  services, craftsmen, work equipment, union and professional fees) in the
  tax settings. /depots/steuern shows the yearly sum per item with its
  bookings, and the year (capital income plus deductible items) can be
  exported as XLSX (three sheets) or CSV. Plain sums for the user to check.
- Merchants: bookings whose merchant appears only in the purpose text,
  such as girocard payments the bank collects in its own name, can be
  assigned to a merchant with a rule expression ("Zuordnungen" on
  /merchants, or "Händler zuordnen" in the booking details). Tiles, logos,
  the merchant list and subscription detection use the assigned merchant;
  new bookings from imports and bank syncs get it too.
- Payments: a scheduled FinTS transfer that the bank still holds can be
  deleted from the "Gesendet" list ("Löschen", with TAN). The app finds it
  in the bank's list of scheduled transfers, by the order id the bank now
  returns on sending or, when the bank lists it without that id, by IBAN,
  amount and date (a weekend or holiday date the bank moved to a business
  day still matches). A deleted order shows as "Storniert".
- Payments: a scheduled FinTS transfer can also be changed from the
  "Gesendet" list ("Ändern"): amount, execution date and remittance
  information, with payee check and TAN. The payee stays.
- Dashboard: new card "Ende des Monats" with the expected balance on the
  last day of the current month, taken from the liquidity forecast. It turns
  red below the reserve and links to /liquiditaet.
- Dashboard: new "Vermögensverlauf" chart with the net worth at every month
  end (accounts and depots, 1 J / 3 J / Max). Other currencies are converted
  at today's rate; depot values start with the first daily snapshot. The
  new read-only MCP tool `net_worth` returns the same series.
- Categories: a booking to or from one of your own accounts' IBANs that no
  rule matches now lands in "Umbuchung" instead of "Sonstiges", so it counts
  as neither income nor expense. Rules still win. If "Umbuchung" doesn't
  exist yet, it is created as a transfer category.
- Build: Elixir 1.20.5 (OTP 28.4.3, Debian trixie-20261218) for local builds,
  CI and the Docker image. Building from source now needs Elixir 1.20.
  Dependency resolution skips Hex releases younger than seven days.
- Import: the result now shows how many bookings were already known and
  skipped, so a re-import no longer looks as if nothing happened. Rows that
  can't be read are listed as "fehlerhaft" instead of "übersprungen".
- Security: merchant logos are served with a sandboxing
  Content-Security-Policy and `nosniff`, so a stored SVG opened directly can
  no longer run scripts on the app origin (#6).
- Security: every page now sends a Content-Security-Policy. Scripts must come
  from the app or carry a per-request nonce; the app can't be framed by other
  sites.

## 0.3.25

- Payments: the "Gesendet" list loads 25 payments at first and fetches more
  when its end scrolls into view (or via "Weitere Zahlungen laden"), like
  the transactions. Drafts in the outbox are always shown in full.
- Direct debits: the sequence type (FRST, RCUR, FNAL, OOFF) always comes from
  the mandate and is shown read-only in the form. Before, the form offered a
  choice that it reset to the mandate's value on the next change.

## 0.3.24

- Scheduled transfers over FinTS: a transfer with "Ausführung am" after today
  is sent as a scheduled SEPA transfer (HKCSE) and executed by the bank on
  that date. Today or a past date executes immediately; instant transfers
  with a future date are refused with a clear message.
- FinTS transfers without an execution date no longer fail at DKB with
  "Ausführungsdatum darf nicht belegt werden": normal transfers now send the
  DK placeholder for "no date" instead of today, like instant transfers.
- SmartPaste for transfers: copy the bank details of an invoice and use
  "Einfügen aus Zwischenablage" (or ⌘V/Ctrl+V outside a text field) in the
  transfer form. Recipient, IBAN, BIC, amount and remittance are filled in
  where found; the IBAN must have valid check digits.
- Fixed more UI texts that did not match the behaviour: the statement
  download hint promised a reminder that is never sent, the database page
  gave the backup time without saying it is UTC, the file import listed
  PayPal only in the subtitle and showed "Format: Unbekannt" for PayPal
  files, and the bank connection page still pointed to a command-line FinTS
  setup.
- Page help now covers the sub-pages too (Abgleich, imports, statement
  download settings, bank connection, the payment tabs, account and category
  reports, taxes, database and log). Sub-pages that highlight their parent's
  nav entry show their own help via the new `help_for` layout attribute.
- Help for transactions: duplicates are proposed within three days, not a
  week.

## 0.3.23

- Statements: opening a statement in a new tab (the "Öffnen" button or the
  thumbnail) now marks it as read, like the preview does.
- Fixed UI texts that promised more than the app does: the auto-refresh hint
  in the settings said PSD2 connections keep syncing when the switch is off,
  the statements subtitle mentioned a search that does not exist, and the
  depots subtitle claimed prices are fetched automatically.
- Page help: a help button at the bottom right (or the `h` key) opens a panel
  next to the page that explains it: what it shows, common tasks, terms and
  shortcuts. The main pages have help texts, written in Markdown under
  `apps/finance_web/priv/help` and rendered at compile time; only a small,
  escaped Markdown subset with internal links is allowed.
- Added Credo and Sobelow to `mix precommit` and CI. Both fail only on new
  findings: Credo compares with the branch point from main, Sobelow skips the
  65 findings recorded in `.sobelow-baseline.json`, which expire on
  2027-06-30 and need a review by then.
- `mix precommit` now only checks, like CI: it fails on compiler warnings
  (the old `--warning-as-errors` flag was misspelled and ignored), on
  unformatted files and on unused lock entries instead of fixing them, and it
  runs `mix hex.audit`. CI runs `mix hex.audit` too.
- Updated `mint` to 1.12.2 (EEF-CVE-2026-155482).
- Liquidity: bookings tagged `einmalig` no longer count towards the variable
  spending estimate. The median only drops a whole unusual month, so a
  one-off bill inside a typical month (dentist, tax back payment) used to
  raise the weekly rate for three months. The card on /liquiditaet says so.
- Liquidity: the "Variable Ausgaben (Ø pro Woche)" rows in "Erwartete
  Buchungen" expand to the categories behind the rate, each with its weekly
  amount. They are the category totals of the median month, so they add up
  to the rate (give or take rounding).
- Build: tailwind 0.5.3. The Docker build failed to download the Tailwind
  binary from GitHub (`max_path_length_reached`); 0.4.1 capped the TLS
  certificate chain depth at 2.
- Liquidity: bookings in a transfer category ("Umbuchung – weder Einnahme
  noch Ausgabe", e.g. ETF, savings) no longer count as variable spending.
  A securities purchase from a depot clearing account has no counterparty,
  so the subscription detector couldn't claim it and it inflated the
  weekly rate. The reports already left these categories out.
- Liquidity: a direct debit whose creditor the bank renamed mid-series
  (e.g. "VATTENFALL EUROPE SALES" → "Vattenfall Europe Sales GmbH") no
  longer counts twice. The subscription detector groups such debits by
  IBAN and labels them with the newest spelling; the older bookings
  slipped into the variable spending estimate on top of the subscription.

## 0.3.22

- Accounts: the total row shows the euro sum in large type; sums in other
  currencies appear in small type below it instead of being appended. The
  dashboard does the same for "Gesamtvermögen" and "Konten".
- Accounts: while a bank connection syncs, its "Jetzt synchronisieren"
  button shows a spinning icon, "Wird abgerufen …" and the elapsed time
  (e.g. "0:42") — also for scheduled
  syncs, syncs started by the hotkey and syncs already running when the page
  opens. FinTS shows this only on the connection being fetched.

## 0.3.21

- MCP: write tokens get `create_category` and `delete_category`. A category
  is only deleted while no transaction or rule uses it; otherwise the tool
  returns an error with the number of transactions and rules.
- MCP: write tokens get `update_category` (rename a category, move it into
  another category group or out of any) and `merge_categories` (move all
  transactions and rules of one category to another and delete it).
  `list_categories` now also returns each category's group.
- MCP: write tokens get `set_merchant_icon`, which loads a merchant's logo
  from a website or image URL like "Logo von URL laden" on /merchants. The
  merchant can be given as written on a booking or as its merchant key.

## 0.3.20

- Strike: with `STRIKE_API_KEY` set, an administrator can import the Strike
  balances from /accounts ("Strike verbinden"). Each currency becomes an
  account; the BTC balance is booked as its EUR value at the current Strike
  rate. Balances refresh hourly; transactions are not imported.
- The Strike connection and its accounts are named "Strike.me"; a migration
  renames existing ones so the next sync keeps using them.

## 0.3.19

- /merchants shows each merchant under its full name (the most frequent
  counterparty text, without the address) instead of only the first word.
  The name can be changed with the pencil next to it; an empty name brings
  the derived one back. Grouping and logos are unchanged.

## 0.3.18

- Security: after 10 wrong passwords within 15 minutes, log-in (per email)
  and unlocking (per user) pause until the window ends (not in demo mode).
- Security: locking the session replaces its token, so a cookie copy taken
  before the lock no longer opens the app.
- Security: in production only the first user can register; set
  `ALLOW_REGISTRATION=true` to allow more accounts.
- `make docker_image`/`docker_deploy` pass `SQLCIPHER` as build arg.
- plug 1.21.0 (EEF-CVE-2026-155471).
- Security: only admins can change or test the instance-wide Telegram
  channel; crafted LiveView events from other users are rejected.
- Security: payment templates only accept the user's own template groups,
  payment drafts no longer take a bank connection from the form, and the
  split count of the bulk selection only looks at the user's own
  transactions.

## 0.3.17

- The dashboard's "Konten & Depots" widget shows the accounts in their
  groups, as on /accounts, with the summed balance per group. Groups can be
  collapsed there; the state is shared with /accounts and survives reloads.
- Bank logo for PayPal.
- /merchants: a merchant's logo can be loaded from its website. Enter the
  address (e.g. `paypal.com`) and press "Laden"; the app takes the page's
  apple-touch icon or favicon. Such logos are kept like uploads when the
  catalogue is fetched again. Only public addresses are fetched; local,
  private and tailnet addresses are refused, and the feature is off in demo
  mode.

## 0.3.16

- Keyboard control of the transaction list: `j`/`k` or the arrow keys move
  to the next or previous transaction and show its details, `Enter` reopens
  them, `c` picks the category, `t` edits the tags, `o` the note and `a`
  splits the transaction. The `?` dialog lists these keys.

## 0.3.15

- Keyboard shortcuts: `g` plus a letter jumps to the main pages (`g d`
  dashboard, `g t` transactions, `g k` accounts, …), `/` searches the
  transactions, `n` adds a transaction, `s` syncs all PSD2 connections and
  `?` lists every shortcut. They are ignored while typing in a field.
- Keyboard shortcut `u` opens a new transfer on the payments page.

## 0.3.14

- Bank logos for Wise and Strike.me. An account whose bank has no logo now
  shows the logo matching its own name, so "Strike.me" (bank: Banking
  Circle) and "Crypto.com" (bank: OpenPayd) get their service's logo.

## 0.3.13

- Connecting a PSD2 bank no longer fails with an internal server error when
  the provider sends an account without a name (e.g. Wise currency
  balances). Such accounts are named after their IBAN or currency.
- PSD2 bookings marked as debit (`DBIT`) are stored as outgoing amounts.
  Banks such as Wise and Trade Republic send unsigned amounts, so card
  payments and fees showed up as income.
- Connecting a PSD2 bank now really moves an existing account with the same
  IBAN (e.g. from a web login or an offline account) to the new connection.
  Before, only its name was overwritten and the account stayed on the old
  connection. Existing accounts keep their name.
- The FinTS import and the Trade Republic and Hanseatic Bank web logins
  also move an existing account with the same IBAN to their connection.
- A disconnected bank connection without accounts (e.g. left over from a
  failed authorization) can be removed with "Entfernen".
- When the Hanseatic Bank cannot be reached, the server log now names the
  cause (e.g. a connection timeout) instead of only showing "nicht
  erreichbar" in the browser.

## 0.3.12

- The FinTS sync reads the standing orders held at the bank (e.g. DKB) and
  shows them read-only with a "Bank" badge. They are part of the planned
  payments and the liquidity forecast, but never create outbox drafts,
  because the bank executes them itself. Standing orders the bank no longer
  reports are removed; a failed retrieval does not stop the sync.

## 0.3.11

- FinTS transfers at DKB: instant transfers no longer carry an execution
  date (DKB rejected them with 9150), and an order that DKB answers with
  3945 after the name check is now sent again with `HKVPA`, so the bank
  asks for the release. Before, such an order was shown as accepted but
  never executed.
- Internal transfers: the FinTS sync fills an empty account owner with the
  holder the bank reports, so FinTS accounts can be the target of an
  internal transfer. An owner entered by hand is kept.
- Contract analysis no longer fails when two analyses of the same contract
  run at the same time.

## 0.3.10

- /transactions: a right-click on a booking opens a context menu. "Suche
  nach …" lists all bookings with the same payee or payer over the whole
  history; the details column offers the same as "Alle Umsätze anzeigen".
  The menu also searches the category and similar amounts (±10 %), changes
  the category, toggles "geprüft", opens edit and split, creates or extends
  a rule from the booking and copies IBAN, amount or purpose. On a row that
  is part of a multi-row selection it acts on the whole selection. The
  selected account is kept for all searches.
- MCP: new read-only tool `simulate_sale` estimates the tax of selling a
  position today (FIFO gain, this year's tax without and with the sale). It
  finds the position by ISIN, WKN, symbol or part of the name;
  `portfolio_summary` now also lists the WKN.
- MCP: new read-only tool `portfolio_performance` compares the depots with a
  benchmark (default the S&P 500) in EUR over a period, with month-end values
  and the return per position. Buys and sells count as cash flows, not as
  gains. Prices come from Yahoo Finance, looked up by ISIN or name; paid-out
  dividends and positions sold before today are not included.

## 0.3.9

- /reports shows income per category below the expenses, with the same
  ring, category tree and change against the previous period.
- Categories can be marked as "Umbuchung" (e.g. Bitcoin, Tagesgeld): their
  bookings count neither as income nor as expenses anywhere in the reports,
  the dashboard and the MCP tools. With "Erstattungen mit Ausgaben
  verrechnen" a positive booking lowers the category's expenses instead of
  counting as income. Adds a migration.
- Dashboard: a click on a recent booking shows its details, where the
  category can be changed directly; "Bearbeiten" opens the edit dialog.
- Phones: the booking details and the edit dialog are bottom sheets with a
  scrolling body, and their fields no longer make iOS zoom in. Account
  rows on /accounts stay on one line; a tap reveals their actions.
- MCP: new read-only tools `spending_total`, `top_counterparties`,
  `compare_periods`, `portfolio_summary`, `liquidity_forecast`,
  `budget_status`, `tax_overview`, `account_balance_history` and
  `anomalies`. New write tools `set_category`, `create_rule`, `set_note` and
  `add_tags`, only available with the new MCP token type with write access;
  existing tokens stay read-only.

## 0.3.8

- /reports shows the last 12 months above the expenses by category, across
  the full width. The chart keeps its size on wide screens; without budgets
  the expenses panel takes the full width.

## 0.3.7

- Comdirect, Trade Republic and Hanseatic Bank remember their login like
  FinTS: the access number, phone number or user name is stored, the PIN or
  password stays in memory for up to 24 hours. The login form is prefilled,
  and "PIN vergessen" clears the cached PIN. A failed login forgets it.
- /accounts remembers which account groups are collapsed, across reloads
  and devices.

## 0.3.6

- Demo data: the depot history is computed backwards from today's value, so
  the depot curve no longer jumps up on the current day (#1).
- The README shows the depot page among the screenshots; the scripts that
  take the screenshots and the tour GIF are part of the repository
  (`scripts/demo_server.exs`, `scripts/readme_screenshots.mjs`,
  `scripts/readme_tour.mjs`).

## 0.3.5

- Bank syncs log a warning when they have to drop bookings without amount,
  booking date or id, naming the missing fields but no values.

## 0.3.4

- Hanseatic Bank: credit card bookings are imported again. Their dates
  arrive as DD.MM.YYYY, which the client could not read, so every booking
  was dropped without a message.
- Crypto.com accounts show the Crypto.com logo ("Logos laden").

## 0.3.3

- Import of the Crypto.com Visa card history (CSV from the Crypto.com App):
  card payments, top-ups and refunds; foreign amounts and the crypto sold
  for a top-up go into the purpose.
- Offline accounts can be created without choosing a bank first, e.g. for
  a credit card or cash.
- Hanseatic Bank: every account list of the web app is read, so the credit
  card appears as an account; a sync without any account now fails with a
  message instead of storing an empty connection.

## 0.3.2

- PDF statements from banks without `HKKAU`/`HKEKA`, such as DKB, via
  `HKEKP` (fints 0.2.0).
- Dashboard: a click on a booking in "Letzte Buchungen" opens the
  "Umsatz bearbeiten" dialog.
- iPad: account and group rows on `/accounts` stay on one line; the first
  tap reveals their actions.
- iPad: in the home-screen app, where iOS cannot print, the print button
  offers to open the page in Safari.

## 0.3.1

- `make docker_image` builds with the default docker builder again, so the
  image for `make docker_deploy` is loaded locally (0.3.0 built it in the
  multi-arch builder and never loaded it).

## 0.3.0

- Demo mode: `docker run -e DEMO_MODE=true …` starts the app with fresh
  sample data and the demo login on the log-in page. Bank connections,
  payments, uploads, MCP, notifications and outside downloads are switched
  off.
- The demo data moved from `scripts/demo_data.exs` into `Finance.Demo`; the
  script keeps its options.
- The Docker image is multi-arch (linux/amd64 and linux/arm64), so it also
  runs on Apple Silicon Macs and Raspberry Pi.

## 0.2.1

- The app shows its correct version (0.2.0 still displayed 0.1.0).
- README with screenshots.

## 0.2.0

- First public release of the source code.

## 0.1.0

- First tagged release: Docker image and macOS DMG.
