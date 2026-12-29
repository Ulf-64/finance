# MoneyMoney-Datenbank importieren

Hier ziehst du mit einer einzigen Datei aus MoneyMoney um: Konten, Kategorien, Regeln, Umsätze, Splits, Depots und Empfänger werden übernommen.

## Was du hier siehst

- **Was wird importiert?:** welche Daten übernommen werden und welche nicht.
- **Upload-Feld:** für die MoneyMoney-Datenbankdatei.
- **MoneyMoney-Datenbankpasswort:** nur nötig, wenn deine Datenbank verschlüsselt ist.
- **Ergebnis:** nach dem Import die Zahl der **Umsätze importiert**, die MoneyMoney-Schema-Version, Split-Teile und übersprungene Umsätze, dazu Kacheln für **Konten**, **Depots**, **Kategorien**, **Regeln**, **Kontogruppen**, **Kategoriegruppen**, **Positionen** und **Empfänger**.
- **Hinweise** und **Nicht übernommene Datensätze:** was fehlt oder nicht gespeichert werden konnte.

## So geht's

- Lege eine Kopie von `MoneyMoney.sqlite` oder `MoneyMoney-Backup.sqlite` in das Feld **MoneyMoney-Datenbank auswählen** oder klicke darauf.
- Ist die Datenbank verschlüsselt, gib das **MoneyMoney-Datenbankpasswort** ein.
- Klicke auf **Import starten**. Bei großen Datenbanken dauert das eine Weile; ein Hinweis zeigt, dass der Import läuft.
- Danach führen **Umsätze ansehen** und **Konten ansehen** zu den [Transaktionen](/transactions) und [Konten](/accounts).

## Begriffe

- **Übernommen:** Konten und Kontogruppen, Kategorien und Regeln, Umsätze mit Splitbuchungen, Depots und Wertpapiere sowie Empfänger.
- **Nicht übernommen:** Budgets, Kontoauszug-PDFs, Zahlungen und Vorlagen sowie PINs und Bankzugangsdaten.
- **Salden:** stammen aus der Saldo-Kurve von MoneyMoney. Fehlt dort ein Saldo, rechnet die App mit Anfangssaldo plus Umsätzen.
- **bereits vorhanden oder ohne Konto:** Umsätze, die schon importiert waren oder keinem Konto zugeordnet werden konnten.

## Tipps

- Du kannst dieselbe Datenbank erneut importieren: Umsätze werden nicht doppelt angelegt, Konten, Depots, Kategorien und Positionen werden aktualisiert.
- Die Datei wird nur lesend geöffnet, darf höchstens 200 MB groß sein und muss auf .sqlite, .sqlite3 oder .db enden.
- Das Passwort wird nur für diesen Import verwendet und nicht gespeichert.
- Für andere Dateiformate wie CSV, OFX oder MT940 gibt es den [Datei-Import](/transactions/import).
