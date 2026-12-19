# FinTS test fixtures

These files are length-preserving anonymized copies of AqHBCI 6.9.1 logs from
the production host (`/opt/finance/data/aqbanking/profiles/1/...`, legacy statement profiles). They cover
the comdirect profile (`280:20041111`) and the DKB profile (`280:12030000`).

Each file contains exactly one complete FinTS message. Messages that AqHBCI
logs both unwrapped and wrapped use the wrapped variant where one exists; the
anonymous comdirect and DKB dialogs are unwrapped because the bank logs them
that way.

## Anonymization

PIN and TAN are already masked by AqHBCI (`******` / `******:******`). The
remaining customer data was replaced by the script
`scripts/fints_anonymize_logs.py`:

- IBANs, account numbers, customer IDs, user IDs, system IDs and dialog IDs
  are replaced by same-length placeholders (`X` for letters, `9` for digits).
- Names, remittance information and TAN challenge texts are replaced the same
  way.
- Amounts keep their punctuation and currency but lose their digits.
- Free text in pain.001/pain.002 XML is replaced; XML tags and attributes stay
  intact so the payload remains well-formed.
- Opaque binary identifiers (VoP ID, polling ID, HHD_UC) are zero-filled.
- Protocol placeholders keep their meaning: the initial dialog ID stays `0`,
  the anonymous customer ID stays `9999999999`, and the masked PIN/TAN stay
  masked.

The replacement is length-preserving, so `HNHBK.message_size` and every
`@<length>@` binary field stay valid. `FinTS.FixturesTest` checks that every
fixture round-trips byte for byte.

## Files

| File | Content |
|---|---|
| `comdirect_anonymous_bpd_request.fints` | anonymous `HKIDN`/`HKVVB` with dialog ID 0 |
| `comdirect_anonymous_bpd_response.fints` | BPD/UPD with `HIBPA`, `HITANS v6`, `HIVPPS v1`, `HIPINS v1`, … |
| `comdirect_login_request.fints` | login with `HNVSK`/`HNSHK`, `PIN:2`, security function 901 |
| `comdirect_login_response.fints` | login response with UPD and `HITAN v6` challenge |
| `comdirect_setup_request.fints` | first dialog with `HKSYN` to obtain a system id |
| `comdirect_setup_response.fints` | BPD and `HISYN`, no accounts yet |
| `comdirect_saldo_request.fints` | `HKSAL v5` with `HKTAN v6` |
| `comdirect_saldo_response.fints` | `HISAL v5` and `HITAN v6` |
| `comdirect_camz_request.fints` | `HKCAZ v1` |
| `comdirect_camz_error_response.fints` | rejected `HKCAZ` (`3010`/`3905`) |
| `comdirect_transfer_request.fints` | `HKCCM v1` with pain.001 and `HKTAN v6` |
| `comdirect_transfer_9076_response.fints` | transfer rejected because of `9076` (name check) |
| `comdirect_vop_request.fints` | `HKVPP v1` and `HKCCM v1` |
| `comdirect_vop_response.fints` | `HIVPP v1` with pain.002 |
| `comdirect_vop_confirm_request.fints` | `HKVPA v1` with `HKTAN v6` |
| `comdirect_vop_confirm_response.fints` | confirmation with `HITAN v6` |
| `dkb_init_request.fints` | anonymous DKB dialog init |
| `dkb_9078_response.fints` | DKB rejects the product ID (`9078`) |
| `dkb_anonymous_bpd_response.fints` | anonymous DKB BPD with `HITANS v6` (chipTAN) and `HITANS v7` (DKB App 940); recorded directly, only the dialog ID replaced |

`dialog_init.fints` is a separate synthetic example from the public FinTS
documentation; it contains no customer data.
