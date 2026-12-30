defmodule FinTS do
  @moduledoc """
  A native FinTS 3.0 client for the PIN/TAN procedure. See the README for
  usage and limits, and CONTRIBUTING for how to extend the library.

  Public API:

    * `FinTS.Dialog` — opens a PIN/TAN dialog, sends requests, answers TAN
      challenges (`submit_tan/4`, `request_with_tan/4`) and closes it.
    * `FinTS.Sync`, `FinTS.Transactions` — balances and transactions
      (`HKSAL`, `HKCAZ`/`HKKAZ`) with touchdown paging and period windows.
    * `FinTS.Statements` — statement PDFs (`HKKAU`/`HKEKA` or `HKEKP`).
    * `FinTS.Depots` — securities accounts (`HKWPD`).
    * `FinTS.StandingOrders` — SEPA standing orders held at the bank (`HKCDB`).
    * `FinTS.ScheduledTransfers` — list and delete scheduled SEPA transfers (`HKCSB`, `HKCSL`).
    * `FinTS.Transfers` — SEPA and instant transfers with VoP.
    * `FinTS.Params` — what the bank supports, read from BPD/UPD.
    * `FinTS.Camt`, `FinTS.Mt940`, `FinTS.Sepa`, `FinTS.VoP` — payload formats.
    * `FinTS.Transport` — behaviour for the HTTP transport.
    * `FinTS.Quirks` — bank-specific data and workarounds.

  Data types: `FinTS.Challenge`, `FinTS.Transaction` and `FinTS.Balance`.

  `FinTS.Wire`, `FinTS.Segments` and `FinTS.Envelope` implement the wire
  format and are internal; they may change in any release.

  PIN/TAN does not encrypt the message content itself; `HNVSK`/`HNVSD` only
  wrap the signed segments, and the transport relies on TLS.
  """

  @typedoc """
  A decoded FinTS segment as returned by `FinTS.Dialog.request/3`: the header
  element followed by the data elements. A scalar is a string, or
  `{:binary, data}` for binary fields; a data element group is a list of
  scalars.
  """
  @type segment :: [scalar | [scalar]]
  @typep scalar :: binary() | {:binary, binary()}
end
