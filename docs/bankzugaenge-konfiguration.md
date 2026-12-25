# Bankzugänge konfigurieren

Diese Anleitung beschreibt die Wege, wie Finance Kontodaten bezieht,
inklusive der nötigen Umgebungsvariablen, Bankparameter und Troubleshooting.

| Weg | Wann sinnvoll? | Voraussetzung |
|---|---|---|
| **Enable Banking (PSD2)** | automatischer, integrierter Sync | Enable-Banking-App (Production für echte Konten), Browser-Freigabe |
| **comdirect REST API** | Depotpositionen direkt bei comdirect | comdirect-API-Zugang (`client_id`/`client_secret`) |
| **Trade Republic (Web-Login)** | Konten und Depot direkt bei Trade Republic | Telefonnummer + PIN, Push-Bestätigung |
| **Hanseatic Bank (Web-Login)** | Konten direkt bei der Hanseatic Bank | 10-stellige Zugangsnummer + Passwort, Secure App/SMS |
| **FinTS/HBCI (nativ)** | kein Aggregator, eigene Bankzugänge | FinTS-Produkt-ID, Bankzugang |
| **Dateiimport** | sofortiger Import, kein Bankzugriff | exportierte CSV/QIF/OFX/MT940/camt-Datei |

> **Sandbox ≠ echte Konten.** Eine Sandbox-App liefert nur simulierte Daten und
> hat Zugriff auf wenige Bank-Sandboxes. Für DKB und comdirect mit echten
> Konten braucht es eine Production-App (siehe 2.7).

---

## 1. Gemeinsame Voraussetzungen

- SQLite-Datei liegt auf einem beschreibbaren Pfad, `DATABASE_PATH` ist gesetzt
  (Dev/Test: automatisch im Projektwurzelverzeichnis).
- Migrationen sind angewendet:
  ```bash
  mix ecto.migrate
  ```
- Secrets liegen in der Umgebung, nie im Repository.

---

## 2. Enable Banking (PSD2)

### 2.1 Anwendung registrieren

1. Bei https://enablebanking.com/sign-in/ mit E-Mail anmelden (Magic Link).
2. Im Control Panel eine neue Application anlegen.
3. Environment wählen:
   - `SANDBOX` für Tests
   - `PRODUCTION` für echte Konten
4. Redirect-URLs eintragen:
   ```
   http://localhost:4000/banking/callback
   http://localhost:4001/callback
   ```
   Die zweite URL wird nur vom CLI-Smoke-Test benutzt.
5. Zertifikat hochladen (siehe 2.2).
6. Die angezeigte **Application ID** notieren.

Sandbox- und Produktions-Apps sind getrennt und können nicht gewechselt werden.

### 2.2 Schlüssel und Zertifikat erzeugen

```bash
mkdir -p ~/.config/enable-banking
cd ~/.config/enable-banking

openssl genrsa -out private.key 4096

openssl req -new -x509 -days 365 \
  -key private.key \
  -out public.crt \
  -subj "/C=DE/ST=Berlin/L=Berlin/O=Private/CN=finance.local"
```

- `public.crt` wird bei Enable Banking hochgeladen.
- `private.key` bleibt lokal und wird nie eingecheckt.

### 2.3 Umgebungsvariablen

```bash
export ENABLE_BANKING_APP_ID="deine-application-id"
export ENABLE_BANKING_PRIVATE_KEY_PATH="$HOME/.config/enable-banking/private.key"
export ENABLE_BANKING_REDIRECT_URL="http://localhost:4000/banking/callback"

# Nur für den CLI-Smoke-Test:
export BANKING_SCRIPT_REDIRECT_URL="http://localhost:4001/callback"

# Optional: welcher User die Verbindung besitzt
export BANKING_USER_EMAIL="deine@login.email"
```

| Variable | Bedeutung |
|---|---|
| `ENABLE_BANKING_APP_ID` | Application ID aus dem Control Panel |
| `ENABLE_BANKING_PRIVATE_KEY_PATH` | Pfad zum privaten RSA-Key |
| `ENABLE_BANKING_PRIVATE_KEY` | Alternative: PEM-Inhalt direkt |
| `ENABLE_BANKING_REDIRECT_URL` | Callback für die Web-App |
| `ENABLE_BANKING_BASE_URL` | Default `https://api.enablebanking.com` |
| `ENABLE_BANKING_AUDIENCE` | Default: Host der Base-URL |
| `BANKING_SCRIPT_REDIRECT_URL` | Callback für den CLI-Test |

### 2.4 Bank verbinden (Web-App)

1. `mix phx.server` starten.
2. `/accounts` öffnen.
3. „+ Bank verbinden“ klicken.
4. Bank suchen (z. B. `DKB` oder `comdirect`) und auswählen.
5. Im Browser bei der Bank anmelden und die Freigabe erteilen.
6. Nach dem Redirect erscheint die Verbindung als **Verbunden**.
7. Der erste Sync-Job wird automatisch enqueued.

Die Verbindung zeigt:
- Status
- Anzahl Konten
- Einwilligungsdatum
- letzte Synchronisation
- Fehlertext, falls vorhanden

Aktionen:
- **Jetzt synchronisieren**
- **Erneut verbinden** (bei abgelaufener/abgelehnter/getrennter Verbindung)
- **Trennen** (Konten und Buchungen bleiben erhalten)

### 2.5 Automatischer Betrieb

- `Finance.Banking.ScheduleSyncsWorker` läuft alle 12 Stunden per Oban-Cron.
- `Finance.Banking.ConsentWorker` erinnert täglich an ablaufende Einwilligungen.
- HTTP 429 führt zu einem Snooze von 15 Minuten.
- Manueller Sync umgeht das 6-Stunden-Unique-Fenster.

### 2.6 Sandbox-Smoke-Test

Ohne UI, mit lokalem Callback-Listener:

```bash
mix run scripts/enable_banking_smoke.exs
```

Ablauf:
1. Skript startet Listener auf Port 4001.
2. Es lädt die ASPSP-Liste und sucht DKB.
3. Es öffnet die Auth-URL.
4. DKB-Sandbox-Zugang eingeben:
   - `aspsp1` / `aspsp1` → ein Konto, negativer Saldo
   - `aspsp4` / `aspsp4` → vier Konten
5. Freigabe bestätigen.
6. Das Skript tauscht den Code gegen eine Session und führt den Sync aus.

Erwartete Ausgabe: Konten, Sync-Zähler und die letzten Buchungen.

#### Grenzen der Sandbox

Die Sandbox-App hat nur Zugriff auf wenige Bank-Sandboxes:

- **comdirect ist in der Sandbox nicht verfügbar.** Dafür braucht es eine
  Produktions-App.
- Die **DKB-Sandbox** hat bei Tests nach dem Login `error=server_error`
  geliefert – mit `aspsp1`/`aspsp1` und `aspsp4`/`aspsp4`, mit DKB App und
  Chip TAN, bei 90 und 180 Tagen Gültigkeit. Der Fehler kommt von der Bank,
  nicht von der App.
- Funktionierende deutsche Sandbox-Banken zum Testen:
  `Dortmunder Volksbank` oder `Berliner Volksbank` mit
  `VRK1234567890ALL` / `password` / OTP `123456`.
- Zum Prüfen der kompletten Pipeline (Session, Konten, Salden, Umsätze) eignet
  sich `Nordea` (FI) ohne Zugangsdaten.

### 2.7 Produktion

Sandbox- und Production-App sind zwei getrennte Anwendungen. Eine Sandbox-App
liefert ausschließlich simulierte Daten; echte DKB-/comdirect-Konten gibt es nur
mit einer Production-App.

#### 2.7.1 Production-App registrieren

1. https://enablebanking.com/cp/applications → „New application“.
2. Environment **PRODUCTION** wählen.
3. Zusätzlich zur Sandbox verlangt die Registrierung:
   - `description` – was die App macht
   - `gdpr_email` – Kontakt für Datenschutzfragen
   - `privacy_url` – öffentlich erreichbare Datenschutzerklärung
   - `terms_url` – öffentlich erreichbare Nutzungsbedingungen
4. Öffentliches Zertifikat hochladen (siehe 2.2).
5. Redirect-URL eintragen: `https://<deine-domain>/banking/callback`.
6. Angezeigte Application ID notieren.

Die App erscheint zunächst als `pending`. Aktiv wird sie, sobald die
Vertragsformalitäten geklärt sind oder Enable Banking deine eigenen Konten
freigeschaltet hat („whitelist your own accounts“). Für den rein privaten
Betrieb ist der Whitelist-Weg der übliche. Kosten und Vertrag direkt mit Enable
Banking klären.

#### 2.7.2 Schlüssel

Empfohlen: eigenes Schlüsselpaar pro Umgebung, damit ein Key-Leak nur eine
Umgebung betrifft.

```bash
mkdir -p ~/.config/enable-banking/production
cd ~/.config/enable-banking/production

openssl genrsa -out private.key 4096

openssl req -new -x509 -days 365 \
  -key private.key \
  -out public.crt \
  -subj "/C=DE/ST=Berlin/L=Berlin/O=Private/CN=finance.example.com"
```

`public.crt` bei Enable Banking hochladen, `private.key` bleibt auf dem Host.

#### 2.7.3 Redirect-URL

- Muss **HTTPS** sein; `http://` und `localhost` werden abgelehnt.
- Muss **exakt** dem Control-Panel-Eintrag entsprechen: Schema, Host, Pfad,
  kein zusätzlicher Slash.
- `ENABLE_BANKING_REDIRECT_URL` und der Control-Panel-Eintrag sind zwei
  getrennte Stellen – beide setzen.
- `PHX_HOST` beschreibt nur, wie Phoenix sich selbst sieht; es ersetzt die
  Callback-URL nicht.
- Der Callback ist ein GET mit `code`/`state`. Ein vorgeschalteter Proxy darf
  den Query-String nicht verlieren.

#### 2.7.4 Environment umstellen

| Variable | Sandbox | Production |
|---|---|---|
| `ENABLE_BANKING_APP_ID` | Sandbox-App-ID | **Production-App-ID** |
| `ENABLE_BANKING_PRIVATE_KEY_PATH` | Sandbox-Key | **Production-Key** |
| `ENABLE_BANKING_REDIRECT_URL` | `http://localhost:4000/banking/callback` | `https://<domain>/banking/callback` |
| `BANKING_SCRIPT_REDIRECT_URL` | `http://localhost:4001/callback` | **entfernen** (nur CLI-Test) |
| `ENABLE_BANKING_BASE_URL` | nicht setzen | nicht setzen (Default `https://api.enablebanking.com`) |
| `PHX_HOST` | `localhost` | `<domain>` |

Beispiel für den Release-Start:

```bash
DATABASE_PATH=/var/lib/finance/finance.db SECRET_KEY_BASE=... \
PHX_HOST=finance.example.com PORT=4000 \
ENABLE_BANKING_APP_ID=<production-app-id> \
ENABLE_BANKING_PRIVATE_KEY_PATH=/etc/finance/enable-banking/private.key \
ENABLE_BANKING_REDIRECT_URL=https://finance.example.com/banking/callback \
_build/prod/rel/finance_web/bin/finance_web start
```

Secrets gehören in die Prozessumgebung bzw. den Dienstmanager, nicht in eine
eingecheckte `.env` und nicht ins Image.

#### 2.7.5 Erster echter Sync

1. Release neu starten – die Env wird nur beim Start gelesen.
2. `/accounts` → „+ Bank verbinden“.
3. **DKB**: Zugangsdaten eingeben, Freigabe in der DKB App bestätigen
   (decoupled) oder chipTAN wählen.
4. **comdirect**: Zugangsnummer + PIN, photoTAN-Grafik scannen, TAN eingeben.
5. Nach dem Redirect erscheint die Verbindung als **Verbunden**, der erste
   Sync-Job läuft automatisch.
6. Konten, Salden und Umsätze unter `/accounts` und `/transactions` prüfen.

Die Autorisierungsmethode wählt die Bank im Enable-Banking-Dialog. Die App
unterstützt beide Abläufe (App-Freigabe und TAN), weil der Anbieter die
Interaktion übernimmt.

#### 2.7.6 Einwilligungen

- Laufzeit je Bank 90–180 Tage; die App speichert `consent_valid_until`.
- `Finance.Banking.ConsentWorker` erinnert täglich an ablaufende Einwilligungen.
- Abgelaufen, abgelehnt oder getrennt → „Erneut verbinden“ unter `/accounts`.
- Ein Reconnect behält Konten und Buchungshistorie.

#### 2.7.7 Go-live-Checkliste

- [ ] Production-App aktiv (nicht `pending`)
- [ ] `description`, `gdpr_email`, `privacy_url`, `terms_url` hinterlegt
- [ ] öffentliches Zertifikat hochgeladen
- [ ] Redirect-URL als HTTPS registriert und in der Env identisch gesetzt
- [ ] Production-App-ID und Production-Key im laufenden Prozess
- [ ] `BANKING_SCRIPT_REDIRECT_URL` entfernt
- [ ] `mix ecto.migrate` ausgeführt
- [ ] Oban läuft auf dem Web-Node
- [ ] erster Sync erfolgreich, zweiter Sync erzeugt keine Duplikate
- [ ] Consent-Ablauf und „Erneut verbinden“ getestet
- [ ] Datenbank-Backup vorhanden
- [ ] Logs enthalten keine Keys oder PINs

#### 2.7.8 Rückweg zur Sandbox

Alte Sandbox-Werte zurück in die Env, Release neu starten. Lokale Konten und
Buchungen bleiben erhalten – sie hängen an der Verbindung, nicht an der
App-ID.

### 2.8 Enable-Banking-Troubleshooting

| Fehler | Ursache / Lösung |
|---|---|
| `Enable Banking ist nicht konfiguriert` | `ENABLE_BANKING_APP_ID`/Key fehlen im laufenden Prozess. |
| HTTP 400 bei `/auth` | Redirect-URL stimmt nicht exakt mit dem Control Panel überein. |
| HTTP 401 | Private Key passt nicht zum hochgeladenen Zertifikat. |
| `Bank „DKB“ nicht gefunden` | Sandbox-App hat die Bank nicht freigeschaltet. |
| Kein Callback | Listener/Server läuft nicht oder Port/Firewall blockiert. |
| 401/403 beim Sync | Session/Consent abgelaufen; erneut verbinden. |
| HTTP 429 | Rate Limit; 15 Minuten warten. |
| `error=server_error` im Callback | Die Bank/der Provider hat abgelehnt. Kein App-Fehler – später erneut versuchen oder eine andere Sandbox-Bank testen. |
| Keine Umsätze | Sandbox liefert ggf. keine Buchungen; der Flow ist trotzdem gültig. |

---

## 3. comdirect REST API (nur Depots)

comdirect bietet eine eigene REST API (`https://api.comdirect.de`). Die App
nutzt sie nur noch für Depotpositionen. Konten, Salden und Buchungen kommen
über den nativen FinTS-Client (Kapitel 6).

| Daten | Endpunkt |
|---|---|
| Depots | `GET /api/brokerage/clients/user/v3/depots` |
| Positionen | `GET /api/brokerage/v3/depots/{depotId}/positions?with-attr=instrument` |

### 3.1 Voraussetzungen

1. comdirect-Zugang mit photoTAN (oder pushTAN).
2. API-Zugang im comdirect-Kundenbereich freischalten; comdirect stellt
   `client_id` und `client_secret` bereit.
3. Environment setzen:

   ```bash
   export COMDIRECT_CLIENT_ID="..."
   export COMDIRECT_CLIENT_SECRET="..."
   ```

### 3.2 Synchronisieren

1. `/depots` öffnen → „Comdirect synchronisieren“. Importiert die
   Depotpositionen und ersetzt sie bei jedem Lauf.

Jeder Lauf fragt Zugangsnummer und PIN ab und verlangt eine photoTAN-Freigabe.
Der Import ist idempotent: Depotpositionen werden bei jedem Lauf ersetzt.

### 3.3 Grenzen

- Nur Depotpositionen. Konten, Salden und Buchungen laufen über FinTS
  (Kapitel 6).
- Nur comdirect; alle anderen Banken brauchen FinTS oder Enable Banking.
- Kein Zahlungsverkehr.

---

## 4. Trade Republic

Trade Republic bietet weder FinTS/HBCI noch eine dokumentierte
Konto-Schnittstelle. Die App bildet den Web-Login von
`app.traderepublic.com` nach:

1. **Verrechnungskonto:** `/accounts` öffnen → „Trade Republic
   synchronisieren“ (erster Lauf, oben bei den Bankverbindungen) bzw. „Jetzt
   synchronisieren“ an der Trade-Republic-Verbindung. Importiert Saldo und
   Buchungen.
2. **Depot:** `/depots` öffnen → „Trade Republic synchronisieren“. Importiert
   nur die Depotpositionen.

Jeder Lauf fragt Telefonnummer und PIN ab. Die Ländervorwahl ist optional:
Ohne Vorwahl wird eine deutsche Nummer (`+49…`) angenommen; `0170…` und
`+49 170…` funktionieren beide. Der Login wird in der Trade-Republic-App per
Push bestätigt, Konten mit Authenticator-App geben zusätzlich den Code ein.

| Daten | Quelle |
|---|---|
| Login | `POST /api/v2/auth/web/login` + Poll auf den Login-Prozess |
| Konto-/Depotnummer | `GET /api/v2/auth/account` |
| Cash-Saldo | WebSocket-Subscription `cash` |
| Depotpositionen | `accountPairs` + `compactPortfolio` (Fallback: `compactPortfolioByType`) + `instrument` + `ticker` |
| Umsätze | `timelineTransactions` + `timelineActivityLog` |

Die Bankleitzahl `10012345` dient nur der Zuordnung, nicht einem echten
Bankzugang. Der Import ist idempotent: Buchungen werden über ihre
Trade-Republic-ID aktualisiert, Positionen bei jedem Lauf ersetzt.

### 4.1 Grenzen

- Inoffizielle Schnittstelle: Trade Republic kann Endpunkte, Header und
  App-Version jederzeit ändern. Schlägt der Login mit
  „Version der Web-App abgelehnt“ fehl, muss `TRADE_REPUBLIC_APP_VERSION` (bzw. `web_app_version`
  in `config :finance, :trade_republic`) nachgezogen werden.
- Kein Zahlungsverkehr; der Sync ist rein lesend und nur manuell.
- Kinderdepots werden von Trade Republic nicht unterstützt.
- Pro Lauf werden höchstens 20 Seiten je Timeline gelesen; ältere Buchungen
  kommen erst mit weiteren Läufen hinzu.

## 5. Hanseatic Bank

Die Hanseatic Bank (BLZ `20120700`) betreibt keinen FinTS-/HBCI-Server. Die App
bildet deshalb den Login von `meine.hanseaticbank.de` nach. Der Abruf ist rein
lesend; Überweisungen werden nicht unterstützt.

1. `/accounts` öffnen → „Hanseatic Bank synchronisieren“ (erster Lauf, oben bei
   den Bankverbindungen).
2. 10-stellige Zugangsnummer und Passwort eingeben.
3. Die Bank startet die starke Kundenauthentifizierung: bei der Secure App die
   Anmeldung in der App bestätigen und danach „Weiter“ klicken, bei SMS- oder
   E-Mail-Code den Code eintragen.

| Daten | Endpunkt |
|---|---|
| Login / SCA | `POST /token` (`grant_type=hbSCACustomPassword`) |
| SCA-Status (App) | `GET /openScaBroker/1.0/customer/{loginId}/status/{scaId}` |
| Konten | `POST /customerinfo/1.0/initCustomer` + `GET /customerinfo/1.0/customerData` |
| Umsätze | `GET /transaction/1.0/transactionsEnriched/{accountNumber}` |
| Kartenumsätze | `GET /account/1.0/transactions/{iban}` + `GET /account/1.0/balance/{iban}` |

Der Import ist idempotent. Da die API keine Transaktions-ID liefert, wird die
`external_id` aus Kontonummer, Datum, Betrag, Verwendungszweck, Empfänger und
Buchungsschlüssel gebildet.

### 5.1 Grenzen

- Inoffizielle Schnittstelle: Die Bank kann Endpunkte und Felder jederzeit
  ändern; der Sync ist nicht gegen ein echtes Konto verifiziert.
- Zugangsnummer und Passwort werden nur für den laufenden Sync gehalten und
  nicht gespeichert.
- Kein Zahlungsverkehr und kein automatischer Hintergrund-Sync.
- Die öffentlichen Client-Zugangsdaten der Web-App sind als Default hinterlegt.
  Rotiert die Bank sie, müssen `HANSEATIC_BASIC_AUTH`, `HANSEATIC_CLIENT_ID` und
  `HANSEATIC_CLIENT_SECRET` gesetzt werden.

## 6. FinTS/HBCI (nativ)

Der native Elixir-Client (`Finance.Banking.FinTSClient`) liest Konten, Salden
und Umsätze und führt SEPA-Überweisungen aus. Er braucht keine
PSD2-Vermittlung, sondern nur eine FinTS-Produkt-ID und den Bankzugang. Der
Zustand (System-ID, BPD/UPD, TAN-Verfahren) liegt in `fints_states`.

PDF-Kontoauszüge (`HKKAU`/`HKEKA`) laufen ebenfalls nativ über denselben
Client (siehe 6.6).

### 6.1 FinTS-Produkt-ID

Pflicht für jeden eigenen FinTS-Client:

1. https://www.fints.org/de/hersteller/produktregistrierung öffnen.
2. Formular ausfüllen:
   - Produktname, z. B. `Finance`
   - Hersteller/Entwickler
   - Version
   - Kontakt
3. Absenden an `registrierung@hbci-zka.de` bzw. den angegebenen Weg.
4. Bearbeitung dauert in der Regel **10–15 Werktage**, kann sich verzögern.

Ohne gültige ID lehnt die Bank die Anmeldung ab (HBCI `9078`).
Bibliotheks-/Kernel-IDs dürfen nicht produktiv verwendet werden.

### 6.2 Bankparameter

#### DKB

| Feld | Wert |
|---|---|
| BLZ | `12030000` |
| FinTS-URL | `https://fints.dkb.de/fints` |
| Benutzerkennung | DKB-Anmeldename |
| Kunden-ID | leer lassen |

Voraussetzungen:
- DKB-App eingerichtet, Push-Freigabe funktioniert.
- Alternativ chipTAN mit Kartenleser aktiviert.
- TAN2go wird nicht mehr unterstützt.

#### comdirect

| Feld | Wert |
|---|---|
| BLZ | meist `20041111` (Haupt-BLZ); **eigene BLZ im Kundenbereich prüfen** |
| FinTS-URL | `https://fints.comdirect.de/fints` |
| Benutzerkennung | comdirect-Zugangsnummer |
| Kunden-ID | leer lassen |

Wichtig:
- comdirect muss den Zugang **explizit für HBCI und HBCI mit photoTAN**
  freigeschaltet haben. Ggf. Kundenservice kontaktieren.
- Die richtige BLZ steht im comdirect-Kundenbereich
  („Verwaltung → Meine Daten → Kundendaten“).
- Die FinTS-Einrichtung braucht die Produkt-ID; die REST API (Kapitel 3)
  liefert nur Depotpositionen.
- photoTAN-Push wird bei HBCI nicht angeboten; die Grafik wird gescannt und die
  TAN manuell eingegeben.

Das TAN-Verfahren wird nicht mehr von Hand eingetragen: Der Client liest die
angebotenen Verfahren aus den BPD und wählt das passende.

### 6.3 Einrichtung in der App

1. `FINTS_PRODUCT_ID` setzen (siehe 6.4).
2. Unter `/accounts/connect` die Bank identifizieren und **FinTS/HBCI** wählen.
3. **Neues Profil** ausfüllen: Profilname, Bankleitzahl, Anmeldename,
   optionale Kunden-ID und FinTS-URL.
4. PIN und TAN im Dialog eingeben. Der Client synchronisiert die System-ID,
   ruft Konten, Salden und Umsätze ab und importiert sie.

Ein vorhandenes Profil erscheint unter **Vorhandenes Profil** und wird mit
„Profil verbinden“ synchronisiert. Ein externer Helper, Python-Venv oder
Profilordner ist weder für Sync und Überweisungen noch für PDF-Auszüge nötig.

### 6.4 Umgebungsvariablen

```bash
export FINTS_PRODUCT_ID="deine-produkt-id"
```

| Variable | Bedeutung |
|---|---|
| `FINTS_PRODUCT_ID` | registrierte FinTS-Produkt-ID |
| `FINTS_BANKINFO` | optionale eigene `banks.data` für die Bankliste im Assistenten (Default: mitgelieferte Kopie in `apps/finance/priv/bankinfo`) |

PIN, TAN und Kunden-ID werden nicht über Umgebungsvariablen gesetzt; die
Einrichtung fragt sie im Dialog ab.

### 6.5 Zustand, PIN und TAN

- `fints_states` speichert pro Verbindung System-ID, BPD/UPD, Versionen und das
  gewählte TAN-Verfahren.
- Die PIN wird nur im Speicher gehalten (`Finance.Banking.PinCache`) und kann
  über die Kontenverwaltung vergessen werden.
- TAN- und photoTAN-Challenges laufen als Map an die LiveView; das Bild wird
  angezeigt und die TAN zurückgegeben.

### 6.6 PDF-Kontoauszüge

`FinTS.Statements` listet mit `HKKAU` die Auszüge und lädt sie mit `HKEKA` als
PDF. Die Elixir-Seite ist `Finance.Statements.FinTS`. Der tägliche Oban-Job
(`0 7 * * *`, `Finance.Statements.ScheduleWorker`) startet fällige Abrufe.

Das Angebot steht in den BPD der Bank (`HIKAUS`/`HIEKAS`). comdirect
veröffentlicht dort derzeit keine `HKKAU`/`HKEKA`-Geschäftsvorfälle; dort
meldet der Abruf `no_pdf_support`, unabhängig vom Client. Bei Banken, die die
Segmente anbieten (z. B. DKB), läuft der Abruf nativ.

### 6.7 FinTS-Troubleshooting

| Fehler | Ursache / Lösung |
|---|---|
| `FINTS_PRODUCT_ID ist nicht gesetzt` | Produkt-ID fehlt; bei fints.org registrieren und setzen. |
| HBCI `9078` / Produkt-ID nicht registriert | ID noch nicht freigeschaltet oder falsch; Registrierung prüfen. |
| comdirect `9210` / BLZ passt nicht | Haupt-BLZ aus dem Kundenbereich verwenden. |
| `missing_state` | Für die Verbindung fehlt `fints_states`; Profil neu einrichten. |
| Keine Umsätze / `HKCAZ` fehlt | IBAN/BIC des Kontos prüfen und ob camt für den Zugang freigeschaltet ist. |
| Zeitüberschreitung | Bank nicht erreichbar oder Freigabe nicht bestätigt; erneut versuchen. |
| `no_pdf_support` | Bank bietet `HKKAU`/`HKEKA` nicht in den BPD an. |
| `account_not_found` | IBAN/Kontonummer passt nicht zu den Konten der Verbindung. |
| `missing_hieka` / `invalid_hieka` | Bankantwort ohne PDF-Daten; erneut abrufen. |

---

## 7. Dateiimport als Fallback

Unter `/transactions/import` werden automatisch erkannt:

| Format | Erkennung |
|---|---|
| DKB-CSV | `Buchungsdatum;…` |
| Hibiscus-CSV | `Gegenkonto IBAN`, `Konto_AccountNo`, `Empfaenger_Konto` |
| MoneyMoney-CSV | `Datum;Wertstellung;Kategorie;Name;Verwendungszweck;…` |
| QIF | `!Type:` oder `.qif` |
| OFX/QFX | `<OFX>` / `OFXHEADER:` / `.ofx`, `.qfx` |
| MT940 | `:20:` / `.sta`, `.mt940`, `.940` |
| camt.052/.053 | `<Document>` + `camt.05` / `.xml` |

Unterstützt werden:
- `;` und `,` als Trennzeichen
- deutsche und englische Datums-/Betragsformate
- UTF-8 und Latin-1
- Dedup und CSV-Adoption

Der Zielkonto-Select ist optional; bei mehreren Konten pro Export sollte pro
Konto exportiert und das passende Zielkonto gewählt werden.

Kategorien aus Hibiscus/MoneyMoney werden nicht übernommen; die Klassifizierung
vergibt sie neu.

---

## 8. Kontoauszüge

Unter `/statements` können PDF-Auszüge lokal archiviert und bei der Bank
abgerufen werden:

- Upload per Drag & Drop oder Dateiauswahl (max. 10 Dateien, je 20 MB)
- Zuordnung zu Konto und Auszugsdatum
- Vorschau im Browser
- Öffnen, Bearbeiten, Löschen
- Speicherung im Dateisystem unter `STATEMENTS_DIR`, Dedup per SHA-256
- Automatischer Abruf über `HKKAU`/`HKEKA`, wenn die Bank diese Segmente
  anbietet; comdirect derzeit nicht

---

## 9. Environment-Variablen im Überblick

| Variable | Zweck |
|---|---|
| `DATABASE_PATH` | Pfad zur SQLite-Datei (Produktion: gemountetes Volume) |
| `SECRET_KEY_BASE` | Phoenix-Secrets |
| `PHX_HOST`, `PORT` | Web-Endpoint |
| `FINANCE_BIND_IP` | Bind-Adresse; `127.0.0.1` für eine rein lokale Instanz |
| `ENABLE_BANKING_APP_ID` | Enable-Banking-Application-ID |
| `ENABLE_BANKING_PRIVATE_KEY_PATH` | Pfad zum privaten Key |
| `ENABLE_BANKING_PRIVATE_KEY` | Key als PEM-Inhalt |
| `ENABLE_BANKING_REDIRECT_URL` | Callback der Web-App |
| `ENABLE_BANKING_BASE_URL` | optionaler API-Host |
| `BANKING_SCRIPT_REDIRECT_URL` | Callback des CLI-Smoke-Tests |
| `COMDIRECT_CLIENT_ID` | comdirect REST API Client-ID (nur Depots) |
| `COMDIRECT_CLIENT_SECRET` | comdirect REST API Secret (nur Depots) |
| `TRADE_REPUBLIC_APP_VERSION` | optional: Web-App-Version für den Trade-Republic-Login |
| `TRADE_REPUBLIC_USER_AGENT` | optional: Browser-UA für den Trade-Republic-Login |
| `HANSEATIC_BASE_URL` | optional: API-Host der Hanseatic Bank |
| `HANSEATIC_BASIC_AUTH` | optional: Authorization-Wert der Hanseatic-Web-App |
| `HANSEATIC_CLIENT_ID` | optional: Open-API-Client-ID für SCA-Statusaufrufe |
| `HANSEATIC_CLIENT_SECRET` | optional: Open-API-Client-Secret für SCA-Statusaufrufe |
| `HANSEATIC_USER_AGENT` | optional: Browser-UA für den Hanseatic-Login |
| `STRIKE_API_KEY` | optional: Strike-API-Key (Scopes `partner.balances.read`, `partner.rates.ticker`) für den stündlichen Saldo-Abruf |
| `STRIKE_API_URL` | optional: API-Host von Strike |
| `FINTS_PRODUCT_ID` | FinTS-Produktregistrierungsnummer |
| `FINTS_USER` | FinTS-Benutzerkennung |
| `FINTS_CUSTOMER_ID` | optionale Kunden-ID |
| `FINTS_PIN` | optional, nur für Tests |
| `TELEGRAM_BOT_TOKEN` | Push-Benachrichtigungen |
| `TELEGRAM_CHAT_ID` | Telegram-Ziel |

---

## 10. Sicherheit und Betrieb

- Enable Banking speichert keine Bankzugangsdaten; die SCA läuft beim
  Anbieter/Bank.
- Hanseatic-Bank-Zugangsdaten existieren nur im laufenden Sync und werden nicht
  gespeichert.
- Die FinTS-PIN wird nur im Speicher gehalten und nicht dauerhaft gespeichert.
- Challenge-Bilder werden nur im Dialog angezeigt und nicht abgelegt.
- PDFs liegen im Dateisystem unter `STATEMENTS_DIR`, nicht in der Datenbank;
  die nächtliche Sicherung spiegelt sie nach `<Backup-Verzeichnis>/statements`.
- Migrationen vor dem Start ausführen; Oban nur auf dem Web-/All-Node starten.
- Consent-Erinnerungen und Sync-Fehler laufen über den konfigurierten Notifier.

---

## 11. Checklisten

### Enable Banking – Produktion

Siehe die ausführliche Checkliste in [2.7.7](#277-go-live-checkliste).

### FinTS – DKB/comdirect

- [ ] FinTS-Produkt-ID vorhanden und freigeschaltet
- [ ] comdirect: HBCI + photoTAN freigeschaltet
- [ ] Profil im Assistenten angelegt, `fints_states` vorhanden
- [ ] Sync über „Profil verbinden“ erfolgreich
- [ ] Konten und Salden plausibel
- [ ] Überweisung mit TAN-Dialog erfolgreich
- [ ] PDF-Abruf getestet (nur bei Banken mit `HKKAU`/`HKEKA`)
- [ ] PIN/TAN nicht in Shell-History oder Repo

### Nach jedem neuen Bankzugang

- [ ] Konten erscheinen unter `/accounts`
- [ ] Salden plausibel
- [ ] Letzte Buchungen unter `/transactions`
- [ ] Erneuter Sync erzeugt keine Duplikate
- [ ] Bei FinTS: Depot unter `/depots` sichtbar
- [ ] Bei PSD2: Consent-Datum gesetzt

---

## 12. Weiterführende Dokumentation

- Allgemeiner Banking-Runbook: [banking.md](banking.md)
- Projekt-README: [../README.md](../README.md)
