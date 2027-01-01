# Changelog

Releases of the `fints` package are tagged `fints-v<version>`, separately
from the Finance app.

## Unreleased

- `FinTS.Mt940.parse/2` takes the year of a booking's entry date from its
  value date instead of the statement's or the current year, so bookings
  around the year end get the right booking date, also for statements
  without an opening balance line.

## 0.6.0

- `FinTS.ScheduledTransfers.change/4` changes a listed scheduled transfer
  (`HKCSA` v1): amount, execution date and remittance information, with
  the payee, end-to-end id and pain schema of the listed order. It runs
  through `FinTS.Transfers.execute/3` with Verification of Payee and TAN,
  because banks require VoP for `HKCSA`.
- `FinTS.Transfers.execute/3` sends `HKCSA` when `:order_id` is given and
  accepts `:sepa_descriptor` to keep the bank's schema. `"bank_reference"`
  is also read from `HICSA`.
- Tested against DKB: changing works with VoP and TAN. A scheduled
  transfer appears in the `HKCSB` list only a few minutes after `HKCSE`
  returned 0010, so it cannot be changed or deleted right after sending.

## 0.5.0

- `FinTS.Transfers.execute/3` returns the order id from `HICSE` as
  `"bank_reference"` for a scheduled transfer (it was always `nil`). Banks
  may leave it out.
- New `FinTS.ScheduledTransfers`: `list/3` reads the scheduled SEPA
  transfers of an account (`HKCSB` v1/`HICSB`, paged by touchdown point) with
  order id, payment, execution date and the "deletable"/"changeable" flags;
  `delete/3` deletes a listed order (`HKCSL` v1) with its order id and the
  pain message from the list, with TAN.
- Tested against DKB: it lists a scheduled transfer under an id other than
  the one from `HICSE`, and with the business day it moved a weekend date
  to. Find the order to delete by its payment data, not just by id or exact
  date.

## 0.4.0

- `FinTS.Transfers.execute/3` sends a transfer with
  `requested_execution_date` as scheduled SEPA transfer (`HKCSE`) instead of
  `HKCCS`, with the same VoP and TAN flow. An instant transfer with a date
  returns `{:error, :instant_with_execution_date}`.
- Normal transfers (`HKCCS`) without a requested date now use the DK
  placeholder `1999-01-01` as execution date too, instead of today. DKB
  rejected today's date with 9150 ("Ausführungsdatum darf nicht belegt
  werden").

## 0.3.0

- `FinTS.StandingOrders.fetch/2` reads the SEPA standing orders held at the
  bank (`HKCDB` v1/`HICDB`), paged by touchdown point: payment from the
  pain.001 message plus the schedule (first date, time unit, interval,
  execution day, last date).

## 0.2.1

- Instant transfers (`HKIPZ`) without a requested date use the DK
  placeholder `1999-01-01` as execution date. DKB rejected today's date
  with 9150 ("Ausführungsdatum darf nicht belegt werden").
- `FinTS.Transfers.execute/3`: when the bank answers the VoP check with
  3945 and no TAN challenge (DKB), the order is sent again together with
  `HKVPA`, after the VoP decision on a name deviation, and the TAN
  challenge follows. Before, such an order was returned as accepted
  although the bank never executed it.

## 0.2.0

- Statement PDFs via `HKEKP` for banks without `HKKAU`/`HKEKA` (e.g. DKB):
  the bank sends the statements not retrieved yet, paged by touchdown
  point. Base64-encoded PDFs are decoded.
- Statement `number` and `year` may be `nil` (`HIEKP` without them); such
  statements carry no bank identifier.

## 0.1.0

First release on Hex.

- FinTS 3.0 dialog with PIN/TAN, including decoupled app approval.
- Balances and transactions (camt.052 and MT940), statement PDFs and
  securities accounts.
- SEPA and instant transfers with Verification of Payee.
- `mix fints.bpd` to inspect a bank's parameters without logging in.
