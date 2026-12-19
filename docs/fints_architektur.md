# Architektur der FinTS-Library (`apps/fints`)

Stand: 2026-12-19, Commit 1c69343. Grundlage ist der Code in `apps/fints/lib`, etwa 5.900 Zeilen in 16 Modulen, dazu 15 Testdateien und aufgezeichnete Fixtures.

## 1. Überblick: Schichten

```mermaid
flowchart TB
    subgraph APP["Host-App (apps/finance) – nicht Teil der Library"]
        FC["Finance.Banking.FintsClient<br/>Zustand, PIN-Cache, Product-ID"]
        CD["Finance.Depots.ComdirectClient"]
        DIR["Finance.Banking.FintsDirectory<br/>BLZ → FinTS-URL (banks.data)"]
    end

    subgraph L4["Geschäftsvorfälle (fachliche API)"]
        SYNC["FinTS.Sync<br/>HKSAL + Umsätze"]
        TX["FinTS.Transactions<br/>HKCAZ / HKKAZ, Paging, Zeitfenster"]
        ST["FinTS.Statements<br/>HKKAU / HKEKA (Kontoauszüge)"]
        DEP["FinTS.Depots<br/>HKWPD (MT535)"]
        TRF["FinTS.Transfers<br/>HKVPP → HKCCS/HKIPZ → HKVPA"]
    end

    subgraph L3["Dialog & Bankparameter"]
        DLG["FinTS.Dialog<br/>open / request / submit_tan / close<br/>HKIDN, HKVVB, HKSYN, HKTAN, HKEND"]
        PAR["FinTS.Params<br/>BPD/UPD: TAN-Verfahren, Versionen,<br/>Formate, Konten, Limits"]
    end

    subgraph L2["Nachrichtenformat"]
        ENV["FinTS.Envelope<br/>HNHBK/HNVSK/HNVSD/HNSHK/HNSHA/HNHBS"]
        SEG["FinTS.Segments<br/>deklarative Segmentdefinitionen<br/>definition(type, version)"]
        WIRE["FinTS.Wire<br/>Tokenizer, Escaping, Binärdaten"]
    end

    subgraph PAY["Payload-Formate (rein funktional)"]
        CAMT["FinTS.Camt<br/>camt.052/053"]
        MT940["FinTS.Mt940"]
        SEPA["FinTS.Sepa<br/>pain.001"]
        VOP["FinTS.VoP<br/>HIVPP / pain.002"]
    end

    subgraph L1["Transport"]
        TBEH["FinTS.Transport<br/>@callback post/3"]
        TREQ["FinTS.Transport.Req<br/>HTTPS, Base64, eigene CA-Zwischenzertifikate"]
        TSTUB["Stub / DisabledTransport (Tests)"]
    end

    FC --> SYNC & ST & DEP & TRF
    FC --> DLG
    CD --> DEP
    DIR -. "Endpoint + BLZ" .-> FC

    SYNC --> TX
    SYNC --> CAMT
    TX --> CAMT & MT940 & VOP
    TRF --> SEPA & VOP
    SYNC & TX & ST & DEP & TRF --> DLG
    SYNC & TX & ST & DEP & TRF --> PAR
    TX & ST --> SEG

    DLG --> ENV & PAR & SEG
    DLG --> TBEH
    PAR --> SEG & WIRE
    ENV --> SEG & WIRE
    SEG --> WIRE

    TBEH --> TREQ
    TBEH -.-> TSTUB
```

Die Library ist ein Protokoll-Client für **FinTS 3.0 PIN/TAN**. Sie hängt nur von `req` ab. Ecto, Phoenix und die Host-App kennt sie nicht.

## 2. Ablauf eines Abrufs

```mermaid
sequenceDiagram
    participant App as Host-App
    participant Sync as FinTS.Sync / Transactions
    participant Dlg as FinTS.Dialog
    participant Par as FinTS.Params
    participant Env as Envelope + Segments + Wire
    participant T as Transport
    participant Bank

    App->>Dlg: open(endpoint, bank, user_id, pin, system_id, params)
    Dlg->>Env: HKIDN + HKVVB (+ HKTAN 4)
    Env->>T: post(url, message)
    T->>Bank: HTTPS (Base64)
    Bank-->>T: BPD/UPD (+ HITAN)
    T-->>Dlg: Antwort
    Dlg->>Par: parse(segments)
    Dlg-->>App: {:ok, session} | {:tan, challenge, session}

    App->>Sync: fetch(session, on_challenge: fun)
    Sync->>Par: command_version("HKCAZ", [1]) / supports?/2
    Sync->>Dlg: request(session, [HKCAZ], tan: "HKCAZ")
    Dlg-->>Sync: {:tan, challenge, session}
    Sync->>App: on_challenge.(challenge)
    App-->>Sync: {:ok, tan}
    Sync->>Dlg: submit_tan(session, challenge, tan)
    Dlg-->>Sync: {:ok, segments, session}
    Sync->>Sync: Camt.parse / Mt940.parse, Touchdown-Paging
    Sync-->>App: Salden + Umsätze (Maps mit String-Keys)
    App->>Dlg: close(session)
```

## 3. Wo man die Library erweitert

```mermaid
flowchart LR
    A["Neue FinTS-Bank<br/>(PIN/TAN)"] -->|"meist nur Konfiguration:<br/>Endpoint, BLZ, Product-ID"| CFG[("Aufrufer-Optionen")]
    A -->|"BIC oder Bank-Eigenheit"| QUIRK["FinTS.Quirks<br/>(eine Datei)"]

    B["Neuer Geschäftsvorfall<br/>(z. B. Daueraufträge HKCDE)"] --> S1["Segments.definition/2<br/>neue Klauseln"]
    B -.->|"nur wenn ein Wert aus HI…S<br/>gebraucht wird"| S2["Params.apply_raw/2<br/>neue Klausel für HI…S"]
    B --> S3["neues Modul FinTS.Xyz<br/>nutzt Dialog.request_with_tan/4"]

    C["Neues Payload-Format<br/>(z. B. camt.054)"] --> P1["neues Parser-Modul<br/>+ Weiche in Transactions"]

    D["Neues Sicherheitsverfahren<br/>(HBCI-Chipkarte, RDH)"] --> X["nicht vorgesehen:<br/>Envelope und Dialog sind auf PIN/TAN festgelegt"]

    E["Bank ohne FinTS<br/>(Wise, Trade Republic, Hanseatic …)"] --> Y["gehört nicht in diese Library:<br/>liegt in apps/finance hinter<br/>Source / PaymentSource / BrokerageSource"]
```

## 4. Bewertung: Ist die Library leicht erweiterbar?

**Kurz gesagt:** Für weitere **FinTS-Banken** ist sie gut erweiterbar, weil das Protokoll das meiste selbst aushandelt. Für weitere **Geschäftsvorfälle** ist sie mit Aufwand erweiterbar, und das Muster dafür ist nirgends dokumentiert. Für **Banken ohne FinTS** ist diese Library der falsche Ort, und dafür gibt es noch keinen einheitlichen Erweiterungspunkt.

### 4.1 Was gut gelöst ist

| Punkt | Warum es für die Erweiterbarkeit hilft |
|---|---|
| Klare Schichten: Wire → Segments → Envelope → Dialog → Geschäftsvorfälle | Ein Beitrag zu einem neuen Geschäftsvorfall muss Wire und Envelope nicht anfassen. |
| Die Bankparameter steuern das Verhalten. `Params.command_version/3`, `supports?/2`, `statement_max_days/2` und die UPD-Prüfung lesen aus, was die Bank kann. | Eine neue Bank braucht meist keinen Code. Endpoint und BLZ genügen, und Versionen, TAN-Verfahren und Formate kommen aus der BPD. |
| Segmente sind deklarativ beschrieben (Felder mit Typen wie `:an`, `:dat`, `:jn`, `:bin`) | Eine neue Segmentversion ist eine Datenbeschreibung, kein neuer Encoder. |
| `FinTS.Transport` ist ein Behaviour, und als Transport geht auch eine Funktion | Ein Proxy, ein Logging-Transport oder ein Test-Stub lässt sich ohne Fork einbauen. |
| Die TAN-Abfrage läuft über den Callback `on_challenge` | Die Library ist nicht an eine UI gebunden. CLI, LiveView oder Bot funktionieren gleichermaßen. |
| Die Payload-Parser (Camt, Mt940, Sepa, VoP) sind reine Funktionen | Sie lassen sich isoliert testen und wiederverwenden. |
| Aufgezeichnete, anonymisierte Fixtures mit Round-Trip-Test (`FixturesTest`) | Beitragende können Regressionen ohne echtes Konto prüfen. |
| Keine Abhängigkeit zur Host-App | Die Library lässt sich mit wenig Aufwand herauslösen. |

### 4.2 Was Beitragende behindert

| # | Befund | Fundstelle | Folge für Beitragende |
|---|---|---|---|
| 1 | ✅ *Behoben: `Dialog.request_with_tan/4`* — **Die TAN-Schleife existierte viermal als Kopie** (`request/5` + `challenge_secret/2`) | `sync.ex:131`, `transactions.ex:365`, `statements.ex:238`, `depots.ex:172` | Jeder neue Geschäftsvorfall kopiert sie ein fünftes Mal. Eine Fehlerbehebung (z. B. bei decoupled TAN) muss an vier Stellen landen. |
| 2 | ✅ *Behoben: `Quirks.bic/2`, Option `:bics` überall* — **Die BIC-Tabelle war an drei Stellen fest eingetragen**, nur für comdirect und DKB | `transactions.ex:23`, `statements.ex:17`, `transfers.ex:14` | Neue Banken funktionieren nur, wenn der Aufrufer `:bics` übergibt. Sonst entsteht ein PR mit „meine Bank in alle drei Maps eintragen“. |
| 3 | ✅ *Teilweise behoben: `FinTS.Quirks`* — **Bank-Eigenheiten standen mitten im allgemeinen Code** (DKB-Steuerzeichen, HKSAL-Versionen, `9075` bei HKSYN, Verhalten bei Prozess S) | `dialog.ex:200`, `dialog.ex:324`, `dialog.ex:537`, `sync.ex:121` | Es gibt keinen vorgesehenen Ort für Quirks. Mit jeder weiteren Bank wird `Dialog` unübersichtlicher, und Seiteneffekte auf andere Banken lassen sich schwer abschätzen. |
| 4 | **Zentrale, geschlossene Funktionen:** `Segments.definition/2` und `Params.apply_raw/2` sind jeweils eine lange Klauselliste | `segments.ex:43–484`, `params.ex:166–317` | Das ist funktional in Ordnung, aber jeder Beitrag ändert dieselben Dateien, was Merge-Konflikte bringt. Erweitern ohne Fork, etwa ein eigenes Segment aus der eigenen App heraus, geht nicht. |
| 5 | ✅ *Behoben für Challenge, Transaction und Balance: Structs mit Decimal/Date; `FintsClient` übersetzt für die App zurück* — **Rückgabewerte waren lose Maps, teils mit String-Keys.** Das Challenge-Format ist laut Moduldoku „das Format, das die bestehende LiveView versteht“. | `dialog.ex:11`, `@type transaction` in `transactions.ex` / `camt.ex` | Die öffentliche API ist auf die eigene App zugeschnitten. Für Fremde ist schwer zu erkennen, welche Felder garantiert sind. Eine nachträgliche Änderung bricht Nutzer. |
| 6 | **Nur PIN/TAN.** Security function, `HNVSK`/`HNSHK` und Product-Defaults sind festgelegt. | `envelope.ex`, `dialog.ex` (`security_function: "901"`) | Für HBCI mit Chipkarte oder Schlüsseldatei gibt es keine Abstraktion. Das ist vertretbar, sollte in der README aber ausdrücklich als Grenze stehen. |
| 7 | ✅ *Teilweise behoben: `FinTS` listet die öffentliche API, Wire/Segments/Envelope sind `@moduledoc false`* — **Kein Entry-Point und keine öffentliche/interne Trennung.** `FinTS` ist nur Dokumentation. `Segments.decode_raw/1` und `Params.from_message/1` sind öffentlich, aber nicht als API gedacht. | `fints.ex` | Unklar, was stabil ist. Für SemVer müsste das vor einem Hex-Release entschieden werden. |

### 4.3 Hürden für die Veröffentlichung (keine Architekturfragen, aber Pflicht für Open Source)

- `mix.exs` nutzt Umbrella-Pfade (`build_path`, `deps_path`, `config_path`, `lockfile`). Für ein eigenständiges Repo und Hex fehlen `package`, `description`, `source_url` und `docs`.
- README, LICENSE und CONTRIBUTING fehlen. Die Moduldoku verweist auf interne Dokumente (`docs/fints_elixir.md`, `docs/fints_live_test.md`).
- Die Standardwerte `product_name: "finance"` und `"0.1"` sind keine registrierte Product-ID. Beitragende brauchen eine eigene Registrierung bei der Deutschen Kreditwirtschaft. Das muss dokumentiert werden, und es sollte kein Standardwert gesetzt sein.
- Die Fixtures stammen aus echten Produktivlogs. Sie sind anonymisiert, aber vor der Veröffentlichung sollten sie noch einmal geprüft werden. Wichtig ist auch, dass `apps/fints/scripts/fints_anonymize_logs.py` mitkommt, damit Beitragende eigene Banken aufzeichnen können.
- `mix fints.bpd` nimmt comdirect als Standard-Endpoint. Das ist harmlos, wirkt aber hausgemacht.

## 5. Empfehlung vor dem Open-Source-Release

> **Umgesetzt (2026-12-19):** Punkt 6 und die Hürden aus 4.3. `apps/fints/mix.exs` nutzt die Umbrella-Pfade nur, wenn es im Umbrella liegt, und baut sonst eigenständig (geprüft mit einer Kopie außerhalb des Umbrellas: Kompilieren ohne Warnungen, alle Tests grün, `mix hex.build` erfolgreich). Dazu Hex-Metadaten, ExDoc ohne Warnungen (interne Module ausgeblendet, öffentlicher Typ `FinTS.segment()`), README mit Grenzen, LICENSE (MIT), eigene `.gitignore`. Die Product-ID hat keinen Standardwert mehr (`:product_name` ist Pflicht), `mix fints.bpd` verlangt `--endpoint` und `--bank-code`. Die Anonymisierungs-Skripte liegen jetzt in `apps/fints/scripts`; `fints_anonymize_logs.py` anonymisiert auch eine einzelne Nachricht aus einer beliebigen AqBanking-Logdatei. Die Fixtures wurden erneut auf IBANs, Kontonummern und Namen durchsucht, ohne Fund. Offen für ein echtes Release: öffentliches Repository und dessen URL in `@source_url`, Veröffentlichung auf Hex.
>
> **Umgesetzt (2026-12-19):** Punkt 5 als `apps/fints/CONTRIBUTING.md` (englisch, für externe Beitragende). Der Leitfaden nutzt `FinTS.Statements` als durchgehendes Beispiel. Eine Korrektur gegenüber der Analyse: Ein neuer Geschäftsvorfall braucht meist **keine** Änderung an `Params`, weil `Params` alle `HI…S`-Versionen und die `HIPINS`-Jobs generisch erfasst und `Params.command_version/3` daraus die Version wählt. Eine `apply_raw/2`-Klausel ist nur nötig, wenn ein Parameterwert gebraucht wird (z. B. die maximale Anzahl Tage aus `HICAZS`). Offen für Punkt 6: `apps/fints/scripts/fints_anonymize_logs.py` wählt die Nachrichten über eine fest eingetragene Liste der eigenen Logdateien aus; für Fremde wäre eine Kommandozeilen-Auswahl einfacher.
>
> **Umgesetzt (2026-12-19):** Punkt 4 für `FinTS.Challenge`, `FinTS.Transaction` und `FinTS.Balance` (Beträge als `Decimal`, Daten als `Date`, Status als `:booked`/`:pending`). `FinTS.Params` bleibt öffentlich, weil Aufrufer die Bankparameter speichern. Statements, Depots, Überweisungsergebnis und VoP liefern weiterhin typisierte Maps.
>
> **Umgesetzt (2026-12-19):** Punkte 1–3. Bei genauerem Hinsehen waren die meisten „DKB-/comdirect-Sonderfälle“ in `Dialog`, `Params` und `Segments` allgemeine Protokoll-Toleranzen (mehrere Segmentversionen, `HKTAN` bei der Initialisierung, Segmentname bei Prozess S), die für jede Bank gelten. Sie bleiben an ihrem fachlichen Ort. Nach `FinTS.Quirks` gewandert sind nur die wirklich bankgebundenen Teile: die BIC-Tabelle und die Bereinigung des DKB-Steuerzeichens.

In der Reihenfolge des Nutzens für Beitragende. Jeder Schritt ist für sich umsetzbar.

1. **TAN-Schleife zentralisieren:** Eine Funktion wie `FinTS.Dialog.run(session, segments, tan: type, on_challenge: fun)` ersetzt die vier Kopien. Ein neuer Geschäftsvorfall braucht dann nur noch Segment, Params-Eintrag und Parser.
2. **BIC-Tabelle entfernen:** Die BIC übergibt der Aufrufer, entweder über die Option `:bics` oder als Feld der Bankangabe neben BLZ und Endpoint. `FintsDirectory` liefert heute nur Name, BLZ, Ort und Server, aber keine BIC. Wenn ein Standard nötig ist, gehört er an genau eine Stelle.
3. **Ein `FinTS.Quirks`-Modul (oder Bank-Profile nach BLZ)** für Sonderfälle wie Steuerzeichen-Bereinigung, bevorzugte Versionen und HKSYN-Verhalten. Damit ist ein PR für eine neue Bank auf eine Datei beschränkt und leicht zu prüfen.
4. **Öffentliche Datentypen festlegen:** Structs wie `%FinTS.Challenge{}`, `%FinTS.Transaction{}`, `%FinTS.Balance{}` mit Typespecs, und alles andere mit `@moduledoc false` kennzeichnen. Das ist die Voraussetzung für stabile Versionen.
5. **Contributor-Leitfaden „Neuen Geschäftsvorfall hinzufügen“** mit den drei Stellen (Segments, Params, Modul) und einem Beispiel-Fixture. `FinTS.Statements` eignet sich gut als Vorlage.
6. **Paket-Hygiene:** eigenständige `mix.exs`, README mit Grenzen (nur PIN/TAN, Product-ID nötig), LICENSE, ExDoc.

**Zu Banken ohne FinTS:** Wenn „weitere Bankzugänge“ auch Anbieter wie Wise, Trade Republic oder Hanseatic meint, gehört das nicht in `fints`. Heute liegen sie in `apps/finance` hinter drei verschiedenen Behaviours: `Banking.Source` (auf PSD2 zugeschnitten), `Banking.PaymentSource` und `Depots.BrokerageSource`. Ein einheitliches Connector-Behaviour, etwa mit `capabilities/0`, `fetch_accounts`, `fetch_transactions` und `fetch_holdings`, wäre dafür der eigentliche Erweiterungspunkt. Das ist eine eigene, größere Entscheidung.
