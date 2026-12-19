# Banking & Importe

Die App hat mehrere unabhängige Wege, Kontodaten zu bekommen, und einen für
ausgehende Zahlungen:

| Weg | Richtung | Voraussetzung |
|---|---|---|
| **Enable Banking (PSD2)** | automatisch, integriert | Enable-Banking-App, Consent im Browser |
| **comdirect REST API** | nur Depotpositionen für comdirect | comdirect-API-Zugang (`client_id`/`client_secret`) |
| **Trade Republic (Web-Login)** | automatisch für Trade Republic | Telefonnummer + PIN, Push-Bestätigung |
| **Hanseatic Bank (Web-Login)** | automatisch für die Hanseatic Bank | 10-stellige Zugangsnummer + Passwort, Secure App/SMS |
| **FinTS/HBCI (nativ)** | automatisch/manuell in der App | FinTS-Produkt-ID, Bankzugang |
| **Dateiimport** | manuell | CSV (DKB/Hibiscus/MoneyMoney), MoneyMoney-plist, QIF, OFX/QFX, MT940, camt |
| **Zahlungsverkehr (PSD2 PIS)** | ausgehend, mit Bankfreigabe | Enable-Banking-PIS-Freischaltung |

Für die vollständige Konfiguration (App-Registrierung, Zertifikate,
Bankparameter, TAN-Verfahren, Checklisten) siehe
[bankzugaenge-konfiguration.md](bankzugaenge-konfiguration.md).
Dieses Dokument ist der technische Runbook, die verlinkte Datei die Anleitung.

---

## 1. Enable Banking (PSD2)

> **Standardmäßig deaktiviert.** Ohne `PSD2_ENABLED=true` bietet die App PSD2
> weder im Einrichtungsassistenten an, noch führt sie geplante PSD2-Syncs oder
> PSD2-Zahlungen aus. Die Enable-Banking-Zugangsdaten können gesetzt bleiben;
> sie werden erst mit dem Schalter wirksam.

### Einrichtung

1. Enable-Banking-Konto anlegen: https://enablebanking.com/sign-in/
2. Application registrieren (Sandbox oder Produktion) und ein Zertifikat hochladen.
3. Redirect-URL eintragen:
   ```
   http://localhost:4000/banking/callback
   ```
4. Environment setzen:
   ```bash
   export ENABLE_BANKING_APP_ID="..."
   export ENABLE_BANKING_PRIVATE_KEY_PATH="$HOME/.config/enable-banking/private.key"
   export ENABLE_BANKING_REDIRECT_URL="http://localhost:4000/banking/callback"
   ```
5. Migrationen:
   ```bash
   mix ecto.migrate
   ```
6. Server starten und unter `/accounts` → „Bank verbinden“ den Assistenten öffnen.

### Sandbox-Smoke-Test

Ohne UI, mit lokalem Callback-Listener:

```bash
export BANKING_SCRIPT_REDIRECT_URL="http://localhost:4001/callback"
mix run scripts/enable_banking_smoke.exs
```

Die Redirect-URL muss bei Enable Banking registriert sein. DKB-Sandbox-Zugänge:
`aspsp1`/`aspsp1` (ein Konto) oder `aspsp4`/`aspsp4` (vier Konten).

### Betrieb

- `Finance.Banking.ScheduleSyncsWorker` läuft per Oban-Cron alle 12 Stunden.
- „Jetzt synchronisieren“ in der UI startet einen Job sofort.
- `Finance.Banking.ConsentWorker` erinnert täglich an ablaufende Einwilligungen.
- HTTP 429 führt zu einem Snooze von 15 Minuten statt zu einem verlorenen Versuch.
- FinTS-Verbindungen werden vom PSD2-Scheduler übersprungen.

### Kontoeinrichtung (`/accounts/connect`)

„Bank verbinden“ auf `/accounts` öffnet den Assistenten nach §8.2 der
MoneyMoney-Spezifikation. Vier Schritte:

1. **Bank identifizieren** — Bankleitzahl oder IBAN, alternativ die
   Dienstliste. Die IBAN wird formal geprüft (Mod-97), die BLZ daraus
   abgeleitet. Ein kleines Verzeichnis (`Finance.Banking.BankDirectory`) löst
   die Banknamen der hier angebundenen Institute auf; für alle anderen Banken
   wird der Name manuell erfasst.
2. **Verbindungsverfahren** — angeboten wird nur, was die App tatsächlich
   ausführt: Enable Banking (PSD2), Trade Republic, Hanseatic Bank,
   **FinTS/HBCI** und Offline-Konto. Die PSD2-Option erscheint, wenn die
   Bank in der ASPSP-Liste von Enable Banking vorkommt. FinTS erscheint für
   Banken mit FinTS-Server; Trade Republic und Hanseatic Bank haben keinen.
3. **Zugang** — PSD2 startet die Bankfreigabe im Browser; der Callback führt
   zurück in den Abschluss. Die Direktanbindungen nutzen den bestehenden
   Login-Dialog, das Offline-Konto wird direkt angelegt.
   FinTS zeigt vorhandene native Profile oder legt ein neues an: Profilname,
   Bankleitzahl, Anmeldename, optionale Kunden-ID und FinTS-URL. Der
   Elixir-Client synchronisiert die System-ID, wählt das TAN-Verfahren aus den
   BPD, ruft Konten, Salden und Umsätze ab und importiert sie. PIN, TAN und
   photoTAN laufen über den Dialog im Assistenten (photoTAN mit Bild).
4. **Abschluss** — zeigt die angelegten Konten und verlinkt Konten und Depots.

Die Profilanlage läuft vollständig im nativen Client
(`Finance.Banking.FinTSClient`). Voraussetzung ist eine registrierte
FinTS-Produkt-ID in `FINTS_PRODUCT_ID`. System-ID, BPD/UPD, Versionen und das gewählte
TAN-Verfahren liegen in `fints_states`; ein AqBanking-Profil wird nicht mehr
angelegt. Die TAN-Verfahrens-ID muss nicht eingegeben werden, der Client wählt
sie aus den BPD. Die comdirect-BLZ steht im Kundenbereich und ist im Formular
editierbar.

Abweichungen zur Vorlage: Chipkarte, Schlüsseldatei, photoTAN-Flicker,
Zertifikatsbestätigung und INI-Brief entfallen. Gültige TLS-Zertifikate
akzeptiert der Client automatisch, ungültige lehnt er ab. Alle von der Bank
gelieferten Konten werden importiert; eine Kontenauswahl gibt es nicht.

---

## 2. comdirect REST API (nur Depots)

Depotpositionen für comdirect laufen über die offizielle REST API. Konten,
Salden und Buchungen kommen über den nativen FinTS-Client (Kapitel 5); der
frühere Konten-Teil der REST API ist entfernt.

```bash
export COMDIRECT_CLIENT_ID="..."
export COMDIRECT_CLIENT_SECRET="..."
```

- **Depots:** `/depots` → „Comdirect synchronisieren“. Importiert die
  Depotpositionen und ersetzt sie bei jedem Lauf.

Zugangsnummer + PIN eingeben und die photoTAN freigeben.

| Daten | Endpunkt |
|---|---|
| Depots | `GET /api/brokerage/clients/user/v3/depots` |
| Positionen | `GET /api/brokerage/v3/depots/{depotId}/positions?with-attr=instrument` |

Idempotent: Depotpositionen werden bei jedem Lauf ersetzt.

---

## 3. Trade Republic (Web-Login)

Trade Republic hat keine FinTS-/HBCI-Schnittstelle. Der Sync bildet den
Web-Login nach und liest darüber Verrechnungskonto und Depot.

Konto und Depot werden getrennt synchronisiert, jeder Lauf mit eigenem Login:

- **Verrechnungskonto:** `/accounts` → „Jetzt synchronisieren“ an der
  Trade-Republic-Verbindung (beim ersten Mal „Trade Republic synchronisieren“
  oben im Abschnitt Bankverbindungen). Importiert Saldo und Buchungen.
- **Depot:** `/depots` → „Trade Republic synchronisieren“. Importiert nur die
  Depotpositionen.

In beiden Fällen Telefonnummer und PIN eingeben und den Login in der
Trade-Republic-App per Push bestätigen (bzw. den Authenticator-Code eingeben).
Die Ländervorwahl ist optional: Ohne Vorwahl wird eine deutsche Nummer
(`+49…`) angenommen.

| Daten | Quelle |
|---|---|
| Login | `POST /api/v2/auth/web/login` + Login-Prozess-Poll |
| Cash-Saldo | WebSocket `cash` |
| Depotpositionen | `accountPairs` + `compactPortfolio` (Fallback: `compactPortfolioByType`) + `instrument` + `ticker` |
| Umsätze | `timelineTransactions` + `timelineActivityLog` |

Die Schnittstelle ist inoffiziell und kann sich jederzeit ändern. Schlägt der
Login mit „Version der Web-App abgelehnt“ fehl, muss `TRADE_REPUBLIC_APP_VERSION` (bzw. `web_app_version` unter
`config :finance, :trade_republic`) angepasst werden.

## 4. FinTS/HBCI (nativ)

Einrichtung, Sync und Überweisungen laufen vollständig im nativen Elixir-Client
(`Finance.Banking.FinTSClient`). Voraussetzungen:

- FinTS-Produkt-ID: https://www.fints.org/de/hersteller/produktregistrierung
  (kostenlos, Bearbeitung ca. 10–15 Werktage), gesetzt als
  `FINTS_PRODUCT_ID`
- Bankzugang mit aktivem TAN-Verfahren:
  - DKB: DKB-App, chipTAN QR oder chipTAN manuell
  - comdirect: photoTAN; HBCI+photoTAN muss freigeschaltet sein

Die Einrichtung erfolgt unter `/accounts/connect` (FinTS → Neues Profil).
Der Client holt System-ID und BPD/UPD, wählt das TAN-Verfahren, liest Konten,
Salden und Umsätze und importiert sie. Der Zustand liegt in `fints_states`.

PDF-Kontoauszüge laufen ebenfalls nativ: `HKKAU` listet die Auszüge, `HKEKA`
lädt sie als PDF. Details zu Bankparametern, Umgebungsvariablen und
Troubleshooting: [bankzugaenge-konfiguration.md](bankzugaenge-konfiguration.md).

---

## 5. Dateiimport

Unter `/transactions/import` werden automatisch erkannt:

| Format | Erkennung |
|---|---|
| DKB-CSV | `Buchungsdatum;…` |
| Hibiscus-CSV | `Gegenkonto IBAN`, `Konto_AccountNo`, `Empfaenger_Konto` |
| MoneyMoney-CSV | `Datum;Wertstellung;Kategorie;Name;Verwendungszweck;…` |
| MoneyMoney-plist | `<?xml` + `<plist`, Endung `.plist` |
| QIF | `!Type:` / `.qif` |
| OFX/QFX | `<OFX>` / `OFXHEADER:` / `.ofx`, `.qfx` |
| MT940 | `:20:` / `.sta`, `.mt940`, `.940` |
| camt.052/.053 | `<Document>` + `camt.05` / `.xml` |

Unterstützt werden `;` und `,` als Trennzeichen, deutsche und englische
Datums-/Betragsformate sowie UTF-8 und Latin-1.

Der Zielkonto-Select ist optional; bei mehreren Konten pro Export sollte pro
Konto exportiert und das passende Zielkonto gewählt werden.

Kategorien aus Hibiscus/MoneyMoney-CSV werden übernommen: Die Kategorie wird
als Gruppe angelegt bzw. wiederverwendet (`category_source = "import"`), der
Klassifizierer läuft nur noch für Buchungen ohne Kategorie. MoneyMoney trennt
verschachtelte Kategorien mit `\`; das wird zu `" - "` normalisiert, damit
plist- und CSV-Export dieselbe Gruppe treffen.

### MoneyMoney-plist

`export … as "plist"` liefert Felder, die der CSV-Export fallen lässt: die
stabile Umsatz-ID, `booked`, Notiz, SEPA-Referenzen und die Kategorie. Die
Exportart wird am Inhalt erkannt, derselbe Upload akzeptiert alle vier:

```applescript
tell application "MoneyMoney"
    export transactions from account "Girokonto" as "plist"
    export accounts
    export portfolio as "plist"
    export categories
end tell
```

| Export | Inhalt |
|---|---|
| Umsätze | Buchungen inkl. `external_id` (`moneymoney:<id>`); ein Re-Import derselben Spanne wird übersprungen |
| Konten | Name, IBAN, BIC, Saldo + Saldodatum, Währung; Kontengruppen werden als Gruppenbaum nachgebaut (über `indentation`), Portfolio-Konten übersprungen |
| Depot | Depot je `accountName`, Holdings per ISIN (sonst Name) — Upsert, es wird nie gelöscht |
| Kategorien | nur Kategorien mit Budget werden übernommen; `amount` und `period` (`monthly`/`quarterly`/`yearly`) landen in `budget_amount` und `budget_interval` |

Der plist-Parser (`Finance.Plist`) ist ein eigener kleiner Tokenizer, weil
`:xmerl_scan.string/2` nur Latin-1-Bytes akzeptiert und UTF-8-Empfänger wie
„Bäcker“ zerstört.

### MoneyMoney-Datenbank

Unter `/transactions/import/moneymoney` kann eine Kopie der
MoneyMoney-SQLite-Datei (`MoneyMoney.sqlite`, `MoneyMoney-Backup.sqlite`)
hochgeladen werden. Die Datei wird ausschließlich lesend geöffnet; bei einer
verschlüsselten Datenbank wird das MoneyMoney-Datenbankpasswort abgefragt.

Übernommen werden Konten und Kontogruppen, Kategorien und Regeln, Umsätze
inklusive Splits, Depots und Wertpapiere sowie Empfänger. Salden kommen aus
`balance_chart`; fehlt dort ein Saldo, wird der Anfangssaldo plus Umsätze
verwendet. Nicht übernommen werden Budgets (MoneyMoney-`userdata`-BLOB),
Kontoauszug-PDFs, Zahlungen/Vorlagen sowie PINs und Bankzugangsdaten.

### Fremdwährungen

Beträge sind Werte aus Zahl und ISO-Währung (`Finance.Money`). Sie werden
**nicht** in eine Leitwährung umgerechnet: Salden, Summen und Diagramme werden
je Währung gebildet und nebeneinander ausgewiesen (`1.234,50 € + 50,00 USD`).
Die Umsatzliste zeigt Währungszeichen nur, wenn mehr als eine Währung im Spiel
ist; sonst bleibt die Angabe weg. Salden je Währung werden aus den Buchungen
abgeleitet (Kontosaldo in Kontowährung plus Fremdwährungsbuchungen); einen
separaten Saldo-Editor je Währung und getrennte Vormerk-Salden gibt es nicht.

Fremdwährungsbuchungen tragen neben dem gebuchten Betrag die Originalseite:
`original_amount`/`original_currency` (OCMT), `exchange_rate` (EXCH),
`charges`/`charges_currency` (CHGS), `compensation_amount` (COAM) und
`original_eur_amount` (OAMT). Der MT940-Import liest die Marker aus Feld 86
(`OCMT/USD54,06/`, `EXCH/1,0812/`, `OAMT+EUR…+`, `COAM+EUR…+`) und ergänzt den
Verwendungszweck um „Originalbetrag: 54,06 USD, Wechselkurs: 1,0812“. Der Kurs
dient nur der Anzeige, nie der Umrechnung. CSV-Import und -Export kennen die
Spalten `Originalbetrag`, `Originalbetrag Währung`, `Umrechnungskurs`,
`Gebühren` und `Gebühren Währung`.

Kategorien und Kategoriengruppen haben eine Währung; Budgets und
Kategorieberichte zählen nur Buchungen dieser Währung. Reports, Kontenbericht
und Liquidität haben einen Währungsfilter, der bei mehreren Währungen
erscheint. Wertpapierbestände bleiben in ihrer eigenen Währung, nur der
Depot-Gesamtwert wird nach EUR umgerechnet (§6.11.4).

---

## 6. Zahlungsverkehr (PSD2 PIS und FinTS)

Unter `/payments` lassen sich SEPA-Überweisungen anlegen. Der Ablauf ist
bewusst interaktiv, weil PSD2 das so vorschreibt:

1. Auftrag wird lokal mit `state` gespeichert (`payment_orders`).
2. `POST /payments` bei Enable Banking liefert `payment_id` und eine
   Autorisierungs-URL; der Nutzer wird dorthin umgeleitet.
3. Nach der Freigabe in der Banking-App kommt er über
   `/payments/callback?state=…` zurück; der Status wird per
   `GET /payments/{id}` gelesen.
4. `Finance.Payments.RefreshWorker` pollt offene Zahlungen alle 10 Minuten,
   bis `final_status` erreicht ist.

| Feld | Wert |
|---|---|
| Zahlungsarten | `SEPA` (Standard), `INST_SEPA` (Sofortüberweisung), `INTERNAL`/`INST_INTERNAL` (Umbuchung) |
| Auftraggeberkonto | Konto mit aktiver PSD2-Verbindung **und** IBAN |
| Status | wird 1:1 vom Anbieter übernommen (`RCVD`, `ACTC`, `ACSC`, `RJCT`, …) |
| Storno | `DELETE /payments/{id}` — die Bank entscheidet, ob es noch geht |

Wichtig: Ohne Freigabe in der Banking-App wird nichts ausgeführt. Ein
angelegter Auftrag ist keine Reservierung; der Betrag bleibt bis zur Freigabe
verfügbar.

### Ausgangskorb und Sammel-Senden

Überweisungen landen standardmäßig als Entwurf (`status: "draft"`) im
Ausgangskorb und können dort bearbeitet oder gelöscht werden. „Sofort zur
Bankfreigabe“ überspringt den Korb.

- Mehrere ausgewählte Entwürfe gehen als **ein** PSD2-Payment mit mehreren
  `credit_transfer_transaction`s an die Bank — eine einzige Freigabe.
- Voraussetzung: gleiches Auftraggeberkonto und gleiche Zahlungsart.
- Die Aufträge eines Sammelauftrags teilen `batch_id` und
  `provider_payment_id`; der Status wird auf alle übertragen, gepollt wird
  einmal pro Payment.

### Umbuchung zwischen eigenen Konten

„+ Umbuchung“ im Ausgangskorb legt eine Zahlung zwischen zwei eigenen Konten
an. Sie ist eine eigene Zahlungsart (`payment_type: "INTERNAL"` bzw.
`"INST_INTERNAL"` für Echtzeit, `target_account_id`) und keine Sonderform der
Überweisung — der Empfänger wird nicht getippt, sondern aus der Kontenliste
gewählt.

- Zielkonto: eigenes, offenes Konto mit IBAN, nicht das Auftraggeberkonto.
- Der **Inhabername** des Zielkontos muss in den Konto-Einstellungen gepflegt
  sein; er geht als Empfängername an die Bank.
- Ein Ausführungsdatum macht daraus eine Terminumbuchung.
- PSD2 sendet die Umbuchung als gewöhnliche SEPA-Überweisung
  (`payment_type: "SEPA"` beim Anbieter), die Instant-Variante als
  `payment_type: "INST_SEPA"`.
- FinTS sendet die Umbuchung als SEPA-Überweisung (`HKCCS`) an die Ziel-IBAN,
  die Instant-Variante als Echtzeitüberweisung (`HKIPZ`). Ob die Bank
  Echtzeit auf eigene Konten zulässt, entscheidet die Bank.
- Eigene Konten landen nicht in der Empfängerliste.

Der Status, der Ausgangskorb und der Abgleich mit dem Kontoauszug sind
identisch zu Überweisungen. Automatisch zugeordnete Soll-/Haben-Buchungen
werden nicht erzeugt; der Abgleich nutzt die Ziel-IBAN.

### FinTS

Konten, die über den nativen FinTS-Client synchronisiert wurden, senden ihre
Überweisungen über denselben Weg. Die Verbindung trägt `provider = "fints"`
und `metadata["profile"]`.

1. `Payments.send_orders_fints/3` ruft `Finance.Banking.transfer_fints/4` auf;
   der native Client öffnet eine Dialog-Session zur Bank.
2. Die Bank fordert eine TAN/PIN an; der Client liefert die Challenge als Map,
   `PaymentsLive` zeigt den Dialog und reicht die Antwort zurück.
3. Das Ergebnis wird am `PaymentOrder` gespeichert (`accepted`, `rejected`,
   `error`, …); die Bank-Referenz landet in `provider_payment_id` und `raw`.
4. Nach dem nächsten Kontoauszug matcht `FintsReconcileWorker` die Buchung
   über Betrag, Empfänger-IBAN und Zeitfenster und setzt den Auftrag auf
   `booked`.

Depots: `Finance.Banking.FinTSClient.sync_depots/3` ruft `HKWPD` ab, wenn die
Bank den Auftrag in `HIPINS` freigibt und ein Depotkonto in der UPD steht.
comdirect deaktiviert `HKWPD`; dort bleibt die REST API (Kapitel 2) die Quelle
für die Depotpositionen.

Einschränkungen:

- FinTS sendet **einzeln**; Sammel-Senden wird abgelehnt.
- Storno über den PSD2-Endpunkt gilt nicht für FinTS-Aufträge und wird in der
  UI ausgeblendet.
- Der Abgleich läuft ohne TAN, weil er nur bereits importierte Umsätze
  auswertet. Ein manueller FinTS-Sync mit SCA bleibt ein separater Vorgang.
- Echter Banklauf und Produkt-ID-Registrierung stehen noch aus.

### Vorlagen und Vorlagengruppen (`/payments/templates`)

Eine Vorlage enthält alles außer dem Auftraggeberkonto. „Verwenden“ öffnet
das Überweisungsformular vorausgefüllt (`/payments?template=ID`). Gruppen
sind reine Ordner; beim Löschen einer Gruppe bleiben die Vorlagen erhalten.

### Daueraufträge (`/payments/standing-orders`)

PSD2 (Enable Banking) kann Daueraufträge **weder abrufen noch anlegen**.
Daueraufträge werden deshalb lokal verwaltet:

- Rhythmus wöchentlich, monatlich, vierteljährlich oder jährlich, optional
  mit letzter Ausführung.
- `Finance.Payments.StandingOrderWorker` (täglich 06:00) legt fällige
  Aufträge als Entwurf in den Ausgangskorb. Verpasste Perioden werden
  übersprungen — pro Lauf entsteht höchstens ein Entwurf je Dauerauftrag.
- Alle Termine werden vom Anker-Datum (`anchor_on`) aus berechnet, damit
  Monatsenden nicht wandern (31.01. → 28.02. → 31.03.).
- Die Seite zeigt die geplanten Zahlungen der nächsten drei Monate.

### Lastschriften und Mandate (`/payments/direct-debits`, `/payments/mandates`)

PSD2 Payment Initiation kann **keine Lastschriften** einreichen. Der Einzug
läuft deshalb dateibasiert über SEPA pain.008:

- **Mandate** (`/payments/mandates`) verwalten Gläubiger-ID,
  Mandatsreferenz, Zahlungspflichtigen, IBAN, Mandatsdatum, Sequenz
  (FRST/RCUR/FNAL/OOFF) und Verfahren (CORE/B2B). Ein Mandat ist pro
  Gläubiger-ID und Referenz eindeutig.
- **Lastschriften** (`/payments/direct-debits`) entstehen als Entwurf aus
  einem Mandat. Die Mandatsdaten werden auf die Lastschrift kopiert, damit
  Export und Historie stabil bleiben, wenn das Mandat später geändert wird.
- **pain.008-Import**: eine pain.008-Datei legt Mandate an bzw. aktualisiert
  sie und übernimmt jeden Einzug als Entwurf. Das Auftraggeberkonto wird
  über die `CdtrAcct`-IBAN zugeordnet, sonst über das im Formular gewählte
  Konto. Bereits vorhandene Einzüge (Mandat, Fälligkeit, End-to-End-Referenz,
  Betrag) werden übersprungen.
- **pain.008-Export**: alle Entwürfe werden als pain.008.001.02
  heruntergeladen und auf `exported` gesetzt; exportierte Lastschriften sind
  unveränderlich. Die Datei wird anschließend bei der Bank eingereicht.

Ein FinTS-Schreibpfad (HKCDE/HKCDL inkl. TAN) ist weiterhin nicht
implementiert.

### Empfängerliste (`/payments/recipients`)

Empfänger (Name, IBAN, BIC; eindeutig pro IBAN) werden beim Senden und beim
Speichern von Vorlagen gemerkt und lassen sich pflegen. Im Namensfeld aller
Zahlungsformulare werden sie vorgeschlagen; die Auswahl füllt IBAN und BIC.

**Nicht über PSD2 abgedeckt:**

- **Lastschriften** — PSD2 Payment Initiation kennt nur Credit Transfers;
  Einzug und Mandatsverwaltung laufen über pain.008 (siehe oben).
- **Daueraufträge bei der Bank** — weder Abruf bestehender noch Anlage
  neuer Daueraufträge; siehe lokale Verwaltung oben.

Für den bankseitigen Einzug von Lastschriften und für Daueraufträge bei der
Bank bleibt der FinTS/HBCI-Weg (HKCDE/HKDSC), der TAN-behaftet und noch nicht
implementiert ist.

---

## 7. Kontoauszüge (Archiv und Abruf)

Unter `/statements` liegt das lokale PDF-Archiv: Auszüge lassen sich hochladen
oder über FinTS/HBCI direkt bei der Bank abrufen, als Thumbnails ansehen, in
der Vorschau öffnen, drucken, umbenennen, als gelesen markieren, sortieren und
löschen. Die Einstellungen pro Konto (aktiv, automatisch, Rhythmus, Stichtag,
Protokoll und „Jetzt abrufen“) stehen unter `/statements/einstellungen`.

**Speicherung (MoneyMoney §5.8).** Die PDFs liegen im Dateisystem, ein
Verzeichnis pro Bank unterhalb von `STATEMENTS_DIR`
(Standard `~/.finance/statements`, Struktur `<user_id>/<bank>/<datei>.pdf`).
Die Tabelle `statements` speichert nur Metadaten (`directory`, `filename`,
Nummer/Jahr, Zeitstempel, Identifier, Digest).

> **Backup:** Die nächtliche Sicherung (`Finance.Database.BackupWorker`)
> spiegelt das Verzeichnis nach `<Backup-Verzeichnis>/statements`. Neue PDFs
> werden kopiert, in der App gelöschte bleiben im Spiegel erhalten.
> `STATEMENTS_DIR` muss trotzdem auf ein gemountetes Volume zeigen, sonst ist
> das Archiv nach einem Container-Neubau weg.

**Abruf.** Der native Client (`FinTS.Statements`) listet die Auszüge mit
`HKKAU` und lädt sie mit `HKEKA` als PDF; die Elixir-Seite ist
`Finance.Statements.FinTS`. Login, System-ID, BPD/UPD und TAN-Verfahren kommen
aus `fints_states`. Der tägliche Oban-Job (`0 7 * * *`,
`Finance.Statements.ScheduleWorker`) startet fällige Abrufe.

- **Dubletten** werden über den SHA-256-Digest und die bankspezifischen
  Identifier erkannt (auch bei abweichenden Dateinamen).
- **Drei Zustände** bleiben getrennt: empfangen (`fetched_at`, Datei auf
  Platte), gelesen (`visited`, rein lokal) und Quittung (`receipt_required`,
  `receipt_code`, `receipt_sent_at`).
- **Zeitplan:** ein verpasster Tag wird am nächsten Start nachgeholt; liegen
  keine neuen Auszüge vor, wird täglich erneut versucht, bis ein Auszug
  eintrifft.
- **Automatik ohne Dialog:** automatische Läufe verwenden nur eine bereits
  gecachte PIN. Verlangt die Bank eine TAN/Freigabe, wird der Lauf mit einem
  Hinweis beendet und am Folgetag wiederholt; manuell lässt sich der Abruf
  jederzeit mit PIN/TAN-Dialog starten.
- **Nicht unterstützt:** Web-Scraping und PSD2 liefern in dieser App keine
  PDF-Auszüge; die Einstellungen zeigen für solche Konten den Grund an.
- **Quittung:** `HKEKP` ist noch nicht implementiert. Ein von der Bank
  verlangtes Receipt wird deshalb nur gespeichert und im Archiv als
  „Quittung offen“ angezeigt, nicht an die Bank gesendet.

---

## 8. Hanseatic Bank (Web-Login)

Die Hanseatic Bank hat keinen FinTS-/HBCI-Server. Der Sync bildet deshalb den
Login von `meine.hanseaticbank.de` nach und liest die Konten über dieselben
Endpunkte wie die Web-App.

Ablauf unter `/accounts` → „Hanseatic Bank synchronisieren“:

1. 10-stellige Zugangsnummer und Passwort eingeben.
2. Die Bank startet eine starke Kundenauthentifizierung. Bei der Secure App
   die Anmeldung in der App bestätigen und danach „Weiter“ klicken; bei
   SMS-/E-Mail-Code den Code eintragen.
3. Der Import legt Kreditkarten- und Tagesgeldkonten mit Saldo und Buchungen
   an. Erneute Läufe sind idempotent.

| Daten | Endpunkt |
|---|---|
| Login / SCA | `POST /token` (`grant_type=hbSCACustomPassword`) |
| SCA-Status (App) | `GET /openScaBroker/1.0/customer/{loginId}/status/{scaId}` |
| Konten | `POST /customerinfo/1.0/initCustomer` + `GET /customerinfo/1.0/customerData` |
| Umsätze | `GET /transaction/1.0/transactionsEnriched/{accountNumber}` |
| Kartenumsätze | `GET /account/1.0/transactions/{iban}` + `GET /account/1.0/balance/{iban}` |

Die Schnittstelle ist inoffiziell und kann sich jederzeit ändern. Zugangsdaten
werden nur für den laufenden Sync gehalten und nicht gespeichert;
Überweisungen werden nicht unterstützt. Schlägt der Login fehl, weil die Bank
ihre öffentlichen Client-Zugangsdaten rotiert hat, müssen
`HANSEATIC_BASIC_AUTH`, `HANSEATIC_CLIENT_ID` und `HANSEATIC_CLIENT_SECRET`
angepasst werden (siehe
[bankzugaenge-konfiguration.md](bankzugaenge-konfiguration.md)).

---

## Betrieb & Deployment

Reihenfolge beim Deployment:

1. Volume für die SQLite-Datei mounten, `DATABASE_PATH` darauf zeigen lassen
2. `bin/finance_web eval "Finance.Release.migrate()"` (inkl. `oban_jobs` und
   Banking-Felder)
3. Environment setzen (`ENABLE_BANKING_*`, `FINTS_PRODUCT_ID`, ggf.
   `TELEGRAM_*`)
4. Release starten
5. Oban-Cron prüfen (`ScheduleSyncsWorker`, `ConsentWorker`,
   `Payments.RefreshWorker`, `Payments.StandingOrderWorker`)

Der Docker-Build kompiliert keinen externen FinTS-Helper und installiert kein
Python mehr. Der native Client läuft im Release; System-ID, BPD/UPD und
TAN-Verfahren liegen in `fints_states` auf dem Daten-Volume. `FINTS_PRODUCT_ID`
muss beim Start gesetzt sein.

Ein Backup ist
`sqlite3 finance.db ".backup backup.db"` oder ein Dateikopie im Stillstand —
zusätzlich zur `.db` gehören `-wal` und `-shm` dazu. Die Anwendung erstellt
Sicherungen und führt Schema-Upgrades auf einer temporären Kopie aus; siehe
[database.md](database.md).

---

## Sicherheit

- Enable Banking speichert keine Bankzugangsdaten; die SCA läuft beim Anbieter/Bank.
- Hanseatic-Bank-Zugangsdaten existieren nur im laufenden Sync und werden nicht gespeichert.
- Die FinTS-PIN wird nur im Speicher gehalten (`Finance.Banking.PinCache`) und
  nicht dauerhaft gespeichert.
- Challenge-Bilder werden nur im Dialog angezeigt und nicht abgelegt.
- Der native FinTS-Client führt nur Abrufe und ausdrücklich gestartete
  Überweisungen aus.

---

## Bekannte Grenzen

- Zahlungsverkehr als SEPA-/Instant-Überweisung über PSD2 PIS. Lastschriften
  laufen über pain.008-Import/-Export statt über die Bank-API;
  Daueraufträge nur lokal, nicht bei der Bank (siehe Abschnitt 6).
- PSD2-PIS in Produktion setzt eine PISP-Zulassung beim Anbieter voraus; die
  Sandbox von Enable Banking ist offen.
- Kein SEPA-pain.001-Import (Zahlungsaufträge sind keine Umsätze). pain.008
  wird nur unter Zahlungen → Lastschriften importiert, nicht als Umsatzdatei.
- FinTS-Kreditkarten sind bankabhängig (Best-Effort).
- comdirect liefert Umsätze nur ca. 180 Tage zurück; Kreditkarten ohne eigene
  Umsätze.
- Die Hanseatic-Bank-Anbindung nutzt die inoffizielle Web-API; sie ist nicht
  gegen ein echtes Konto verifiziert und kann bei Änderungen der Bank ausfallen.
- Enable-Banking- und FinTS-Verbindungen wurden noch nicht gegen alle echten
  Banken verifiziert.
- Fremdwährungsüberweisungen (DTAZV, MoneyMoney §6.11.3) fehlen: der
  native FinTS-Client kann nur SEPA (`HKCCS`) und Echtzeit (`HKIPZ`), und ohne
  Bankinformations-Katalog (Zielländer, Währungen, kursabhängige Limits) wäre
  der Zahlungstyp nicht verifizierbar. SEPA bleibt auf EUR-Konten beschränkt.
- Wertpapierauszüge (MT535/571) werden nicht importiert; die Kursumrechnung
  nach EUR nutzt den aktuellen Kurs, nicht den Anschaffungskurs.

### SQLite-spezifisch

- **Suche faltet nur ASCII.** `LIKE` behandelt Groß-/Kleinschreibung nur für
  ASCII als gleich, `COLLATE NOCASE` ebenso. „überweisung" findet
  „Überweisung" nicht. Abhilfe wäre eine normalisierte Suchspalte, die beim
  Schreiben in Elixir befüllt wird.
- **Dezimalbeträge liegen als REAL.** SQLite kennt kein exaktes Dezimalformat.
  Einzelne Beträge bleiben durch das Kürzeste-Darstellung-Verfahren exakt;
  Summen werden deshalb in SQL auf zwei Nachkommastellen gerundet
  (`Finance.Transactions.money_sum/1`). Nachkommastellen werden beim Lesen
  normalisiert: aus `-12.50` wird `-12.5`.
- **Ein Schreiber.** SQLite serialisiert Schreibzugriffe. Für einen Haushalt
  reicht das; mehrere Web-Replicas auf derselben Datei gehen nicht.
