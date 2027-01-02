# Finance

[![pipeline](https://gitlab.com/elixir7442752/finance/badges/main/pipeline.svg)](https://gitlab.com/elixir7442752/finance/-/pipelines)
[![release](https://gitlab.com/elixir7442752/finance/-/badges/release.svg)](https://gitlab.com/elixir7442752/finance/-/releases)
[![license: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

Selbst gehostete Finanzverwaltung für deutsche Bankkonten, gebaut mit Elixir
und Phoenix LiveView. Die App spricht über ihren eigenen FinTS/HBCI-Client
direkt mit den Banken, ohne Aggregator dazwischen, und hält alles in einer
einzigen SQLite-Datei.

**Dokumentation:** [finance-showcase-85834a.gitlab.io/de](https://finance-showcase-85834a.gitlab.io/de/) ·
**English:** [README.md](README.md)

Entwickelt wird auf [GitLab](https://gitlab.com/elixir7442752/finance);
[GitHub](https://github.com/Ulf-64/finance) ist ein reiner Spiegel. Issues und
Merge Requests bitte auf GitLab anlegen.

> Finance arbeitet mit echten Bankzugängen und echtem Geld. Es gibt keine
> Gewährleistung (siehe [LICENSE](LICENSE)); Überweisungen zuerst mit kleinen
> Beträgen testen.

![Rundgang durch die App: Übersicht, Transaktionen, Monatsauswertung und Liquiditätsprognose](docs/screenshots/demo-tour.gif)

## Funktionen

- **Banking:** nativer FinTS/HBCI-Client (PIN/TAN mit Freigabe in der
  Banking-App, Empfängerüberprüfung) für Salden, Umsätze, SEPA-Überweisungen
  und PDF-Kontoauszüge; Depots bei comdirect und Trade Republic; optional
  PSD2 über Enable Banking.
- **Importe:** CSV, QIF, OFX/QFX, MT940, camt und MoneyMoney-Datenbanken.
- **Ordnen:** Kategorien, Regeln in MoneyMoney-ähnlicher Syntax
  (AND/OR/NOT, Platzhalter, reguläre Ausdrücke), Splits, Notizen,
  Dublettenerkennung.
- **Auswertungen:** Übersicht und Berichte, Cashflow, Budgets, Sparziele,
  Liquiditätsvorschau, Erkennung von Abos, Verträgen und auffälligen
  Buchungen, Kapitalerträge für die Steuererklärung.
- **Zahlungen:** Überweisungen, Daueraufträge, Vorlagen, Lastschriftmandate.
- **Datenschutz:** läuft auf dem eigenen Rechner oder Server, optionale
  Verschlüsselung mit SQLCipher, automatische Sitzungssperre, nächtliche
  Backups.
- **Läuft als** Docker-Container (linux/amd64 und linux/arm64) oder eigenständige macOS-App.

## Bilder

<table>
  <tr>
    <td width="50%"><img src="docs/screenshots/transactions.png" alt="Transaktionen nach Tagen, mit Kategorien und gespeicherten Filtern"><br><sub>Transaktionen nach Tagen, mit Kategorien und gespeicherten Filtern</sub></td>
    <td width="50%"><img src="docs/screenshots/reports.png" alt="Monatsauswertung: Ausgaben nach Kategorie, letzte 12 Monate"><br><sub>Monatsauswertung: Ausgaben nach Kategorie, letzte 12 Monate</sub></td>
  </tr>
  <tr>
    <td width="50%"><img src="docs/screenshots/liquidity.png" alt="Liquiditätsprognose aus Verträgen, Abos und üblichen Ausgaben"><br><sub>Liquiditätsprognose aus Verträgen, Abos und üblichen Ausgaben</sub></td>
    <td width="50%"><img src="docs/screenshots/tax.png" alt="Geschätzte Abgeltungsteuer mit Freistellungsauftrag je Depot"><br><sub>Geschätzte Abgeltungsteuer mit Freistellungsauftrag je Depot</sub></td>
  </tr>
  <tr>
    <td width="50%"><img src="docs/screenshots/depots.png" alt="Depotwert über 12 Monate und Anlageklassen"><br><sub>Depotwert über 12 Monate und Anlageklassen</sub></td>
  </tr>
</table>

<img src="docs/screenshots/dashboard-dark.png" alt="Dunkles Design">

Alle Bilder zeigen die Demo-Daten aus `scripts/demo_data.exs`.

## Schnellstart

### Demo ausprobieren

```bash
docker run --rm -p 4000:4000 -e DEMO_MODE=true registry.gitlab.com/elixir7442752/finance:0.3.29
```

Dann http://localhost:4000 öffnen – die Anmeldeseite enthält die
Demo-Zugangsdaten schon. Jeder Start beginnt mit frischen Beispieldaten. Der
Demo-Modus schaltet alles ab, was nach außen geht oder den Zugang verändert:
Bankanbindung, Zahlungen, Uploads, MCP, Benachrichtigungen, Kurs- und
Logo-Downloads, Registrierung sowie Konto- und Sicherheitseinstellungen.

### Entwicklung

Voraussetzung: Elixir 1.20 / Erlang 28 (siehe `.tool-versions`).

```bash
mix setup                                 # Abhängigkeiten, Datenbank, Assets
mix run --no-start scripts/demo_data.exs  # optional: Demo-Benutzer mit Beispieldaten
mix phx.server                            # http://localhost:4000
```

Einen Benutzer unter `/users/register` anlegen. Das Demo-Skript gibt seine
Zugangsdaten aus.

### Docker

```bash
mkdir finance && cd finance
curl -fsSL -o docker-compose.yml \
  https://gitlab.com/elixir7442752/finance/-/raw/main/docker-compose.example.yml
mkdir data && sudo chown 1000:1000 data   # die App läuft als uid 1000
docker compose up -d
```

http://localhost:4000 öffnen und registrieren; der erste Benutzer verwaltet
die Instanz. Eine `.env` ist nicht nötig: Beim ersten Start erzeugt die App
`SECRET_KEY_BASE` und legt es in `data/secret_key_base` ab. Ein selbst
gesetztes `SECRET_KEY_BASE` hat Vorrang vor der Datei.

Auf einem Server `PHX_HOST` in `docker-compose.yml` auf den Hostnamen setzen,
unter dem die App aufgerufen wird. Passt er nicht, laden die Seiten, werden
aber nie live aktualisiert; das Log (`docker compose logs finance`) nennt den
passenden `PHX_HOST`.

Die SQLite-Datenbank liegt in `./data` (gemountet nach `/app/data`); die
Migrationen laufen bei jedem Start. Veröffentlichte Images liegen unter
`registry.gitlab.com/elixir7442752/finance:<version>`; ein eigenes Image baut
`docker build --platform linux/amd64 -t finance .`, dann `image: finance`
setzen. Alle Umgebungsvariablen stehen am Ende des [Dockerfile](Dockerfile).

## FinTS-Produkt-ID beantragen

Banken lassen FinTS/HBCI-Zugriffe nur von registrierter Software zu. Jedes
Programm, das FinTS spricht, weist sich mit einer Produkt-ID aus, die die
Deutsche Kreditwirtschaft vergibt. Dieses Projekt liefert **keine** ID mit:
Die ID ist an ihren Inhaber gebunden und darf nicht weitergegeben werden. Wer
seine Konten über FinTS anbinden will, registriert deshalb sein eigenes
Produkt. Die Registrierung ist kostenlos.

### Was ohne ID geht

Du kannst sofort loslegen und FinTS später ergänzen:

- die App mit den Demo-Daten ausprobieren (`scripts/demo_data.exs`)
- Dateien importieren: CSV, QIF, OFX/QFX, MT940, camt und MoneyMoney-Datenbanken
- Trade Republic und Hanseatic Bank per Web-Login (ohne FinTS)
- optional PSD2 über Enable Banking (dort eigene Registrierung nötig)

### Registrieren

1. Das Formular unter
   [fints.org → Produktregistrierung](https://www.fints.org/de/hersteller/produktregistrierung)
   ausfüllen: Produktname (z. B. `Finance`), Version, Hersteller (dein Name)
   und Kontaktdaten.
2. Auf die Antwort per E-Mail warten. Plane zwei bis drei Wochen ein.
3. Die zugeteilte ID als `FINTS_PRODUCT_ID` setzen, nie in Git:
   - Server/Docker: in `.env` neben `docker-compose.yml`, danach
     `docker compose up -d`
   - macOS-App: in `~/Library/Application Support/finance/fints.env`
     (siehe [FinTS im Bundle](#fints-im-bundle)), danach die App neu starten
   - Entwicklung: in der lokalen `.env` im Projektverzeichnis
4. Die Bank unter *Konten → Bank verbinden* anbinden.

### Wenn es nicht klappt

| Meldung | Ursache |
| --- | --- |
| `FINTS_PRODUCT_ID ist nicht gesetzt.` | Die App sieht die ID nicht: Datei prüfen und neu starten. |
| Bank-Code `9078` („FinTS-Produkt ist nicht registriert“) | Die ID ist falsch geschrieben oder noch nicht freigeschaltet. |

Mitgeschnittene Bankdialoge für Test-Fixtures laufen durch
`apps/fints/scripts/fints_anonymize_logs.py`, das die ID im Segment HKVVB
unkenntlich macht.

## Aufbau

| App | Inhalt |
| --- | --- |
| [`apps/fints`](apps/fints) | Eigenständige FinTS-3.0-Client-Library (MIT), auch außerhalb dieses Projekts nutzbar |
| `apps/finance` | Fachlogik: Konten, Umsätze, Regeln, Sync, Berichte, Depots |
| `apps/finance_web` | Oberfläche mit Phoenix LiveView, MCP-Endpunkt |

Weiterführend in [`docs/`](docs): Banking und Importe
([banking.md](docs/banking.md)), Schritt-für-Schritt-Einrichtung der
Bankzugänge ([bankzugaenge-konfiguration.md](docs/bankzugaenge-konfiguration.md)),
SQLCipher ([sqlcipher.md](docs/sqlcipher.md)), MoneyMoney-Schema
([moneymoney-schema-kompatibilitaet.md](docs/moneymoney-schema-kompatibilitaet.md))
und die FinTS-Architektur ([fints_architektur.md](docs/fints_architektur.md)).

## Datenbank

Die App läuft auf SQLite (eine Datei, kein Datenbankserver). Dev und Test legen
`finance_dev.db` / `finance_test.db` im Projektwurzelverzeichnis an; Produktion
liest `DATABASE_PATH` und erwartet dort ein gemountetes Volume.

```bash
mix ecto.setup                      # create + migrate
mix ecto.reset                      # drop + create + migrate + seed
```

Verschlüsselung mit SQLCipher (opt-in über `DATABASE_KEY_FILE`) inklusive
Konvertierung der bestehenden Datei: [docs/sqlcipher.md](docs/sqlcipher.md).

## Sitzungssperre

Angemeldete Sitzungen sperren sich automatisch:

- nach 15 Minuten ohne Aktivität (`SESSION_LOCK_TIMEOUT_MINUTES`; pro Benutzer
  unter Einstellungen → Sicherheit änderbar),
- nach 30 Sekunden in einem versteckten oder nicht fokussierten Fenster. Das
  deckt minimierte Fenster, den Bildschirmschoner und den System-Lock ab, soweit
  der Browser sie sichtbar macht. Auch diese Sperre lässt sich pro Benutzer
  abschalten.

Gesperrte Sitzungen werden auf `/users/locked` umgeleitet und zeigen dort keine
Anwendungsdaten. Entsperrt wird mit dem Benutzerpasswort; erst danach führt die
App zurück auf die zuvor geöffnete Seite. Die Sperre liegt in der Session, gilt
also auch nach einem Neuladen. Öffnet jemand eine gesperrte URL direkt, landet
er ebenfalls auf der Sperrseite.
Beim Sperren wird der Session-Token ersetzt, eine vorher kopierte Cookie-Kopie
funktioniert danach nicht mehr. Nach 10 falschen Passwörtern innerhalb von 15
Minuten pausieren Anmeldung (pro E-Mail) und Entsperren (pro Benutzer) bis zum
Ende dieses Zeitfensters.

Auf einer Produktivinstanz kann sich nur der erste Benutzer registrieren. Mit
`ALLOW_REGISTRATION=true` dürfen weitere Personen Konten anlegen.

Beim Schließen des letzten Tabs bzw. des App-Fensters endet die Sitzung: Der
nächste neue Tab oder das neu geöffnete Fenster verlangt wieder das Passwort.
Ein Neuladen bleibt angemeldet. Die macOS-App sperrt beim Schließen des
Fensters, obwohl der Server weiterläuft.

## macOS-App

```bash
# nur das Bundle: schnellster Weg, eine Änderung anzusehen
make osx_app
open _build/prod/Finance.app

# lokales Test-Bundle mit der Repo-Datenbank
make osx_app_dev

# DMG zum Installieren oder Weitergeben
make dmg_app
```

`make osx_app` baut `_build/prod/Finance.app` (Phoenix und SQLite in einem
Node, ERTS eingebettet). `make dmg_app` packt dasselbe Bundle in
`_build/prod/finance-<version>.dmg`: mounten, nach `/Applications` ziehen,
starten. Voraussetzung sind die Xcode Command Line Tools (`swiftc`), weil der
App-Host nativ kompiliert wird. Die DMG ist für Apple Silicon gebaut und nicht
signiert; macOS fragt beim ersten Start nach (Rechtsklick → Öffnen).

`make osx_app_dev` baut dasselbe Bundle, aber der Launcher nutzt
`finance_dev.db` aus dem Repo statt der Datenbank unter
`~/Library/Application Support/finance/`. Vorher `mix phx.server` beenden:
Zwei schreibende Instanzen auf derselben SQLite-Datei sind keine gute Idee.
Ein späteres `make osx_app` entfernt den Dev-Marker wieder.

Das Bundle ist ein kleines natives Programm mit Dock-Icon und
Menüleisten-Symbol. Es zeigt ein eigenes Fenster mit einer WKWebView (kein
Browser-Tab), startet den Server als Kindprozess und beendet ihn beim Quit.

### FinTS im Bundle

Der FinTS-Client läuft direkt in der Elixir-App. Die Produkt-ID (siehe
[FinTS-Produkt-ID beantragen](#fints-produkt-id-beantragen)) wird nicht ins
Bundle gebacken; lege sie einmalig im App-Zustand ab:

```bash
mkdir -p "$HOME/Library/Application Support/finance"
echo 'FINTS_PRODUCT_ID=<deine registrierte ID>' \
  > "$HOME/Library/Application Support/finance/fints.env"
chmod 600 "$HOME/Library/Application Support/finance/fints.env"
```

- Beenden über ⌘Q, Dock → „Beenden" oder Menüleisten-Icon → „Beenden"; dabei
  wird der Server mit gestoppt. Fenster schließen beendet die App nicht, ein
  Klick aufs Dock-Icon öffnet es wieder.
- Wird die App hart beendet (Aktivitätsanzeige, Absturz), stoppt ein Watchdog
  im Launcher den Server binnen Sekunden. Findet ein Start trotzdem einen
  verwaisten Finance-Server auf dem Port, beendet er ihn und startet normal.
- Der Server läuft ohne Erlang-Distribution, es bleibt also kein `epmd` zurück.
- Datenbank, Secret und Scratch-Verzeichnis liegen unter
  `~/Library/Application Support/finance/`.
- Migrationen laufen bei jedem Start; die Oberfläche öffnet im eigenen Fenster
  unter `http://localhost:4100` und lauscht nur auf `127.0.0.1`
  (`FINANCE_BIND_IP`).
- Log: `~/Library/Logs/finance.log`.
- Ist Port 4100 belegt, meldet die App das und beendet sich. Sie startet
  bewusst keinen zweiten Server auf einem anderen Port: Ein anderer Port wäre
  eine andere Cookie-Domain und damit ein neuer Login. 4000 bleibt frei für
  `mix phx.server`. Anderer Port nur beim Start aus dem Terminal:
  `FINANCE_PORT=4101 ./Finance.app/Contents/MacOS/Finance`.

### Wenn der Start scheitert

**„Finance läuft bereits"**: Es ist noch eine Kopie aktiv, meist die
installierte `/Applications/Finance.app`, während die neue Version aus dem
gemounteten DMG gestartet wurde. Beide wollen Port 4100. Beenden und neu starten:

```bash
osascript -e 'quit app "Finance"'
hdiutil detach /Volumes/Finance-<version>
open _build/prod/Finance.app          # oder die frische DMG mounten
```

**„Port 4100 ist belegt: … (PID)"**: Der Prozess ist keine Finance-Instanz,
meist `mix phx.server` oder ein zweiter Webserver. Die gemeldete PID beenden:

```bash
kill <PID>        # prüfen mit: lsof -nP -iTCP:4100 -sTCP:LISTEN
```

**Das DMG ist alt, obwohl gerade gebaut wurde**: `make osx_app` erzeugt nur
`_build/prod/Finance.app`, kein DMG. Ein neues Abbild entsteht ausschließlich
mit `make dmg_app && open _build/prod/finance-<version>.dmg`.

Beim Ersetzen von `/Applications/Finance.app` bleiben Datenbank und Secret
erhalten (`~/Library/Application Support/finance/`); offene Migrationen laufen
beim nächsten Start.

### Dock-Icon

Das Bundle bringt `rel/macos/finance_ml.icns` mit (Quelle:
`rel/macos/icon.svg`). Motiv neu bauen, falls geändert:

    rsvg-convert ... rel/macos/icon.svg  # je Größe nach icon.iconset/
    iconutil -c icns rel/macos/icon.iconset -o rel/macos/finance_ml.icns

Zeigt der Dock nach einem Rebuild noch das alte oder ein generisches Icon, ist
es der macOS-Icon-Cache: frische .app nach /Applications kopieren, notfalls
`killall Dock`.

## Deployment

Das Docker-Image wird auf dem Entwicklungsrechner gebaut und per SSH auf den
Server übertragen; der Server baut nie selbst:

```bash
make docker_image    # linux/amd64-Image finance:latest bauen
make docker_deploy   # bauen, per ssh übertragen, Container neu starten
```

`docker_deploy` überträgt das Image mit `docker save | ssh … docker load`,
startet den Container mit `docker compose up -d finance` in `/opt/finance` neu
und entfernt das alte Image. Den Server als `DOCKER_HOST_SSH=root@<host>` in
`.env` eintragen oder einmalig `make docker_deploy DOCKER_HOST_SSH=root@<host>`.

Auf dem Server in `/opt/finance`:

| Datei / Verzeichnis | Inhalt |
| --- | --- |
| `docker-compose.yml` | Service `finance` (siehe [docker-compose.example.yml](docker-compose.example.yml)) |
| `.env` | Secrets (`SECRET_KEY_BASE`, `FINTS_PRODUCT_ID`, `TELEGRAM_BOT_TOKEN`, …), Mode 600 |
| `data/finance.db` | SQLite-Datenbank, gemountet nach `/app/data`, gehört uid 1000 |

Backup der Datenbank: `docker compose stop finance`, `data/finance.db` kopieren,
`docker compose start finance`. Zusätzlich schreibt die App nächtliche Backups
nach `DATABASE_BACKUP_PATH`.

Zum Image-Build auf Apple Silicon:

- Das Image wird unter amd64-Emulation gebaut. Ohne `ERL_FLAGS="+JMsingle true"`
  stürzt dabei der BEAM-JIT ab, deshalb setzt die Build-Stage das Flag.
- CSS und JS entstehen in einer eigenen, nativen `assets`-Stage. Unter
  Emulation findet der Tailwind-Scanner die meisten Klassen nicht, ohne einen
  Fehler zu melden.

### Umgebungsvariablen

Secrets gehören in `.env`, alles andere in `.env` oder unter `environment:` in
`docker-compose.yml`. Die Werte werden beim Start gelesen
(`config/runtime.exs`), nach einer Änderung also den Container neu starten.

| Variable | Zweck | Standard |
| --- | --- | --- |
| **Pflicht** | | |
| `PHX_HOST` | Hostname, unter dem die App aufgerufen wird; LiveView prüft den Origin | `localhost` |
| `DATABASE_PATH` | SQLite-Datenbank auf dem gemounteten Volume | `/app/data/finance.db` (Image) |
| **Webserver** | | |
| `SECRET_KEY_BASE` | signiert und verschlüsselt Cookies, erzeugen mit `mix phx.gen.secret` | einmalig erzeugt in `<DB-Verzeichnis>/secret_key_base` |
| `PORT` | Port, auf dem die App lauscht | `4000` |
| `PHX_SCHEME` | Schema erzeugter URLs, `https` hinter einem TLS-Proxy | `http` |
| `PHX_URL_PORT` | Port erzeugter URLs, `443` hinter einem TLS-Proxy | `PORT` |
| `FINANCE_BIND_IP` | Bind-Adresse | `0.0.0.0` |
| **Datenbank und Dateien** | | |
| `DATABASE_KEY_FILE` | Schlüsseldatei auf dem Volume, schaltet SQLCipher ein (siehe [Datenbank](#datenbank)) | unverschlüsselt |
| `DATABASE_BACKUP_PATH` | Verzeichnis der nächtlichen Backups | `<DB-Verzeichnis>/backups` |
| `DATABASE_BACKUP_KEEP` | Anzahl aufbewahrter Backups | `7` |
| `POOL_SIZE` | Datenbankverbindungen | `5` |
| `STATEMENTS_DIR` | Kontoauszug-PDFs, nicht im Datenbank-Backup enthalten | `/app/data/statements` (Image) |
| `LOG_FILE` | Logdatei, die die Interna-Seite zeigt | `<DB-Verzeichnis>/logs/finance.log` |
| **Zugriff** | | |
| `ADMIN_EMAILS` | kommagetrennte Nutzer, die `/einstellungen/datenbank` öffnen dürfen | niemand |
| `ALLOW_REGISTRATION` | `true` erlaubt weitere Registrierungen nach dem ersten Nutzer | aus |
| `SESSION_LOCK_TIMEOUT_MINUTES` | Standard der Sitzungssperre bei Inaktivität | `15` |
| `DEMO_MODE` | `true` startet die Demo mit Beispieldaten und ohne Zugriffe nach außen | aus |
| **Banken** | | |
| `FINTS_PRODUCT_ID` | registrierte FinTS-Produkt-ID (siehe [FinTS-Produkt-ID beantragen](#fints-produkt-id-beantragen)) | – |
| `FINTS_BANKINFO` | eigene `banks.data` für die FinTS-Bankliste | mitgelieferte Kopie |
| `COMDIRECT_CLIENT_ID`, `COMDIRECT_CLIENT_SECRET` | comdirect-API (Depot-Sync) | – |
| `PSD2_ENABLED` | `true` bietet PSD2 über Enable Banking an | aus |
| `ENABLE_BANKING_APP_ID` | Application-ID aus dem Enable-Banking-Control-Panel | – |
| `ENABLE_BANKING_PRIVATE_KEY_PATH` | Pfad zum PEM-Schlüssel; alternativ `ENABLE_BANKING_PRIVATE_KEY` mit dem PEM selbst | – |
| `ENABLE_BANKING_REDIRECT_URL` | Callback-URL, muss bei Enable Banking registriert sein | `http://localhost:4000/banking/callback` |
| `ENABLE_BANKING_BASE_URL` | API-Endpunkt | `https://api.enablebanking.com` |
| `STRIKE_API_KEY` | Strike-API-Key für den Saldo-Sync; Scopes `partner.balances.read` und `partner.rates.ticker` | – (Sync aus) |
| `STRIKE_API_URL` | API-Endpunkt | `https://api.strike.me` |
| `WISE_API_TOKEN` | Wise-API-Token; der Client ist noch nicht in Sync oder Zahlungen eingebunden | – |
| `WISE_API_URL` | API-Endpunkt, Sandbox: `https://api.wise-sandbox.com/2026Q4` | `https://api.wise.com/2026Q4` |
| **Benachrichtigungen und Diagnose** | | |
| `TELEGRAM_BOT_TOKEN`, `TELEGRAM_CHAT_ID` | Telegram-Bot für Hinweise; ohne sie sind Benachrichtigungen aus | – |
| `GITLAB_TOKEN`, `GITLAB_PROJECT_ID` | schalten den ErrorHealer ein (Diagnose-Issues in GitLab) | aus |

Overrides für die Web-Logins von Trade Republic und Hanseatic
(`TRADE_REPUBLIC_*`, `HANSEATIC_*`) braucht es nur, wenn die Bank ihr Frontend
ändert; sie sind in `config/runtime.exs` beschrieben.

### Releases

```bash
# einmalig: Personal Access Token mit read_registry und write_registry
docker login registry.gitlab.com

# Version in mix.exs erhöhen, committen, main pushen, dann:
make gitlab_release
```

`gitlab_release` baut Image und DMG, pusht das Image als
`registry.gitlab.com/elixir7442752/finance:<version>`, setzt den Tag
`v<version>` und legt das Release mit der DMG (in der Package Registry) und den
Änderungen seit dem letzten Tag an. Es bricht ab, wenn der Arbeitsbaum nicht
sauber ist, `main` vom Remote abweicht oder der Tag schon existiert. Deployt
wird damit nichts.

## Mitmachen

Beiträge sind willkommen, siehe [CONTRIBUTING.md](CONTRIBUTING.md) (englisch);
für die FinTS-Library zusätzlich
[apps/fints/CONTRIBUTING.md](apps/fints/CONTRIBUTING.md). Sicherheitslücken
bitte wie in [SECURITY.md](SECURITY.md) beschrieben melden, nicht in
öffentlichen Issues.

## Lizenz

[MIT](LICENSE)
