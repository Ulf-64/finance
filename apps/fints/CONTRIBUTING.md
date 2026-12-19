# Contributing to the FinTS library

This guide explains where a change belongs and walks through adding a new
business transaction (Geschäftsvorfall). `FinTS.Statements` (statement PDFs
with `HKKAU`/`HKEKA`) serves as the worked example; every snippet below is
taken from it or from its test.

Work in a clone of the [repository](https://gitlab.com/elixir7442752/finance)
(library in `apps/fints`): tests, fixtures and the anonymization scripts are
not part of the Hex package.

## Where does my change go?

| You want to … | Change |
|---|---|
| support another PIN/TAN bank | usually nothing: pass endpoint, bank code and your product ID to `FinTS.Dialog`. TAN methods, segment versions and formats come from the bank parameters (BPD). |
| add a BIC or a bank-specific workaround | `lib/fints/quirks.ex` only |
| add a business transaction (e.g. standing orders) | `lib/fints/segments.ex`, a new module `lib/fints/<name>.ex`, a test, and sometimes `lib/fints/params.ex` — see below |
| add a payload format (e.g. camt.054) | a new parser module with pure functions, called from the business module |
| add a non-PIN/TAN security procedure (chip card, key file) | not supported; `FinTS.Envelope` and `FinTS.Dialog` assume PIN/TAN. Open an issue first. |
| connect a bank without FinTS | does not belong in this library |

Layers, from bottom to top: `FinTS.Wire` (syntax) → `FinTS.Segments`
(declarative segment definitions) → `FinTS.Envelope` (message frame,
`HNVSK`/`HNSHK`) → `FinTS.Dialog` and `FinTS.Params` → business modules
(`Sync`, `Transactions`, `Statements`, `Depots`, `Transfers`). A new business
transaction never touches `Wire` or `Envelope`.

`Wire`, `Segments` and `Envelope` are internal (`@moduledoc false`): you may
change them inside the library, but callers must not depend on them. Read the
comment at the top of each file for its rules.

## Adding a business transaction

A business transaction is a request segment `HKxyz` that the bank answers
with `HIxyz`. The bank announces support for it with a parameter segment
`HIxyzS` in the BPD and enables it per user in `HIPINS`. You need three
things, plus a test.

### 1. Describe the segments (`lib/fints/segments.ex`)

Add a `definition/2` clause for every version of the request and the
response you support. A definition is an ordered list of
`{name, type, options}`; a data element group is
`{name, {:group, fields}, options}`. Reuse the shared groups (`kti1_fields/0`
for IBAN/BIC accounts, `account3_fields/0` for national accounts,
`report_period_fields/0`) instead of repeating them.

```elixir
def definition("HKEKA", version) when version in [4, 5] do
  {:ok,
   [
     {:account, {:group, kti1_fields()}, []},
     {:statement_format, :code, optional: true},
     {:statement_number, :num, []},
     {:statement_year, :num, length: 4},
     {:max_number_responses, :num, optional: true},
     {:touchdown_point, :an, optional: true}
   ]}
end

def definition("HIKAU", version) when version in [1, 2] do
  {:ok,
   [
     {:statement_number, :num, []},
     {:confirmation, :code, []},
     {:collection_possible, :jn, []},
     {:year, :num, optional: true},
     {:date_created, :dat, optional: true},
     {:time_created, :tim, optional: true},
     {:creation_type, :an, optional: true}
   ]}
end
```

Field types map to Elixir values: text types (`:an`, `:id`, `:code`, `:dig`,
`:ctr`) are strings, `:num`/`:znum` integers, `:dat` a `Date`, `:tim` a
`Time`, `:jn` a boolean and `:bin` a binary. Take the field order from the
FinTS specification (*Messages – Multibankfähige Geschäftsvorfälle*), not
from a single bank's response: trailing optional fields are often left out.

Group clauses by segment type, as the existing ones are. Unknown types and
versions fall through to `definition(_type, _version), do: :error`.

### 2. Check what the bank offers (`lib/fints/params.ex`)

In most cases **no change is needed**. `FinTS.Params` already records

* every parameter segment `HI…S` and its versions in `parameter_versions`,
* the jobs from `HIPINS` in `jobs`.

`Params.command_version/3` picks the highest version that both you and the
bank support, using the naming rule `HKEKA` → `HIEKAS`:

```elixir
defp command_version(session, type, candidates) do
  case Params.command_version(session.params || %Params{}, type, candidates) do
    {:ok, version} -> {:ok, version}
    :error -> {:error, :no_pdf_support}
  end
end
```

Add an `apply_raw/2` clause only when you need a *value* from the parameter
segment, for example the maximum number of days in `HICAZS`. Keep the result
in a new struct field and expose it with a small function, like
`Params.statement_max_days/2`. Return `acc` unchanged for layouts you do not
recognise: an unexpected BPD must never break the dialog.

### 3. Write the module (`lib/fints/<name>.ex`)

The module builds the request segment, sends it through the dialog, and turns
the response into plain data. Use `FinTS.Dialog.request_with_tan/4` for the
request: it adds `HKTAN` process 4, asks `on_challenge` for the TAN, retries a
rejected TAN and hands an open decoupled challenge back to the caller. Do not
write your own TAN loop.

```elixir
def fetch(%Dialog{} = session, account_ref, opts \\ []) do
  with {:ok, account} <- find_account(session, account_ref),
       account = Map.put(account, :bic, Quirks.bic(account.bank_code, opts[:bics])),
       {:ok, list_version} <- command_version(session, "HKKAU", [2, 1]),
       {:ok, entries, session} <- list(session, account, list_version, opts),
       # ...
       do
    {:ok, statements, session}
  end
end

defp download_one(session, account, version, entry, opts) do
  segment = hkeka(version, account, entry.number, entry.year)

  with {:ok, segments, session} <-
         Dialog.request_with_tan(session, [segment], "HKEKA", opts[:on_challenge]),
       {:ok, statement} <- parse_statement(segments, entry, bank_code(session), account_ref) do
    {:ok, statement, session}
  end
end
```

Conventions every business module follows:

* **Signature:** `fetch(session, …, opts)` or `execute(session, …, opts)`
  with `:on_challenge` in `opts`.
* **Return values:** `{:ok, result, session}`,
  `{:tan, %FinTS.Challenge{}, session}` when a challenge is still open, or
  `{:error, reason}`. Always return the new session: the message number and
  dialog state change with every request.
* **Request segments** are maps `%{type:, version:, number: 99, fields:}`;
  the envelope renumbers them. Build one function clause per version
  (`hkeka(3, …)`, `hkeka(version, …) when version in [4, 5]`).
* **Responses:** find your `HI…` segment by type and decode it with
  `Segments.decode/1`. Read bank messages (`HIRMS`, e.g. touchdown `3040`)
  with `Segments.decode_raw/1`.
* **Paging:** if the bank answers with touchdown code `3040`, send the same
  request again with `touchdown_point` set and stop after a fixed number of
  pages (see `list_page/7`).
* **Result data:** return maps or structs with atom keys, `Decimal` for
  amounts and `Date` for dates. Document them with `@type` and `@spec`.
  Callers must never have to look at wire segments.
* **Bank-specific behaviour** goes to `FinTS.Quirks`, not into your module.
* Comments, docs and test names are in English.

Finally, list the module under "Public API" in `lib/fints.ex`.

### 4. Test it

Tests run without a bank: a transport function replaces HTTP, decodes the
request and returns a prepared response. Start from
`test/fints/statements_test.exs`:

```elixir
transport = fn _url, body, _opts ->
  request = Wire.decode!(body)
  segments = inner_segments(request)
  types = Enum.map(segments, &segment_type/1)
  send(parent, {:request, request})

  response =
    cond do
      "HKKAU" in types -> hkkau_response(page)
      "HKEKA" in types -> hkeka_response(number)
      true -> success_response()
    end

  {:ok, response}
end

assert {:ok, statements, _session} =
         Statements.fetch(%{session | transport: transport}, %{iban: "XX99999999999999999999"})
```

The responses are built from segment lists and `Envelope.encode/1`, so a test
can describe exactly the case it needs. Cover at least:

* the happy path, including the request fields you sent (`assert_receive
  {:request, …}` and `Segments.decode/1` on your segment),
* every request version you support,
* a bank that does not offer the job (`Params.command_version/3` returns
  `:error`),
* paging, if the response can be split,
* a TAN challenge, if the job can require one (respond with `HIRMS` code
  `0030` and a `HITAN` segment).

Run the library tests with `mix test`. Inside the umbrella, also run
`mix precommit` in the umbrella root before a merge request.

### 5. Add a recorded fixture (recommended)

Hand-built responses show what you expect the bank to send. A recorded
response shows what it really sends, so add one when you can.

1. Record the dialog with any FinTS client that logs the raw messages
   (AqBanking logs them per dialog).
2. Anonymize it with `scripts/fints_anonymize_logs.py`. The script replaces
   names, IBANs, account and customer IDs, amounts and free text with
   placeholders of the same length, so message sizes and `@<length>@` binary
   fields stay valid. Pass the log file, the number of the message in the
   log (counted from 1) and the output file:
   `python3 scripts/fints_anonymize_logs.py dialog.log 3 test/fixtures/mybank_xyz_response.fints`.
   It understands AqBanking logs; for other clients, extract the raw message
   and call `anonymize/1` from Python.
3. Read the result yourself before committing. The script cannot recognise
   every kind of personal data, for example names in unusual positions.
4. Put one message per file into `test/fixtures/` as
   `<bank>_<job>_<request|response>.fints` and add a line to
   `test/fixtures/README.md`.

`FinTS.FixturesTest` then checks automatically that the file round-trips byte
for byte and that its length header is correct. Use the fixture in your test
by returning it from the transport, or parse it directly:

```elixir
message = File.read!(Path.join(__DIR__, "../fixtures/comdirect_saldo_response.fints"))
{:ok, segments} = FinTS.Wire.decode(message)
```

## Checklist for a merge request

- [ ] `definition/2` clauses for every request and response version
- [ ] `Params` changed only if a parameter value is needed
- [ ] business module uses `Dialog.request_with_tan/4` and returns
      `{:ok, result, session} | {:tan, challenge, session} | {:error, reason}`
- [ ] result types documented with `@type`/`@spec`, `Decimal` and `Date`
      where applicable
- [ ] bank-specific code only in `FinTS.Quirks`
- [ ] tests for happy path, versions, missing support and TAN
- [ ] fixtures anonymized and checked by hand
- [ ] module listed in `lib/fints.ex`
- [ ] `mix precommit` passes
