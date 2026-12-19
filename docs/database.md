# Datenbank: Sicherung, Wartung, Verschlüsselung

Abbildung von Spezifikation 8.11 `[B]` Datenbank auf die Web-App.

## Wartungsseite

`/einstellungen/datenbank` (Link in den Account-Einstellungen) bietet:

- manuelle Sicherung und Download aller Sicherungen
- Schnellprüfung (`PRAGMA quick_check`) und vollständige Prüfung
  (`PRAGMA integrity_check`)
- Reparatur/Neuaufbau (`REINDEX` + `VACUUM`)
- Passwortwechsel der Datenbankverschlüsselung
- Anzeige der aktuellen Schema-Version

Die Seite enthält Daten **aller** Benutzer. In Produktion ist sie deshalb nur
für die Adressen in `ADMIN_EMAILS` sichtbar; ohne die Variable ist sie
deaktiviert. In Dev/Test ist sie für alle angemeldeten Benutzer offen.

## Sicherungen

```bash
DATABASE_BACKUP_PATH=/app/data/backups   # Default: <DB-Verzeichnis>/backups
DATABASE_BACKUP_KEEP=7                   # nur automatische Sicherungen
```

- Manuell: Button „Backup jetzt erstellen“ → `finance-backup-manual-<Zeit>.db`
- Automatisch: Oban-Cron täglich 03:00 → `finance-backup-auto-<Zeit>.db`
- Die Sicherung wird über `VACUUM INTO` (unverschlüsselt) bzw.
  `sqlcipher_export` (verschlüsselt) erzeugt und anschließend auf Integrität
  geprüft. Bei aktivierter Verschlüsselung wird zusätzlich geprüft, dass die
  Sicherung **nicht** ohne Schlüssel lesbar ist.
- Dateien werden mit Modus `0600` angelegt.
- Automatische Sicherungen werden auf die neuesten `DATABASE_BACKUP_KEEP`
  Stück begrenzt. Manuelle Sicherungen werden nie automatisch gelöscht.
- Die automatische Sicherung spiegelt danach die Kontoauszug-PDFs
  (`STATEMENTS_DIR`) nach `<Backup-Verzeichnis>/statements`. Bereits
  gespiegelte Dateien mit gleicher Größe werden übersprungen; in der App
  gelöschte Auszüge bleiben im Spiegel.
- Nach einem Passwortwechsel bleiben ältere Sicherungen mit dem bisherigen
  Passwort verschlüsselt.

## Integrität und Reparatur

Die Prüfungen laufen auf einer eigenen Verbindung zur Datei und belegen keine
Anwendungssession. Die Reparatur baut Indizes neu auf und schreibt die Datei
neu; sie kann keine physisch beschädigten Seiten rekonstruieren. Dafür muss
eine Sicherung zurückgespielt werden.

## Schema-Upgrade mit temporärer Datenbank

`Finance.Release.migrate()` (Start des Containers/Release) arbeitet nicht
direkt auf der produktiven Datei. Der Aufwand entsteht nur, wenn
Migrationen ausstehen oder eine unverschlüsselte Datei bei gesetztem
`DATABASE_KEY_FILE` konvertiert werden muss; sonst ist der Aufruf ein No-op.

1. Kopie der Datenbank nach `<db>.upgrade-<n>` (bei Verschlüsselung als
   verschlüsselte Kopie mit demselben Schlüssel)
2. Migrationen auf der Kopie
3. vollständiger `integrity_check`
4. atomarer Austausch; die bisherige Datei bleibt als
   `<db>.pre-upgrade-<Zeitstempel>` (inklusive `-wal`/`-shm`) liegen
5. bei einem Fehler bleibt die produktive Datei unverändert

## Verschlüsselung (SQLCipher, opt-in)

Die Datenbank ist standardmäßig unverschlüsselt. Verschlüsselung wird über
`DATABASE_KEY_FILE` aktiviert und erfordert einen exqlite-Build gegen
SQLCipher. Die vollständige Schritt-für-Schritt-Anleitung inklusive
Konvertierung, Docker-Build und Schlüsselverwaltung steht in
[sqlcipher.md](sqlcipher.md).

### Build

Lokal (macOS):

```bash
brew install sqlcipher
export EXQLITE_USE_SYSTEM=1
export EXQLITE_SYSTEM_CFLAGS="-I$(brew --prefix sqlcipher)/include/sqlcipher"
export EXQLITE_SYSTEM_LDFLAGS="-L$(brew --prefix sqlcipher)/lib -lsqlcipher"
mix deps.compile exqlite --force
```

Docker:

```bash
docker build --build-arg SQLCIPHER=1 ...
```

Ohne SQLCipher-Build startet die Anwendung mit gesetztem
`DATABASE_KEY_FILE` nicht (klare Fehlermeldung statt stiller
Unverschlüsselung).

### Aktivierung

```bash
DATABASE_KEY_FILE=/app/data/finance.key
```

- Beim ersten Start wird die Schlüsseldatei mit Modus `0600` erzeugt.
- `Finance.Release.migrate()` konvertiert eine vorhandene unverschlüsselte
  Datenbank beim Start in eine verschlüsselte Kopie; die alte Datei bleibt als
  `.pre-upgrade-*` erhalten.
- Die Schlüsseldatei enthält die Passphrase base64-kodiert. Sie gehört auf
  dasselbe Volume wie die Datenbank (oder in ein separates Secret-Volume) und
  muss zusammen mit der Datenbank gesichert werden.

### Passwort ändern

Als aktuelles Passwort dient der Inhalt der Schlüsseldatei
(`cat finance.key`) oder der darin base64-kodierte Schlüssel.

Die Wartungsseite schreibt den neuen Schlüssel atomar, führt `PRAGMA rekey`
auf einer eigenen Verbindung aus und startet den Repo-Pool neu. Schlägt ein
Schritt fehl, wird der alte Schlüssel wiederhergestellt. Der Wechsel ist nur
möglich, wenn die Verschlüsselung aktiv und SQLCipher verfügbar ist.

## Environment

| Variable | Bedeutung | Default |
|---|---|---|
| `DATABASE_PATH` | SQLite-Datei | erforderlich in Prod |
| `DATABASE_KEY_FILE` | aktiviert SQLCipher; Pfad zur Schlüsseldatei | – |
| `DATABASE_BACKUP_PATH` | Ablage der Sicherungen | `<DB-Verzeichnis>/backups` |
| `DATABASE_BACKUP_KEEP` | Anzahl automatischer Sicherungen | `7` |
| `ADMIN_EMAILS` | Zugriff auf die Wartungsseite | leer = deaktiviert |
