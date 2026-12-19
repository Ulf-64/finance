# FinTS-Client in Elixir

Plan vom 2026-11-20. Status: M0–M7 umgesetzt. Einrichtung und Sync laufen live
gegen comdirect; M7 hat AqBanking, den C-Helper und Python entfernt. PDF-Kontoauszüge laufen nativ über
`HKKAU`/`HKEKA`.

## Hintergrund

FinTS lief ursprünglich über zwei fremde Stacks:

- **AqBanking** (C-Helper, `Finance.Banking.AqBankingBridge`) für Einrichtung
  und Überweisungen.
- **python-fints** (`camt_sync.py`) für den Umsatzabruf der comdirect, weil die
  comdirect die Umsatzanfragen von AqBanking ablehnt.

Beim ersten echten Überweisungsversuch (2026-11-20) zeigten sich die Grenzen
von AqBanking:

- Namensabgleich (Verification of Payee) erst ab 6.8; dafür musste das Image
  auf Debian trixie umziehen.
- Profile aus älteren Versionen haben keine VoP-Parameter in der BPD; nötig
  war ein eigenes Kommando `update-bpd`.
- Keine Echtzeitüberweisung (`HKIPZ`), auch nicht in 6.9.
- Fehlertexte der Bank nur über die Job-Logdateien erreichbar; Rückfragen nur
  über eine Konsolen-GUI.

Neue Bankanbindungen werden nativ in Elixir geschrieben (Muster
`Finance.Banking.HanseaticClient` / `HanseaticSource`). Dieser Plan überträgt
das auf FinTS.

## Ziel und Abgrenzung

Ein schlanker FinTS-3.0-Client (PIN/TAN) in Elixir, der den C-Helper und
`camt_sync.py` für comdirect und später DKB ersetzt.

Im Umfang:

- Bankparameter (BPD/UPD) abrufen, Dialog aufbauen
- Saldo (`HKSAL`), Umsätze als camt (`HKCAZ`)
- Überweisung (`HKCCS`), Echtzeitüberweisung (`HKIPZ`),
  Namensabgleich (`HKVPP`/`HKVPA`)
- Depotbestand (`HKWPD`/`HIWPD`), sofern die Bank den Auftrag in `HIPINS`
  freigibt
- TAN per App-Freigabe (decoupled, z. B. pushTAN), Text-TAN, photoTAN-Bild

Nicht im Umfang:

- chipTAN optisch (Flicker), HBCI-Chipkarte/RDH
- Sammelüberweisungen, Lastschriften, Wertpapierorders
- eine allgemeine Bibliothek für fremde Projekte

Nebenbedingung: Die App merkt vom Wechsel nichts. Die Fassade bietet
`sync/3`, `transfer/4` und `setup_profile/3` mit denselben Rückgaben und
demselben Challenge-Format. LiveView, `Payments` und `LedgerImport` bleiben
unverändert.

## Architektur

```
Finance.Banking.FinTSClient   Fassade: sync/3, sync_depots/3, transfer/4, setup_profile/3
└─ FinTS
   ├─ Wire        Kodieren/Dekodieren: Segmente, Datenelemente, Escaping (?+:'@), Binärdaten @n@
   ├─ Segments    deklarative Definitionen nur der benötigten Segmente
   ├─ Envelope    Nachrichtenhülle HNHBK/HNVSK/HNVSD/HNSHK/HNSHA/HNHBS, Nachrichtennummer, Länge
   ├─ Transport   Req: HTTPS-POST, Base64, Timeouts, keine PIN im Log
   ├─ Dialog      Ablauf als reine Daten: init → Aufträge → end; Dialog-ID, Aufsetzpunkte
   ├─ Params      BPD/UPD lesen: HITANS, HIVPPS, HICAZS, HISPAS, HIPINS
   ├─ TAN         HKTAN v6 (v7 optional): Prozess 4, Statusabfrage, Challenge an Callback
   ├─ VoP         HKVPP → HIVPP auswerten → HKVPA; Abweichung als eigenes Ergebnis
   ├─ Sync        HKSAL/HKCAZ, HISAL/HICAZ, Aufsetzpunkte, TAN-Weiterleitung
   ├─ Statements  HKKAU/HKEKA → HIKAU/HIEKA, PDF-Daten, Aufsetzpunkte
   ├─ Depots      HKWPD → HIWPD, MT535-Binärdaten → Positionen
   ├─ Transfers   HKVPP → HKCCS/HKIPZ → HKVPA, VoP- und TAN-Weiterleitung
   ├─ Sepa        pain.001 erzeugen (Version aus HISPAS), auch für Echtzeit
   └─ Camt        camt.052/053 → LedgerImport-Payload
```

Grundsätze:

- **Reine Funktionen, wo es geht.** `Wire`, `Envelope`, `Params`, `Camt` und
  `Sepa` haben keine Seiteneffekte und werden gegen Fixtures getestet. Nur
  `Transport` geht ins Netz, austauschbar über `impl()` wie bei
  `HanseaticClient`.
- **Kein eigener Prozess pro Dialog.** Der Dialog läuft im aufrufenden Prozess,
  wie heute die Bridge im Task der LiveView. `on_challenge` blockiert wie
  bisher, bis PIN oder TAN da sind.
- **Gleiches Challenge-Format.** Die Challenge-Maps (`type`, `method`, `text`,
  `image_base64`, …) bleiben. Neu ist der Typ `vop` mit dem Namen, den die Bank
  für die IBAN kennt, und der Entscheidung Freigeben/Abbrechen.

M1 liegt als eigene OTP-App `apps/fints` unter dem Namespace `FinTS`
(`FinTS.Wire`, `FinTS.Envelope`, `FinTS.Segments`). Die Fassade
`Finance.Banking.FinTSClient` folgt mit der Anbindung an `finance`.

M0 liegt als anonymisierte Fixtures unter `apps/fints/test/fixtures/`
(comdirect und DKB, 17.–20.11.2026) und als Segmentliste in
`docs/fints_segments.md`. Die Anonymisierung ist längenerhaltend, damit
`HNHBK.message_size` und alle `@n@`-Binärfelder gültig bleiben; das Skript
liegt unter `apps/fints/scripts/fints_anonymize_logs.py`.

M2 wurde live geprüft:

```
mix fints.bpd --endpoint https://fints.comdirect.de/fints/ --bank-code 20041111 \
  --product-id <registrierte Produkt-ID>
```

liefert BPD-Version 57, `comdirect bank`, `HITANS v6` mit 901/902, VoP für
`HKCCS`/`HKIPZ`/`HKCCM` und `camt.052.001.02`. Der anonyme Dialog liefert
erwartungsgemäß noch keine Konten.

M3 bis M5 sind gegen die echten Fixtures getestet; Einrichtung und Sync laufen
live gegen comdirect. `Finance.Banking.FinTSClient` ist der einzige Weg für
`sync/3`, `transfer/4` und `setup_profile/3`.

Wichtigste Abweichungen aus den echten Logs:

- comdirect nutzt `HITANS v6` und damit `HKTAN`/`HITAN` v6; das
  Sicherheitsprofil ist `PIN:2`, die Sicherheitsfunktion `901` (zwei Schritte).
- Die BPD enthält `HIVPPS v1`, `HICAZS v1`, `HISPAS v1`, `HIIPZS v1` und
  `HIPINS v1`; VoP ist für `HKCCS`, `HKIPZ` und `HKCCM` freigeschaltet.
- `HKCAZ` v1 mit Kontonummer wird mit `3010`/`3905` abgelehnt; der native
  Client sendet die IBAN-Variante.
- In den AqBanking-Referenzlogs nutzt AqBanking für Überweisungen `HKCCM` v1;
  `HKCCS` und `HKIPZ` werden nativ umgesetzt und separat geprüft.
- Der VoP-Ablauf ist vollständig aufgezeichnet: `HKVPP` → `HIVPP` (`0025`) →
  `HKVPA` → `HKTAN`/`HITAN` → Ausführungsbestätigung.
- DKB bricht weiterhin mit `9078` (Produkt nicht registriert) ab.
- Der anonyme Dialog liefert `HIUPA`, aber noch keine `HIUPD`-Konten; die
  Konten kommen mit der Login-Antwort (UPD-Version 2). `Params.parse/2` kann
  beide Parameterstände zusammenführen.
- Die camt.052/053-Verarbeitung ist über Fixtures abgedeckt; der native Sync
  liefert die Rohdaten direkt an `LedgerImport`.

### Zustand

System-ID, BPD/UPD samt Versionen und das TAN-Verfahren liegen in der Tabelle
`fints_states` (bank_connection_id, system_id, user_id, customer_id, endpoint,
BPD/UPD, Versionen, tan_method). Die BPD wächst damit nicht im Metadatenfeld
von `bank_connections`; dort steht nur der Profilname.

Die PIN wird nie gespeichert, nur kurz im vorhandenen
`Finance.Banking.PinCache`.

## Meilensteine

Jeder Meilenstein war einzeln auslieferbar. Mit M7 ist der native Client der
einzige Weg; einen `engine`-Schalter gibt es nicht mehr.

| | Inhalt | Prüfung |
|---|---|---|
| **M0 Testdaten** | erledigt: Dialoge aus den AqHBCI-Logs gesammelt und anonymisiert; Segmentliste samt Versionen aus der comdirect-BPD | Fixtures in `apps/fints/test/fixtures` ohne echte Kontodaten; `docs/fints_segments.md` |
| **M1 Format** | erledigt: `Wire`, `Envelope`, `Segments` | byte-identische Fixture-Rundläufe und Property-Tests für das Escaping |
| **M2 BPD anonym** | umgesetzt: `Params`, `Dialog`, `Transport` | Live-Abruf gegen comdirect erfolgreich; BPD enthält `HIVPPS v1` und `HITANS v6` |
| **M3 Anmeldung und TAN** | umgesetzt: PIN-Login, `HKSYN` für die System-ID, `HKTAN v6` (Prozess 4/2/S), `setup_profile/3`, `fints_states` | Code gegen die echten Login-/Setup-Fixtures geprüft; Live-Test mit PIN/mobileTAN und photoTAN (902) offen |
| **M4 Abruf** | umgesetzt: `HKSAL`/`HKCAZ`, `Camt`, `sync/3` | `Camt` gegen synthetische camt.052.001.02/.08 getestet; Live-Abruf gegen comdirect erfolgreich |
| **M5 Überweisung** | umgesetzt: `Sepa` (pain.001.003.03/.001.09), `HKCCS`/`HKIPZ`, VoP mit `vop`-Challenge, `transfer/4`, VoP-Dialog in der UI | Code gegen die echten VoP-Fixtures geprüft; Live-Test mit kleinen Beträgen auf eigene Konten (normal, Echtzeit, falscher Name) offen |
| **M6 DKB** | DKB-Eigenheiten, sobald die Product-ID akzeptiert wird (heute 9078) | Abruf und Überweisung wie M4/M5 |
| **M7 Aufräumen** | erledigt: C-Helper, `AqBankingBridge`, `AqBanking`, Python-Sidecar und libaqbanking entfernt; Statements nativ über `HKKAU`/`HKEKA` | Image ohne libaqbanking/Python, Tests grün |

## Tests

- Unit-Tests auf Fixtures für `Wire`, `Envelope`, `Params`, `Camt`, `Sepa`
  (pain.001 gegen XSD).
- Ganze Dialoge über einen `Transport`-Stub mit aufgezeichneten Antworten in
  Reihenfolge.
- Fehlerfälle als Fixtures: 9076 (Namensabgleich), 9078 (Produkt nicht
  registriert), 3010/3905 (HKCAZ), 0030/3076/3920 (TAN-Status), 9955
  (unzulässiges TAN-Verfahren), 3050 (UPD/BPD veraltet).
- Gegen die echte Bank nur manuell und gezielt in M2–M6.

Hinweis zu Testdaten: AqHBCI maskiert PIN und TAN in seinen Logs
(`******` / `******:******`), die Logs enthalten aber Kontonummern, Namen und
Umsätze. Die Fixtures wurden mit `apps/fints/scripts/fints_anonymize_logs.py`
längenerhaltend anonymisiert. Neue Logs nie ungeprüft einchecken.

## Risiken

| Risiko | Gegenmaßnahme |
|---|---|
| Bank-Eigenheiten (z. B. comdirect lehnt HKTAN im anonymen Dialog ab) | aufgezeichnete Referenzlogs; Live-Tests; Segmentversionen aus den BPD |
| Sicherheit (PIN, TLS) | PIN nur im Speicher und PinCache; `Transport` loggt keine Nachrichten mit HNSHA; TLS-Prüfung von Req nicht abschalten |
| Doppelte Überweisung durch Wiederholungen | keine automatischen Wiederholungen bei Überweisungen; `claim_draft` bleibt die Sperre |
| Tests mit echtem Geld | kleine Beträge, eigene Konten, jeder Test einzeln freigegeben |
| neue Pflichten (wie VoP) | neue Segmente deklarativ in `Segments`; Banken kündigen sie in der BPD an |

## Aufwand

Grob geschätzt: M0–M2 etwa eine Woche, M3–M4 ein bis zwei Wochen, M5 eine
Woche. Der Großteil steckt in TAN-Ablauf, Aufsetzpunkten und Bank-Eigenheiten,
nicht im Nachrichtenformat.

## Offene Fragen

1. Zustand: entschieden für die eigene Tabelle `fints_states` (umgesetzt).
2. Reihenfolge: erst Abruf (M4), dann Überweisungen, oder umgekehrt, weil
   Echtzeit fehlt?
3. Abweichender Empfängername: Freigabe in der UI erlauben („Risiko
   übernehmen“) oder immer ablehnen?
