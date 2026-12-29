# Datenbank & Sicherung

Hier sicherst, prüfst und reparierst du die Datenbank und änderst ihr Passwort. Die Seite ist nur für Administratoren; alle Aktionen betreffen die Daten aller Benutzer dieser Instanz.

## Was du hier siehst

- **Sicherung:** die vorhandenen Backups mit Art (automatisch oder manuell), Größe und Zeitpunkt.
- **Integrität:** zwei Prüfungen, ob die Datenbank in Ordnung ist.
- **Reparatur:** ein Neuaufbau der Datenbankdatei.
- **Verschlüsselung:** ob die Datenbank verschlüsselt ist (**aktiv** oder **nicht aktiv**).
- **Schema:** die aktuelle Version des Datenbankschemas.

## So geht's

- **Backup erstellen:** **Backup jetzt erstellen** legt sofort eine manuelle Sicherung an.
- **Backup herunterladen:** **Herunterladen** neben einer Sicherung lädt die Datei auf deinen Rechner.
- **Datenbank prüfen:** **Schnellprüfung** prüft die Struktur, **Vollständige Prüfung** zusätzlich alle Inhalte. Das Ergebnis erscheint darunter.
- **Reparieren:** **Datenbank neu aufbauen** baut die Indizes neu auf und schreibt die Datei neu. Das kann bei großen Datenbanken dauern.
- **Passwort ändern:** Bei aktiver Verschlüsselung **Aktuelles Passwort**, **Neues Passwort** (mindestens 8 Zeichen) und **Neues Passwort bestätigen** eingeben, dann **Passwort ändern**.

## Begriffe

- **Automatische Sicherung:** läuft täglich um 03:00 Uhr (UTC). Nur die neuesten automatischen Sicherungen bleiben erhalten, wie viele, steht unter der Liste; manuelle Sicherungen werden nie automatisch gelöscht.
- **Aktuelles Passwort:** der Inhalt der Schlüsseldatei der Datenbank.
- **Schema-Upgrade:** läuft beim Start der Anwendung automatisch, auf einer Kopie mit Integritätsprüfung; die bisherige Datei bleibt als Sicherung erhalten.

## Tipps

- Sicherungen sind mit dem Passwort verschlüsselt, das beim Erstellen galt. Nach einer Passwortänderung brauchst du für ältere Sicherungen weiterhin das alte Passwort, also bewahre es auf.
- Die Reparatur ersetzt keine Sicherung: Meldet die Prüfung beschädigte Daten, ist ein Backup der sichere Weg.
- Lade regelmäßig ein Backup herunter, damit eine Kopie auch außerhalb des Servers liegt.
- Zurück geht es über die [Einstellungen](/einstellungen).
