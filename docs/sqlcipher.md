# Datenbank mit SQLCipher verschlüsseln

Schritt-für-Schritt-Anleitung für die Verschlüsselung der SQLite-Datei. Die
Verschlüsselung ist **opt-in**: ohne `DATABASE_KEY_FILE` bleibt die Datenbank
unverändert im Klartext.

> **Wichtig:** Die Schlüsseldatei ist Teil der Datenbank. Ohne sie lässt sich die
> verschlüsselte Datei nicht mehr öffnen – auch nicht aus einer Sicherung.
> Bewahre sie getrennt von den Sicherungen auf.

## 1. Wie es funktioniert

- `DATABASE_KEY_FILE` benennt eine Datei mit der Passphrase. `Finance.Repo`
  öffnet die Datenbank damit über SQLCipher.
- Fehlt die Datei, wird sie beim ersten Start mit Modus `0600` erzeugt.
- Eine vorhandene Klartext-Datenbank wird beim nächsten
  `Finance.Release.migrate()` (Containerstart) in eine verschlüsselte Kopie
  umgewandelt. Die alte Datei bleibt als `<db>.pre-upgrade-<Zeitstempel>`
  liegen und ist **weiterhin unverschlüsselt**.
- Sicherungen übernehmen die Verschlüsselung; der Download aus der
  Wartungsseite liefert die verschlüsselte Datei.

## 2. Voraussetzungen

### macOS (lokal)

```bash
brew install sqlcipher

export EXQLITE_USE_SYSTEM=1
export EXQLITE_SYSTEM_CFLAGS="-I$(brew --prefix sqlcipher)/include/sqlcipher"
export EXQLITE_SYSTEM_LDFLAGS="-L$(brew --prefix sqlcipher)/lib -lsqlcipher"
mix deps.compile exqlite --force
```

### Debian/Ubuntu (Docker)

Das Image bringt die Pakete mit, wenn es mit `--build-arg SQLCIPHER=1` gebaut
wird (`libsqlcipher-dev` im Builder, `libsqlcipher0` im Runner).

### Build prüfen

```bash
mix run -e 'IO.inspect(Finance.Database.cipher_available?())'
# => true
```

`false` bedeutet: exqlite wurde ohne SQLCipher gebaut. Dann schlägt der Start mit
gesetztem `DATABASE_KEY_FILE` bewusst mit einer klaren Fehlermeldung fehl.

## 3. Produktion (Docker)

### Image bauen

```bash
docker build --platform linux/amd64 --build-arg SQLCIPHER=1 -t finance:latest .
```

`make docker_image` und `make docker_deploy` reichen `SQLCIPHER` als Build-Arg
durch: `make docker_deploy SQLCIPHER=1` oder dauerhaft `SQLCIPHER=1` in `.env`.

### Compose konfigurieren

```yaml
services:
  finance:
    environment:
      - DATABASE_KEY_FILE=/app/data/finance.key
      - DATABASE_BACKUP_PATH=/app/data/backups   # optional
    volumes:
      - ./data:/app/data
```

`/app/data` muss ein persistentes Volume sein – Schlüsseldatei und Datenbank
müssen Neustarts und Deploys überleben.

### Umstellung durchführen

1. Container stoppen: `docker compose stop finance`
2. Datenbank und ein vorhandenes Backup zusätzlich sichern.
3. `docker compose up -d finance` – der Einstiegspunkt ruft
   `Finance.Release.migrate()` auf, konvertiert die Datei und startet danach den
   Server.
4. Log prüfen: `Database upgraded; previous copy kept at .../finance.db.pre-upgrade-...`
5. Neuen Zustand verifizieren (Abschnitt 5), dann die Klartext-Kopie
   `data/finance.db.pre-upgrade-*` löschen.

## 4. Lokal testen (optional)

Die Dev-Konfiguration liest die Variable nicht automatisch. Für einen Test in
`config/dev.exs` ergänzen:

```elixir
config :finance, Finance.Repo,
  database: Path.expand("../finance_dev.db", __DIR__),
  # ... bestehende Optionen ...
  key_file: System.get_env("DATABASE_KEY_FILE")
```

Dann:

```bash
export DATABASE_KEY_FILE="$PWD/finance_dev.key"

# konvertiert finance_dev.db und legt den Schlüssel an
mix run --no-start -e 'Finance.Release.migrate()'

mix phx.server
```

Ohne gesetzte Variable bleibt alles beim Klartext. Eine `*.key`-Datei im
Projektwurzelverzeichnis ist bereits in `.gitignore` eingetragen.

## 5. Prüfen, dass die Datenbank verschlüsselt ist

```bash
# Kopfzeile: Klartext beginnt mit "SQLite format 3", verschlüsselt ist zufällig
xxd -l 16 data/finance.db

ls -l data/finance.key        # -rw------- (0600)

# Mit Schlüssel lesbar
sqlcipher data/finance.db
sqlite> PRAGMA key = 'PASSPHRASE';     -- Passphrase aus der Schlüsseldatei
sqlite> PRAGMA cipher_version;
sqlite> SELECT count(*) FROM schema_migrations;
```

Der Inhalt der Schlüsseldatei ist die Passphrase base64-kodiert. Für die
SQLCipher-Kommandozeile die Passphrase ausgeben und in `PRAGMA key` einsetzen:

```bash
base64 -d data/finance.key
```

Ein `sqlite3 data/finance.db` (ohne SQLCipher/Key) muss mit
`file is not a database` scheitern.

## 6. Sicherungen und Schlüssel

| Datei | Inhalt | Aufbewahrung |
|---|---|---|
| `finance.db` | verschlüsselte Datenbank | Volume + Sicherungen |
| `finance.key` | Passphrase (base64), Modus `0600` | **separat**, z. B. Passwortmanager |
| `finance-backup-*.db` | verschlüsselte Sicherungen | wie Datenbank |
| `finance.db.pre-upgrade-*` | alte **Klartext**-Datei | nur bis zur Verifikation |

- Schlüssel und Sicherungen gehören nicht auf dasselbe Medium; ein verlorener
  Schlüssel macht alle Sicherungen unbrauchbar.
- Automatische Sicherungen liegen standardmäßig unter `<DB-Verzeichnis>/backups`
  (`DATABASE_BACKUP_PATH`, `DATABASE_BACKUP_KEEP`).
- Ältere Sicherungen behalten das Passwort, mit dem sie erstellt wurden.

## 7. Passwort ändern

Auf `/einstellungen/datenbank` (nur für `ADMIN_EMAILS`, Sudo-Modus):

1. „Aktuelles Passwort“ = **Inhalt der Schlüsseldatei** (`cat finance.key`) oder
   die darin kodierte Passphrase.
2. Neues Passwort (mindestens 8 Zeichen) zweimal eingeben.

Die App schreibt den neuen Schlüssel atomar, führt `PRAGMA rekey` aus und startet
den Repo-Pool neu. Schlägt ein Schritt fehl, wird der alte Schlüssel
wiederhergestellt. Sicherungen von vor dem Wechsel benötigen weiterhin das alte
Passwort.

## 8. Fehlerbehebung

| Meldung / Symptom | Ursache | Lösung |
|---|---|---|
| `DATABASE_KEY_FILE is set, but this exqlite build was compiled without SQLCipher` | exqlite ohne SQLCipher gebaut | Abschnitt 2 ausführen bzw. Image mit `--build-arg SQLCIPHER=1` bauen |
| `file is not a database` beim Start | falscher Schlüssel oder Klartext-Datei mit Key geöffnet | Schlüsseldatei prüfen; Konvertierung über `Finance.Release.migrate()` laufen lassen |
| `Die Datenbank konnte mit dem gespeicherten Schlüssel nicht gelesen werden.` | Schlüsseldatei passt nicht zur Datei | richtige Schlüsseldatei einsetzen; nicht manuell ändern |
| Wartungsseite zeigt „nicht aktiv“, Passwortwechsel meldet „Die Datenbank ist nicht verschlüsselt“ | `DATABASE_KEY_FILE` nicht gesetzt oder noch nicht konvertiert | Variable setzen, Container neu starten |
| Start bricht nach Passwortwechsel ab | Schlüsseldatei und Datenbank passen nicht zusammen | Backup der Schlüsseldatei zurückspielen; Rotation nur über die Wartungsseite |

## 9. Verschlüsselung wieder entfernen

Ein automatisierter Weg zurück ist nicht implementiert. Soll die Datenbank
wieder im Klartext laufen, muss sie bewusst exportiert werden (z. B. mit
`sqlcipher_export` in eine neue Datei), `DATABASE_KEY_FILE` entfernt und die
exportierte Datei als `DATABASE_PATH` eingesetzt werden. Vorher vollständige
Sicherung anlegen.
