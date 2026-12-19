# FinTS segments from the real comdirect and DKB logs

Status: recorded from AqHBCI 6.9.1 on 2026-11-17 to 2026-11-20. This list is
the basis for `FinTS.Segments` and the later parameter/business milestones.

Sources:

- comdirect: `data/aqbanking/profiles/1/comdirect/backends/aqhbci/data/banks/de/20041111/logs/`
- DKB: `data/aqbanking/profiles/1/dkb/backends/aqhbci/data/banks/de/12030000/logs/`

The anonymized messages are in `apps/fints/test/fixtures/`.

## Security and dialog

| Segment | Version | Notes |
|---|---|---|
| `HNHBK` | 3 | message size, HBCI 300, dialog ID, message number |
| `HNHBS` | 1 | message number |
| `HNVSK` | 3 | `PIN:2`, security function 998 |
| `HNVSD` | 1 | inner `HNSHK` … `HNSHA` |
| `HNSHK` | 4 | `PIN:2`, security function 901 (two-step TAN) |
| `HNSHA` | 2 | PIN/TAN masked in the log |
| `HKIDN` | 2 | anonymous customer ID `9999999999`, system ID `0` |
| `HKVVB` | 3 | BPD/UPD version, language, product |
| `HKTAN` | 6 | TAN process 4 |
| `HITAN` | 6 | challenge, decoupled/SCA, TAN medium |
| `HKEND` | 1 | dialog end |
| `HIRMG` | 2 | global response |
| `HIRMS` | 2 | per-segment response |

Observed details that differ from the first draft of the plan:

- comdirect offers **HITANS v6**, not v7. `HKTAN`/`HITAN` v6 are required.
- The two-step security profile is `PIN:2`; `HNSHK` uses security function
  `901`. The plan only mentioned `PIN:1` and `999`.
- `HNSHK.security_reference` is the timestamp of the message, for example
  `20261120134105`, not a short random number.
- `HNSHA` contains the masked PIN, and in TAN messages the masked TAN
  (`******:******`).
- No `HHD_UC` image challenge occurred; photoTAN (HITANS code 902) is
  advertised but was not exercised.

## Comdirect BPD (`HIBPA` v3)

The anonymous dialog returns the complete BPD. Versions observed:

| Segment | Version | Segment | Version |
|---|---|---|---|
| `HIBPA` | 3 | `HISHV` | 3 |
| `HIKOM` | 4 | `HIVPPS` | 1 |
| `HIVPAS` | 1 | `HIFGBS` | 3 |
| `HIFRDS` | 1 | `HIKAZS` | 5 |
| `HISALS` | 5 | `HIWPDS` | 5 |
| `DIKKSS` | 3 | `DIKKUS` | 2 |
| `DIKAUS` | 2 | `HICAZS` | 1 |
| `HISPAS` | 1 | `HICUBS` | 1 |
| `HIIPZS` | 1 | `HIIPSS` | 1 |
| `HIIPMS` | 1 | `HIISSS` | 1 |
| `HICUIS` | 1 | `HICCSS` | 1 |
| `HICCMS` | 1 | `HICSES` | 1 |
| `HICSAS` | 1 | `HICSBS` | 1 |
| `HICSLS` | 1 | `HICDES` | 1 |
| `HICDBS` | 1 | `HICDNS` | 1 |
| `HICDUS` | 1 | `HICDLS` | 1 |
| `HITANS` | 6 | `HIPINS` | 1 |
| `HIUPA` | 4 | `HIUPD` | 6 |

The UPD contains four accounts: two current accounts, one call-money account
and one securities account. `HIUPD` v6 carries the IBAN, owner names, product,
limits and allowed transactions.

The anonymous dialog returns `HIUPA` v4 but no `HIUPD` segments. The accounts
arrive with the login response and use UPD version 2. `FinTS.Params.parse/2`
can merge both parameter sets.

Notable parameter contents:

- `HICAZS` v1 offers `camt.052.001.02` (and its XSD).
- `HISPAS` v1 offers `pain.001.003.03`.
- `HIIPZS` v1 offers instant payments with `pain.001.001.09` and
  `pain.001.003.01`.
- `HIVPPS` v1 supports VoP for `HKIPZ`, `HKCUI`, `HKCCS`, `HKCDE`, `HKCDN`,
  `HKCSE`, `HKCSA`, `HKIPM`, `HKCCM`.
- `HIPINS` enables `HKSAL`, `HKKAZ`, `HKCAZ`, `HKCCM`, `HKCCS`, `HKCUI`,
  `HKCSE`, `HKCSA`, `HKCSL`, `HKCDE`, `HKCDN`, `HKCDU`, `HKCDL`, `DKKKU`,
  `DKKKS`, `DKKAU` and `HKTAN`.
- `HITANS` v6 offers `901` mobileTAN and `902` photoTAN.

## Business transactions from the old AqBanking reference logs

| Request | Version | Response | Version | Notes |
|---|---|---|---|---|
| `HKSAL` | 5 | `HISAL` | 5 | balance request works |
| `HKCAZ` | 1 | `HICAZ` | 1 | request must use the IBAN; the old helper sent the account number and got `3010`/`3905` |
| `HKCCM` | 1 | — | — | the old helper used the batch transfer even for one payment |
| `HKVPP` | 1 | `HIVPP` | 1 | VoP query, response with `0025` (no name deviation) |
| `HKVPA` | 1 | — | — | VoP execution after the check |
| `HKSPA` | 1 | `HISPA` | 1 | securities account, out of scope |

`HIWPDS` v5 steht in der comdirect-BPD, aber `HIPINS` deaktiviert den Auftrag
(`HKWPD:N`). `FinTS.Depots` meldet dort `:not_supported`. Banken, die `HKWPD`
freigeben, liefern `HIWPD` mit einer MT535-ähnlichen Binärstruktur; der Client
liest daraus Name, ISIN/WKN, Stück/Nominal, Kurs, Währung und Einstandspreis.

Consequences for the milestones:

- **M3:** `FinTS.Dialog` implements the PIN login, `HKSYN`, `HKTAN v6`
  process 4/2/S and `HKEND` against the recorded setup/login messages.
- **M4:** `FinTS.Sync` sends `HKSAL`/`HKCAZ` with the IBAN and parses
  `HISAL`/`HICAZ`; `FinTS.Camt` handles camt.052/053. The live run against
  comdirect is done; repeated syncs must stay duplicate-free.
- **M5:** `FinTS.Transfers` baut `HKVPP` + `HKCCS`/`HKIPZ`, wertet `HIVPP`
  und pain.002 aus und bestätigt mit `HKVPA`. `FinTS.Sepa` erzeugt
  `pain.001.003.03` bzw. `pain.001.001.09` für Echtzeit. Die alten AqBanking-Referenzlogs
  enthalten nur `HKCCM`; `HKCCS`/`HKIPZ` und der falsche Name werden erst im
  Live-Test geprüft.

## DKB

The DKB profile reaches the dialog init with `HKIDN v2`/`HKVVB v3`, but the
bank answers with:

```
9800 Dialog abgebrochen.
9078 Dialog abgebrochen - FinTS-Produkt ist nicht registriert.
3079 Bitte wenden Sie sich an den Hersteller Ihres Banking-Programms.
```

This matches the plan: the DKB product ID is not registered yet.

## Codes seen in the logs

| Code | Meaning |
|---|---|
| `0020` | dialog initialized / order executed |
| `0025` | no name deviation (VoP) |
| `0030` | TAN required |
| `0010` | message received / order accepted |
| `0100` | dialog ended |
| `3050` | UPD/BPD outdated, current version included |
| `3060` | warnings/hints included |
| `3076` | strong customer authentication not necessary |
| `3905` | please send the request again |
| `3920` | available TAN methods |
| `3010` | account number invalid |
| `9076` | name comparison required |
| `9078` | FinTS product not registered |
| `9800` | dialog aborted |
| `9955` | TAN method not allowed |
