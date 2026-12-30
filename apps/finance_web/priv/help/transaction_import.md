# Datei-Import

Hier lädst du Umsätze aus einer Datei in die App, zum Beispiel einen Export deiner Bank oder aus einem anderen Finanzprogramm.

## Was du hier siehst

- **Direkt aus MoneyMoney umziehen:** Hinweis mit Link zu **MoneyMoney-Datenbank importieren**, falls du deine komplette MoneyMoney-Datenbank übernehmen willst.
- **Zielkonto:** optional; die importierten Buchungen werden diesem Konto zugewiesen. Hast du nur ein Konto, ist es schon ausgewählt.
- **Upload-Feld:** zum Auswählen oder Hineinziehen einer Datei.
- **Ergebnis:** nach dem Import die Zahl der importierten Zeilen, das erkannte Format und gegebenenfalls die **Übersprungenen Zeilen** mit Zeilennummer und Grund.

## So geht's

- Wähle optional das **Zielkonto**.
- Ziehe die Datei in das Feld **Datei auswählen oder hierher ziehen** oder klicke darauf. Mit dem × entfernst du sie wieder.
- Klicke auf **Importieren**.
- Mit **Importierte Transaktionen ansehen** wechselst du zu den [Transaktionen](/transactions).

## Begriffe

- **Formate:** CSV von DKB, Hibiscus und MoneyMoney, PayPal-Aktivitäten (CSV), der Verlauf der Crypto.com-Karte (CSV), MoneyMoney-Exporte als plist (Umsätze, Konten, Depot oder Kategorien), QIF, OFX/QFX, MT940 sowie camt.052 und camt.053 als XML.
- **Formaterkennung:** die App erkennt das Format zuerst an der Dateiendung, sonst am Inhalt. Du musst es nicht auswählen.
- **Bereits vorhanden, übersprungen:** Umsätze aus der Datei, die schon in der App sind. Sie werden nicht doppelt angelegt.
- **Fehlerhafte Zeilen:** Zeilen, die nicht gelesen oder nicht gespeichert werden konnten. Der Grund steht jeweils dahinter.

## Tipps

- Es geht eine Datei auf einmal, höchstens 5 MB groß.
- Umsätze, die schon vorhanden sind, legt ein erneuter Import nicht noch einmal an. Du kannst also überlappende Zeiträume importieren.
- Wähle das **Zielkonto** möglichst immer. Ohne Konto landen die Buchungen ohne Kontozuordnung in der App.
- Bringt die Datei Kategorien mit, werden sie übernommen; alle anderen Umsätze laufen anschließend durch deine [Regeln](/rules).
- Noch kein Konto angelegt? Über **Jetzt Konto anlegen** kommst du zu den [Konten](/accounts).
