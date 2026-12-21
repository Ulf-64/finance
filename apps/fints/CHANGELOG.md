# Changelog

Releases of the `fints` package are tagged `fints-v<version>`, separately
from the Finance app.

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
