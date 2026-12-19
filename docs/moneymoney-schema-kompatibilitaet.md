# MoneyMoney-Datenbankschema: Kompatibilitätsprüfung

Stand: 30.11.2026

Verglichen wurden:

- **App:** Ecto-Migrationen unter `apps/finance/priv/repo/migrations`, geprüft gegen
  `finance_test.db` mit dem letzten Stand `20261122120000`.
- **MoneyMoney:** `../../rea/moneymoney/schema.sql`, Schema-Version 220
  (23 Tabellen inklusive vier FTS4-Tabellen).

## Kurzfazit

Das App-Schema ist **nicht direkt kompatibel** zu MoneyMoney. Es ist am
MoneyMoney-Domänenmodell orientiert, aber bewusst anders normalisiert und
mandantenfähig. Eine gemeinsame SQLite-Datei für beide Anwendungen ist mit dem
aktuellen Schema nicht möglich.

Die drei harten Blocker:

1. **Mehrbenutzer vs. Einbenutzer.** Fast alle App-Tabellen haben ein
   verpflichtendes `user_id`; MoneyMoney kennt keinen Benutzer.
2. **Schlüssel und Typen.** MoneyMoney nutzt `rowid`/`*_key`, `REAL`-Beträge,
   `INTEGER`-Zeitstempel und `BLOB`-Serialisierungen. Die App nutzt
   `id`/`*_id`, `DECIMAL`, ISO-Textdaten und JSON.
3. **Unterschiedliches Modell.** MoneyMoney hat eine flache
   `categories`-/`payments`-Tabelle, Portfolio-Konten und `securities`; die App
   hat `transaction_groups` + `category_groups`, getrennte Zahlungsmodelle und
   `depots` + `holdings`.

**Empfehlung:** Nicht das App-Schema an MoneyMoney angleichen, sondern einen
**read-only Import** aus einer MoneyMoney-Datenbank bauen. Die App bleibt
mehrbenutzerfähig; die MoneyMoney-Datei wird nie beschrieben. Dafür sind nur
stabile External-IDs (oder eine Mapping-Tabelle) und einige `raw`-Spalten
nötig.

## Was bereits passt

Die App ist keine fremde Datenstruktur; viele Konzepte sind bereits übernommen:

- Konten mit `owner`, `overdraft_limit`, `closed`, `icon`, `sort`,
  `perspective`, Kontogruppen.
- Kategorien als `transaction_groups` mit Budget, Farbe, `apply_to_account`,
  Sichtbarkeit und `category_groups` als Baum.
- Splits mit exakt derselben Semantik wie MoneyMoney:
  `splitted = 0|1|2`, `split_key` zeigt auf den Elternumsatz.
- Kontoauszüge mit Archivfeldern (`directory`, `filename`, `digest`,
  `order_id`, `user_order`, `statement_number`, `statement_year`).
- Wertpapiere mit `wkn`, `market`, `nominal`, `purchase_date`,
  `fx_rate_eur`.
- Regeln in MoneyMoney-Syntax (`rules.expression`).
- Bestehender plist-Import (`Finance.MoneyMoney`) inklusive
  `moneymoney:<id>`-External-IDs und Kategorie-Mapping.

Der Gap ist daher überwiegend **Schema- und Formatkompatibilität**, nicht das
Domänenmodell.

## Tabellen-Zuordnung

| MoneyMoney | App | Bewertung | Aufgabe |
|---|---|---|---|
| `banks` | `bank_connections`, `fints_states` | teilweise | Bank/FinTS-Zustand mappen; Zugangsdaten nicht importieren |
| `pins` | – (`Finance.Banking.PinCache`) | nicht kompatibel | nicht importieren; erneute PIN-Eingabe |
| `certificates` | – | nicht kompatibel | nicht importieren (TLS-Pinning) |
| `accounts` | `accounts`, `depots` | teilweise | Portfolio-Konten zu Depots; fehlende Konto-Stammdaten ergänzen |
| `account_groups` | `account_groups` | fast vollständig | `group_key` → `parent_id`, `user_id` ergänzen |
| `recipients` | `recipients` | teilweise | `owner`, `account`, `subaccount`, `bankcode`, `type` fehlen |
| `categories` | `transaction_groups`, `rules`, `category_groups` | teilweise | Baum + Regeln + Budgets mappen; Budget steckt vermutlich im `userdata`-BLOB |
| `category_groups` | `category_groups` | teilweise | `perspective`, `sort`, `expanded` fehlen |
| `transactions` | `transactions` | teilweise | viele Umbenennungen/Typkonvertierungen; Rest in `raw` |
| `transactions_fts` | – (LIKE-Suche) | nicht kompatibel | nicht importieren; Suche neu aufbauen |
| `statements` | `statements` | teilweise | `deleted`, `identifier`-BLOB, `created_tsp` fehlen/abweichend |
| `statements_fts` | – | nicht kompatibel | nicht importieren |
| `securities` | `depots`, `holdings` | teilweise | Portfolio-Konto → Depot; Multi-Währungs-Gap |
| `securities_fts` | – | nicht kompatibel | nicht importieren |
| `payments` | `payment_orders`, `payment_templates`, `standing_orders` | teilweise | `data`-BLOB muss decodiert werden; gesendete Zahlungen nicht als neue Aufträge importieren |
| `payments_fts` | – | nicht kompatibel | nicht importieren |
| `template_groups` | `payment_template_groups` | teilweise | Name vermutlich im `data`-BLOB |
| `balances` | `account_balances`, `balance_calibrations` | teilweise | Anfangssalden je Währung abbilden |
| `balance_chart` | – (berechnet) | nicht kompatibel | nicht importieren; neu berechnen |
| `pie_chart` | – (berechnet) | nicht kompatibel | nicht importieren; neu berechnen |
| `portfolio_chart` | `depot_value_snapshots` | teilweise | MoneyMoney ist wertpapiergenau, App depotgenau |
| `notifications` | `sent_notifications` | anderes Konzept | ignorieren |
| `config` | App-Einstellungen/ENV | anderes Konzept | ignorieren |
| `PRAGMA user_version = 220` | `schema_migrations` | nicht kompatibel | niemals `Finance.Repo` auf eine MoneyMoney-Datei zeigen lassen |

## Spalten-Mapping der Kerntabellen

### Konten (`accounts`)

| MoneyMoney | App | Aktion |
|---|---|---|
| `rowid` | `id` | Mapping-Tabelle |
| `bank_key` | `bank_connection_id` | Bank mappen; optional |
| `account` | – | `account_number` ergänzen oder in `raw` |
| `subaccount` | – | `subaccount` ergänzen oder in `raw` |
| `bankcode` | `bank` (Name!) | `bank_code` ergänzen; `bank` ist bei der App ein Freitextname |
| `portfolio` | `depots` | Portfolio-Konto als Depot importieren, nicht als Cash-Konto |
| `iban` | `iban` | direkt |
| `bic` | – | `bic` ergänzen oder `raw` |
| `currency` | `currency` | direkt |
| `name` | `name` | direkt |
| `owner` | `owner` | direkt |
| `kind`, `type` | `type` | Enum auf die deutschen App-Typen mappen |
| `sort`, `icon`, `perspective` | `sort`, `icon`, `perspective` | direkt |
| `group_key` | `account_group_id` | Mapping |
| `balances` (BLOB) | `balance`, `account_balances` | BLOB decodieren; je Währung eine `account_balances`-Zeile |
| `pending_balances` (BLOB) | `available_balance`, `account_balances` | BLOB decodieren |
| `overdraft_limit` | `overdraft_limit` | direkt |
| `available_funds` | `available_balance` | direkt (Hauptwährung) |
| `initial_balance` | `balance_calibrations` | Kalibrierung anlegen oder `initial_balance` ergänzen |
| `recipient_key` | – | Empfänger mappen oder `raw` |
| `cub`, `*_tsp`, `statements`, `refresh*`, `error` | – | Betriebsdaten; in `raw` oder ignorieren |
| `cred`, `transientdata`, `web_ops`, `userdata` | – | **nicht importieren** (Zugangsdaten/Sitzungsdaten) |

**Wichtig:** Die App hat auf `accounts` keine `raw`-Spalte. Unbekannte
MoneyMoney-Felder gehen ohne Schemaänderung verloren. Für den Import entweder
`accounts.raw :map` ergänzen oder die oben genannten Spalten
(`account_number`, `subaccount`, `bank_code`, `bic`, `kind`,
`initial_balance`) einzeln aufnehmen.

### Umsätze (`transactions`)

| MoneyMoney | App | Aktion |
|---|---|---|
| `rowid` | `id` | Mapping-Tabelle |
| `local_account_key` | `account_id` | Konto-Mapping |
| `account`, `bankcode` | – | lokales Konto steckt bereits in `account_id`; in `raw` |
| `amount` | `amount` | `REAL` → `DECIMAL(15,2)`, kaufmännisch runden |
| `currency` | `currency` | direkt |
| `timestamp` | `booking_date` | Epoch → Datum (Zeitzone Europe/Berlin festlegen) |
| `value_timestamp` | `value_date` | dito |
| `pn` | – | `prima_nota` ergänzen oder `raw` |
| `eref` | `end_to_end_reference` | direkt |
| `mref` | `mandate_reference` | direkt |
| `kref` | `customer_reference` | semantisch prüfen; die App meint „Kundenreferenz“, MoneyMoney „Kreditorreferenz“ — sonst `raw` |
| `cred` | `creditor_id` | direkt |
| `dept` | – | `debtor_id` ergänzen oder `raw` |
| `rtcd` | – | `return_code` ergänzen oder `raw` |
| `rtrn` | – | `return_reason` ergänzen oder `raw` |
| `ocmt`, `ocmt_cur` | `original_amount`, `original_currency` | direkt |
| `chgs`, `chgs_cur` | `charges`, `charges_currency` | direkt |
| `coam`, `coam_cur` | `compensation_amount`, `compensation_currency` | direkt |
| `oamt`, `oamt_cur` | `original_eur_amount` | App hat keine Währung dazu; `oamt_cur` prüfen und ggf. `original_eur_currency` ergänzen |
| `exch` | `exchange_rate` | direkt |
| `abwe`, `abwa`, `seq` | – | `raw` |
| `comment` | `notes` | direkt |
| `attachment` | – | `attachment` ergänzen oder `raw` |
| `booked` | `status` | `true` → `BOOK`, `false` → `PDNG` |
| `nopretty` | – | `raw` |
| `unformatted_type` | `transaction_type` | direkt |
| `unformatted_name` | `raw` | Rohname; Fallback, wenn `name` leer ist |
| `unformatted_purpose` | `purpose` | direkt |
| `identifier` | `external_id` | `moneymoney:<id>` oder Mapping-Tabelle |
| `name` | `payer`/`payee` | aufbereiteter Name; Vorzeichen entscheidet |
| `a2` | – | Anzeigebetrag, wird abgeleitet |
| `visited` | – | `visited` ergänzen oder `raw` |
| `checkmark` | `checked` | direkt |
| `splitted` | `splitted` | Werte 0/1/2 identisch |
| `split_key` | `split_key` | identische Semantik; Eltern-`rowid` auf App-ID mappen |
| `reverse_key` | – | `reverse_key` ergänzen oder `raw`; `transaction_matches` ist **nicht** dasselbe |
| `category_key` | `group_id` | Kategorie-Mapping |
| `userdata` | `raw` | in `raw` ablegen |

Zusätzlich setzt der Import `user_id` (Zielbenutzer), `category_source` und
`raw`. Die App-Seite hat bereits `notes`, `tags`, `checked`, `splitted`,
`split_key`, `raw` und die SWIFT-Felder; die meisten MoneyMoney-Felder lassen
sich damit verlustarm abbilden. Verluste entstehen nur bei den in der Tabelle
mit „ergänzen“ markierten Feldern.

### Kategorien, Gruppen und Regeln

| MoneyMoney | App | Aktion |
|---|---|---|
| `categories.rowid` | `transaction_groups.id` | Mapping |
| `categories.name` | `transaction_groups.name` + `category_groups`-Pfad | `group_key` ist maßgeblich; `name` kann bereits ein Pfad sein |
| `categories.group_key` | `transaction_groups.category_group_id` | Mapping |
| `categories.color` | `transaction_groups.color` | direkt |
| `categories.currency` | `transaction_groups.currency` | direkt |
| `categories.apply_to_account` | `transaction_groups.apply_to_account_id` | Konto-Mapping |
| `categories.rules` | `rules.expression` | eine Regel je Kategorie anlegen; Syntax ist kompatibel |
| `categories.type`, `perspective`, `sort` | – | `raw` oder Spalten ergänzen |
| `categories.is_valid_sum` | – | wird in der App berechnet |
| `categories.userdata` | – | **kritisch:** Budgets liegen laut Spezifikation vermutlich hier; BLOB decodieren, sonst gehen Budgets verloren |
| `category_groups.rowid` | `category_groups.id` | Mapping |
| `category_groups.name`, `color`, `currency` | gleichnamig | direkt |
| `category_groups.group_key` | `parent_id` | Mapping |
| `category_groups.perspective`, `sort`, `expanded` | – | Spalten ergänzen oder `raw` |
| `category_groups.userdata` | – | `raw` |

**Budget-Warnung:** Die Tabellen `categories`/`category_groups` haben keine
Budgetspalten. Der plist-Export liefert `budget.amount` und `budget.period`;
der DB-Import muss `userdata` decodieren oder auf Budgets verzichten. Das ist
der größte inhaltliche Verlust bei einem reinen DB-Import.

### Kontoauszüge (`statements`)

| MoneyMoney | App | Aktion |
|---|---|---|
| `account_key` | `account_id` | Konto-Mapping |
| `name`, `directory`, `filename`, `digest` | gleichnamig | direkt |
| `created_tsp` | `inserted_at` | Epoch → UTC |
| `fetched_tsp` | `fetched_at` | Epoch → UTC |
| `orderid` | `order_id` | direkt |
| `userorder` | `user_order` | direkt |
| `imported`, `visited` | gleichnamig | direkt |
| `deleted` | – | `deleted_at` ergänzen oder löschen/überspringen |
| `number`, `year` | `statement_number`, `statement_year` | direkt |
| `identifier` (BLOB) | `identifiers` (JSON-Array) | BLOB decodieren |
| – | `user_id`, `content_type`, `byte_size`, `statement_date`, `bank`, `source` | beim Import setzen |
| – | `receipt_required`, `receipt_code`, `receipt_sent_at` | nur App-Felder |

Die PDFs selbst liegen bei MoneyMoney im Dateisystem (siehe
`SPECIFICATION.md` §5.8). Der DB-Import übernimmt nur Metadaten; die Dateien
müssen aus dem MoneyMoney-Ablageverzeichnis kopiert und über `directory`/
`filename` verknüpft werden.

### Wertpapiere (`securities` → `depots`/`holdings`)

| MoneyMoney | App | Aktion |
|---|---|---|
| `account_key` | `depot_id` | Portfolio-Konto → Depot |
| `ident` | `name` | direkt |
| `isin`, `wpn`, `symbol` | `isin`, `wkn`, `symbol` | direkt |
| `quantity`, `quantity_cur` | `quantity` | App hat nur eine `currency`; `quantity_cur` prüfen |
| `amount`, `amount_cur` | `nominal` | Nominalbetrag; Semantik verifizieren |
| `purchase`, `purchase_cur` | `purchase_price` | App hat nur eine `currency` |
| `price`, `price_cur` | `current_price` | dito |
| `exch` | `fx_rate_eur` | nur wenn EUR-Umrechnung; sonst `raw` |
| `trade_date`, `trade_tsp` | – | `raw` |
| `purchase_tsp` | `purchase_date` | Epoch → Datum |
| `market` | `market` | direkt |
| `comment` | – | `comment` ergänzen oder `raw` |
| `userdata` | – | `raw` |
| `visited`, `deleted` | – | `visited`/`deleted_at` ergänzen oder überspringen |
| `asset_class` | `type` | auf `Aktie`/`ETF`/`Fonds`/`Anleihe`/`Sonstiges` mappen |
| `ocmt`, `ocmt_cur` | – | `raw` |

**Multi-Währungs-Gap:** MoneyMoney führt getrennte Währungen für Stückzahl,
Nominal, Kaufpreis und Kurs. Die App hat pro Holding genau ein `currency`.
Für vollständige Kompatibilität wären `quantity_currency`,
`purchase_currency` und `price_currency` (oder ein `raw`-Feld) nötig.

### Zahlungen, Vorlagen, Daueraufträge

| MoneyMoney | App | Aktion |
|---|---|---|
| `payments.rowid` | `payment_orders`/`payment_templates`/`standing_orders` | Zielmodell anhand `type` + `scheduled_or_transmitted` wählen |
| `version`, `uuid`, `tombstone` | – | `source_uuid`/`source_version` ergänzen oder `raw` |
| `type` | `payment_type` | Enum mappen |
| `sender` | `account_id` | Konto-Mapping |
| `recipient` | Empfängerfelder | MoneyMoney-`recipients` hat keinen Primärschlüssel; Mapping nötig |
| `name` | `creditor_name` | direkt |
| `purpose` | `remittance` | direkt |
| `amount`, `currency` | gleichnamig | direkt |
| `category` | `group_id` (bei Vorlagen) | Kategorie-Mapping |
| `scheduled_or_transmitted` | `status`/`standing` | Semantik prüfen |
| `standing_order_end` | `end_on` | direkt |
| `transaction` | – | `raw` oder Verknüpfung |
| `template_group` | `group_id` | Mapping |
| `data` (BLOB) | `raw` | **Blocker:** enthält den Großteil der Zahlungsfelder; ohne Decodierung nur Name/Betrag/Zweck importierbar |

Gesendete Zahlungen sollten **nicht** als neue Aufträge in den Ausgangskorb
importiert werden. Für den Import sind nur Vorlagen und Daueraufträge sinnvoll,
und auch die erst nach Decodierung des `data`-BLOBs.

### Banken, PINs, Zertifikate

| MoneyMoney | App | Aktion |
|---|---|---|
| `banks.country`, `bankcode`, `name`, `server` | `bank_connections.aspsp_country`, `institution_id`, `aspsp_name`, `metadata` | mappen |
| `banks.protocol` | `bank_connections.provider` | mappen |
| `banks.tanmethod`, `tanmethods` | `fints_states.tan_method`, `metadata` | mappen |
| `banks.systemid`, `customer`, `username` | `fints_states.system_id`, `customer_id`, `user_id` | mappen; Namenskollision beachten |
| `banks.bpd`, `upd` | `fints_states.bpd`, `upd` | BLOBs als FinTS-Cache übernehmen, wenn kompatibel |
| `banks.credential`, `pubkey`, `privkey`, `local_storage`, `userdata` | – | **nicht importieren** (Secrets) |
| `pins.pin` | `PinCache` | **nicht importieren**; erneute PIN-Eingabe |
| `certificates` | – | **nicht importieren** (TLS-Pinning) |

### Salden und Diagramme

| MoneyMoney | App | Aktion |
|---|---|---|
| `balances` | `account_balances`, `balance_calibrations` | Anfangssaldo je Währung/Zeitpunkt übernehmen |
| `balance_chart` | – (aus Konten/Umsätzen berechnet) | nicht importieren |
| `pie_chart` | – (aus Umsätzen/Kategorien berechnet) | nicht importieren |
| `portfolio_chart` | `depot_value_snapshots` | nur aggregiert möglich; sonst neu berechnen |
| `notifications` | `sent_notifications` | anderes Konzept; ignorieren |
| `config` | App-Einstellungen/ENV | nicht portabel; ignorieren |

## Harte Inkompatibilitäten

1. **Mehrbenutzerfähigkeit.** `accounts`, `transactions`,
   `transaction_groups`, `category_groups`, `statements`, `recipients`,
   `payment_*`, `standing_orders` usw. verlangen `user_id`. MoneyMoney hat
   kein Benutzerkonzept. Ein Import muss einen Zielbenutzer wählen; eine
   gemeinsame Datei müsste entweder alle Zeilen einem Benutzer zuordnen oder
   `user_id` nullable machen. Beides ist keine echte Kompatibilität.
2. **Schlüssel.** MoneyMoney nutzt Rowids ohne `AUTOINCREMENT`; Rowids können
   nach Löschungen wiederverwendet werden. Die App nutzt `AUTOINCREMENT`.
   Ohne Mapping-Tabelle sind Re-Importe und Referenzen (`category_key`,
   `split_key`, `reverse_key`, `account_key`) nicht stabil.
3. **Zeitstempel.** MoneyMoney speichert `INTEGER` (Unix-Zeit vermutet), die
   App `TEXT`-Daten (`booking_date`, `value_date`) und UTC-Timestamps. Die
   Zeitzone (Europe/Berlin vs. UTC) muss festgelegt und getestet werden.
4. **Beträge.** MoneyMoney `REAL`, App `DECIMAL`. Binärfloats dürfen nicht
   ungeprüft übernommen werden; auf zwei Nachkommastellen runden und
   Summenvergleiche durchführen.
5. **BLOBs.** `balances`, `pending_balances`, `bpd`, `upd`, `userdata`,
   `data`, `identifier` sind BLOBs. Das Format ist laut Spezifikation nicht
   vollständig verifiziert; vermutlich binäre plists/NSKeyedArchiver. Die App
   kann derzeit nur **XML**-plists (`Finance.Plist`). Für den DB-Import wird
   ein Binary-Plist-Decoder oder ein dokumentierter Fallback benötigt.
6. **Kategorien/Budgets.** Budgets sind in MoneyMoney nicht als Spalten
   modelliert; sie stecken vermutlich in `categories.userdata`. Ohne
   BLOB-Decodierung gehen sie verloren.
7. **Portfolio-Modell.** MoneyMoney führt Depots als Konten (`portfolio = 1`)
   und Wertpapiere in `securities`. Die App trennt `depots` und `holdings`.
   Das ist mappbar, aber nicht 1:1.
8. **Zahlungsmodell.** MoneyMoney hat eine einheitliche `payments`-Tabelle mit
   einem großen `data`-BLOB; die App hat getrennte Tabellen. Ohne Decodierung
   des BLOBs ist nur ein Bruchteil der Zahlungsdaten verfügbar.
9. **Sicherheit.** PINs, Bank-Credentials, Public/Private Keys,
   Zertifikats-Pinning und Local Storage dürfen nicht importiert werden. Die
   App speichert PINs bewusst nur im Speicher (`PinCache`) und fragt erneut.
10. **FTS/Collation.** MoneyMoney benötigt `COLLATE LOCALIZED` und FTS4 mit
    eigenem Tokenizer sowie `fts_expand`/`fts_collapse`. Die App nutzt
    `LIKE`. Für einen reinen Leseimport können die FTS-Tabellen ignoriert
    werden; für eine direkte gemeinsame Nutzung wären eigene SQLite-
    Erweiterungen nötig.
11. **Abgeleitete Tabellen.** `balance_chart`, `pie_chart`, `portfolio_chart`
    und die FTS-Tabellen werden von MoneyMoney-Triggern gepflegt. Die App
    berechnet Reports on the fly. Bei gemeinsamer Nutzung müssten die Trigger
    nachgebaut oder die Tabellen bei jedem Schreibzugriff neu berechnet
    werden.
12. **Schema-Version.** MoneyMoney prüft `PRAGMA user_version = 220`; die App
    nutzt `schema_migrations`. Die App darf niemals ihre Migrationen auf eine
    MoneyMoney-Datei anwenden. Umgekehrt würde MoneyMoney die App-Tabellen
    nicht verstehen.

## Empfohlener Weg: Read-only-Import

**Ziel:** Eine MoneyMoney-Datenbank in die App übernehmen, ohne die
MoneyMoney-Datei zu verändern und ohne das App-Schema zu verbiegen.

### Arbeitspakete

1. **Snapshot und read-only öffnen**
   - MoneyMoney-Datei kopieren (MoneyMoney öffnet exklusiv; niemals parallel
     schreiben).
   - Eigene, read-only Verbindung (`PRAGMA query_only = ON`), **nicht**
     `Finance.Repo`.
   - SQLCipher-Schlüssel wie in `SPECIFICATION.md` §5.2 setzen
     (`cipher_default_compatibility = 4`, Fallbacks 3/1).
   - `localized`-Collation registrieren oder Queries ohne
     `COLLATE LOCALIZED` formulieren; FTS-Tabellen ignorieren.
   - Keine Migrationen, kein `user_version` ändern.

2. **Stabile External-IDs oder Mapping-Tabelle**
   - Für Umsätze reicht `external_id = "moneymoney:<identifier>"`; die
     App dedupliziert über `(account_id, external_id)`.
   - Konten und Depots bekommen `moneymoney:account:<rowid>` bzw.
     `moneymoney:depot:<rowid>`; Kategorien und Wertpapiere werden über
     Name/IBAN/ISIN wiedergefunden.
   - Für vollständige Rowid-Stabilität kann zusätzlich eine Tabelle
     `moneymoney_import_refs` (`user_id`, `source_table`, `source_key`,
     `target_table`, `target_id`, `source_fingerprint`, `imported_at`) mit
     Unique-Index auf `(user_id, source_table, source_key)` ergänzt werden.

3. **Konten und Gruppen**
   - `banks` → `bank_connections` (optional; ohne Credentials).
   - `account_groups` → `account_groups` (`group_key` → `parent_id`).
   - `accounts` → `accounts`; `portfolio = 1` → `depots`.
   - Fehlende Felder entweder als Spalten ergänzen oder in
     `accounts.raw` ablegen.
   - `balances`/`pending_balances` decodieren; je Währung
     `account_balances`-Zeilen anlegen. Fallback: `initial_balance` +
     Umsätze.

4. **Kategorien, Gruppen, Regeln**
   - `category_groups` → `category_groups`.
   - `categories` → `transaction_groups`; `name`/`group_key` in den Baum
     überführen.
   - `rules` → `rules.expression`; eine Regel je Kategorie.
   - `apply_to_account`, `color`, `currency` übernehmen.
   - Budgets aus `userdata` decodieren; wenn nicht möglich, Import mit
     Warnung fortsetzen und Budgets als „nicht übernommen“ melden.

5. **Umsätze und Splits**
   - Feld-Mapping wie oben; `timestamp`/`value_timestamp` konvertieren.
   - `category_key` über die Kategorie-Mapping-Tabelle auflösen.
   - Splits in zwei Durchgängen: erst Elternumsätze, dann Teile; `split_key`
     auf die neue Eltern-ID mappen.
   - `external_id = "moneymoney:<rowid>"` (oder Mapping-Tabelle).
   - Nicht abgebildete Felder in `transactions.raw` ablegen.
   - Dedup über `(account_id, external_id)` und Mapping-Tabelle.

6. **Kontoauszüge**
   - Metadaten importieren; `identifier`-BLOB decodieren.
   - PDFs aus dem MoneyMoney-Ablageverzeichnis kopieren und verknüpfen.
   - `deleted` entweder überspringen oder als `deleted_at` abbilden.

7. **Wertpapiere/Depots**
   - Portfolio-Konten → Depots.
   - `securities` → `holdings`; `asset_class` → `type`,
     `purchase_tsp` → `purchase_date`, `amount` → `nominal`.
   - Multi-Währungs-Gap dokumentieren oder Spalten ergänzen.

8. **Salden/Diagramme**
   - `balances` → `balance_calibrations`/`account_balances`.
   - Charts nicht importieren, sondern aus den importierten Daten neu
     berechnen.

9. **Zahlungen (optional, Phase 2)**
   - Nur Vorlagen und Daueraufträge.
   - `data`-BLOB decodieren; ohne Decodierung abbrechen.
   - Gesendete Zahlungen nicht in den Ausgangskorb importieren.

10. **Sicherheit**
    - `pins`, `banks.credential`, `pubkey`, `privkey`, `certificates`,
      `local_storage`, `transientdata`, `web_ops` nicht importieren.
    - Nach dem Import ist eine erneute Bank-Anmeldung nötig.

11. **UI und Betrieb**
    - Upload/Dateiauswahl „MoneyMoney-Datenbank importieren“ neben dem
      plist-Import.
    - Passwortfeld für SQLCipher (nicht speichern).
    - Dry-Run mit Zusammenfassung: Konten, Kategorien, Umsätze, Splits,
      Auszüge, Wertpapiere, übersprungene/undecodierbare BLOBs.
    - Import in einer Transaktion je Entitätstyp; bei Fehlern klare
      Fehlermeldung und Rollback.

12. **Tests**
    - Fixture-Datenbank mit Vertretern aller Tabellen.
    - Idempotenz: zweimal importieren → keine Duplikate.
    - Splits, Fremdwährungen, gelöschte Datensätze, fehlende BLOBs.
    - Summenvergleich: Kontosalden und Umsatzsummen gegen MoneyMoney.
    - Sicherstellen, dass die Quell-DB unverändert bleibt (Hash).

## Alternative: MoneyMoney-kompatible Export-Datenbank

Falls MoneyMoney die App-Daten lesen soll, ist ein **separater Export** der
richtige Weg, nicht das App-Schema umzubauen:

- Neue SQLite-Datei mit dem v220-Schema erzeugen und aus der App befüllen.
- `PRAGMA user_version = 220` setzen.
- `localized`-Collation und FTS4-Tabellen anlegen; FTS mit den vorhandenen
  Daten befüllen.
- Einen Benutzer auswählen (MoneyMoney ist single-user).
- `a2`-Spalte (dynamischer Betragsname) korrekt anlegen.
- `visited`, `checkmark`, `reverse_key`, `category_key`, `split_key` usw.
  befüllen.
- **Grenzen:** `payments.data` und `template_groups.data` sind BLOBs mit
  unbekanntem Format. Ohne Reverse Engineering sind Zahlungen/Vorlagen nicht
  vollständig exportierbar. FTS-Tokenizer und Kompression sind proprietär;
  Suche in MoneyMoney kann abweichen.
- Ergebnis ist ein Best-Effort-Export für Konten, Umsätze, Kategorien,
  Wertpapiere und Auszüge, kein Drop-in-Ersatz.

## Nicht empfohlen: Vollständige Schema-Angleichung

Das App-Schema so umzubauen, dass es exakt wie MoneyMoney aussieht, wäre
technisch möglich, aber teuer und riskant:

- `user_id` aus allen Tabellen entfernen oder nullable machen → bricht das
  Mehrbenutzermodell.
- Tabellen umbenennen (`transaction_groups` → `categories`, `holdings` →
  `securities`, `payment_*` → `payments`) → großer Code- und UI-Umbau.
- `REAL`/`INTEGER`/`BLOB` übernehmen → verliert die exakten Dezimalbeträge
  und die lesbaren ISO-Daten der App.
- FTS4, `localized`, Trigger und abgeleitete Charts nachbauen → brittle und
  plattformabhängig.
- PINs/Credentials importieren → Sicherheitsregression.
- MoneyMoney-Schema-Updates (über 220 hinaus) müssten dauerhaft nachgezogen
  werden.

Nur sinnvoll, wenn die App langfristig ein vollständiger MoneyMoney-
Datenbank-Ersatz sein soll. Für den aktuellen Anwendungsfall (Datenübernahme)
ist der Import die deutlich kleinere und sicherere Lösung.

## Konkrete Schema-Änderungen (minimal, für den Import)

Diese Änderungen sind **nicht** für eine direkte MoneyMoney-Kompatibilität
nötig, sondern damit der Import keine Daten verliert:

1. `moneymoney_import_refs` (neue Tabelle, siehe oben).
2. `accounts.raw :map` **oder** Spalten
   `account_number`, `subaccount`, `bank_code`, `bic`, `kind`,
   `initial_balance`.
3. `transaction_groups.raw :map` für `type`, `perspective`, `sort`,
   `userdata` (Budgets!).
4. `category_groups.raw :map` für `perspective`, `sort`, `expanded`,
   `userdata`.
5. `statements.raw :map` und `statements.deleted_at :utc_datetime`.
6. `holdings.raw :map` für `comment`, `trade_date`, `ocmt`, getrennte
   Währungen; optional `holdings.deleted_at`.
7. `recipients.raw :map` für `owner`, `account`, `subaccount`, `bankcode`,
   `type`.
8. `payment_templates.raw :map` und `standing_orders.raw :map` für
   `source_uuid`, `source_version`, `data`-Reste.
9. Optional für volle Umsatz-Parität: `transactions.prima_nota`,
   `debtor_id`, `return_code`, `return_reason`, `attachment`, `visited`,
   `reverse_key`, `sequence`.
10. Optional für UI-Parität: `transaction_groups.sort`,
    `transaction_groups.type`, `transaction_groups.perspective`,
    `category_groups.sort`, `category_groups.expanded`,
    `category_groups.perspective`.

Die `raw`-Spalten sind der kleinste gemeinsame Nenner: Sie erhalten
MoneyMoney-Daten, ohne das App-Modell für jedes Detail zu erweitern. Für
Felder, die die App aktiv nutzt (Kontonummer, Bankleitzahl, Budget,
Devisen), sollten echte Spalten ergänzt werden.

## Umsetzungsstand

Ein erster Stand ist umgesetzt:

- `Finance.MoneyMoney.Database` öffnet die MoneyMoney-Datei read-only
  (inklusive SQLCipher-Passwort und Kompatibilitätsprofilen 4/3/1).
- `Finance.MoneyMoney.DatabaseImport` importiert Kontogruppen, Konten,
  Depots, Kategoriegruppen, Kategorien, Regeln, Umsätze inklusive Splits,
  Wertpapiere und Empfänger.
- Die Oberfläche liegt unter `/transactions/import/moneymoney`; der
  Datei-Import unter `/transactions/import` verlinkt dorthin.
- Nicht enthalten sind weiterhin Budgets (`userdata`-BLOB), Kontoauszug-PDFs,
  Zahlungen/Vorlagen/Daueraufträge und Bankzugangsdaten.

## Akzeptanzkriterien

- Eine MoneyMoney-Datenbank (Version 220) lässt sich in einen gewählten
  App-Benutzer importieren.
- Die Quell-Datei bleibt unverändert (Hash vor/nach).
- Konten, Gruppen, Kategorien, Regeln, Umsätze, Splits, Auszüge und
  Wertpapiere sind zugeordnet.
- Anzahl und Summen stimmen (nach definierter Rundung) mit MoneyMoney
  überein.
- Ein zweiter Import erzeugt keine Duplikate.
- Nicht decodierbare BLOBs führen zu einer Warnung, nicht zu stillem
  Datenverlust.
- Keine PINs, Credentials, Keys oder Zertifikate werden importiert.

## Offene Fragen

1. **Richtung:** Soll MoneyMoney in die App importiert werden (empfohlen),
   die App nach MoneyMoney exportiert werden, oder soll die App eine
   MoneyMoney-Datei direkt ersetzen?
2. **Budgets:** Werden MoneyMoney-Budgets benötigt? Wenn ja, muss der
   `userdata`-BLOB decodiert werden.
3. **Zahlungen:** Werden Vorlagen/Daueraufträge benötigt? Wenn ja, muss
   `payments.data` reverse-engineered werden.
4. **Multi-Währung:** Sollen getrennte Währungen für Stückzahl, Kaufpreis und
   Kurs erhalten bleiben, oder reicht eine Währung pro Holding?
5. **Verlaufsfelder:** Sind `visited`, `checkmark`, `reverse_key`,
   `attachment`, `pn` fachlich relevant oder nur Anzeigezustand?
6. **Gelöschte Datensätze:** Sollen `deleted`-Zeilen aus MoneyMoney
   übersprungen oder als soft-deleted importiert werden?
7. **SQLCipher:** Woher kommt das MoneyMoney-Datenbankpasswort, und darf es
   temporär im Speicher gehalten werden?
