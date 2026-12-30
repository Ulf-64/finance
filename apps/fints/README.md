# FinTS

A native Elixir client for FinTS 3.0 (formerly HBCI) with the PIN/TAN
procedure, the online banking protocol of German banks.

It reads balances, transactions (camt.052 and MT940), statement PDFs and
securities accounts, and sends SEPA and instant transfers including
Verification of Payee (VoP). TAN challenges are passed to a callback, so the
library works with any user interface: a CLI, a LiveView or a bot.

The library has been used in production with comdirect and DKB. Other
PIN/TAN banks usually work without code changes, because the client reads
segment versions, TAN methods and formats from the bank parameters (BPD).

## Limits

* **PIN/TAN only.** HBCI with chip card or key file (DDV, RDH, RAH) is not
  supported.
* **You need your own FinTS product ID.** Every FinTS client must be
  registered with the Deutsche Kreditwirtschaft; registration is free. Banks
  reject unregistered clients (for example DKB with code `9078`). The library
  has no default product ID; pass yours as `:product_name`.
* **No receipts for statements.** The receipt message `HKQTG` is not
  implemented; a required receipt is reported in the result but not sent.
* **Standing orders are read-only.** `HKCDB` lists them; creating, changing
  or deleting them (`HKCDE`/`HKCDN`/`HKCDL`) is not implemented.
* **Banks without FinTS** (neobanks, brokers with their own API) are out of
  scope.

## Installation

```elixir
def deps do
  [
    {:fints, "~> 0.1"}
  ]
end
```

Register your product ID at
[fints.org](https://www.fints.org/de/hersteller/produktregistrierung) before
the first login.

## Usage

```elixir
on_challenge = fn %FinTS.Challenge{} = challenge ->
  IO.puts(challenge.text)

  if challenge.decoupled do
    # Confirmed in the banking app; the library polls the bank afterwards.
    IO.gets("Confirm in your banking app, then press Enter")
    {:ok, ""}
  else
    {:ok, IO.gets("TAN: ") |> String.trim()}
  end
end

{:ok, session} =
  FinTS.Dialog.open(
    endpoint: "https://fints.example-bank.de/fints",
    bank: %{country: "280", bank_code: "12345678"},
    user_id: "login",
    pin: "secret",
    product_name: "YOUR_PRODUCT_ID",
    synchronize: true
  )

{:ok, accounts, session} =
  FinTS.Sync.fetch(session, from: ~D[2026-01-01], on_challenge: on_challenge)

for %{account: account, balance: balance, transactions: transactions} <- accounts do
  IO.puts("#{account.iban}: #{balance && balance.amount} #{balance && balance.currency}")

  for %FinTS.Transaction{} = t <- transactions do
    IO.puts("  #{t.booking_date} #{t.amount} #{t.payee || t.payer} #{t.purpose}")
  end
end

FinTS.Dialog.close(session)
```

`Dialog.open/1` can itself return `{:tan, challenge, session}` when the bank
asks for a TAN at login; answer it with `FinTS.Dialog.submit_tan/4`.

Store the system ID and the bank parameters (`session.system_id`,
`session.params`) between runs: a new system ID makes the bank ask for a TAN
again, and stored parameters save a round trip.

To see what a bank supports without logging in:

```
mix fints.bpd --endpoint https://fints.example-bank.de/fints \
  --bank-code 12345678 --product-id YOUR_PRODUCT_ID
```

Endpoints and bank codes are listed in the FinTS institute list of the
Deutsche Kreditwirtschaft.

## Public API

| Module | Purpose |
|---|---|
| `FinTS.Dialog` | open and close a dialog, send requests, answer TAN challenges |
| `FinTS.Sync`, `FinTS.Transactions` | balances and transactions |
| `FinTS.Statements` | statement PDFs |
| `FinTS.Depots` | securities accounts |
| `FinTS.StandingOrders` | SEPA standing orders held at the bank (read-only) |
| `FinTS.ScheduledTransfers` | Scheduled SEPA transfers held at the bank: list and delete |
| `FinTS.Transfers` | SEPA and instant transfers with VoP |
| `FinTS.Params` | what the bank supports (BPD/UPD) |
| `FinTS.Challenge`, `FinTS.Transaction`, `FinTS.Balance` | data types |
| `FinTS.Camt`, `FinTS.Mt940`, `FinTS.Sepa`, `FinTS.VoP` | payload formats |
| `FinTS.Transport` | behaviour for the HTTP transport (default: `Req`) |
| `FinTS.Quirks` | bank-specific data and workarounds |

`FinTS.Wire`, `FinTS.Segments` and `FinTS.Envelope` are internal and may
change in any release.

## Security

PIN and TAN are only held in memory for the duration of a dialog. FinTS
PIN/TAN does not encrypt the message content itself; the transport relies on
TLS. The library never logs PINs or TANs; keep it that way when you add
logging to your application.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for where changes belong, how to add a
business transaction and how to record anonymized test fixtures.

## License

MIT, see [LICENSE](LICENSE).
