# Lastschriften

Hier ziehst du selbst Geld per SEPA-Lastschrift ein, zum Beispiel Mieten oder Vereinsbeiträge. Die App sendet Lastschriften nicht an die Bank: Du sammelst Entwürfe und exportierst sie als pain.008-Datei, die du bei deiner Bank einreichst.

## Was du hier siehst

- **pain.008 importieren:** liest Mandate und Lastschriften aus einer vorhandenen pain.008-Datei ein.
- **pain.008 exportieren** mit Anzahl und Summe der offenen Entwürfe, sobald es Entwürfe gibt.
- **Die Liste deiner Lastschriften:** Zahlungspflichtiger, IBAN, Mandatsreferenz, Konto, Fälligkeit, Verwendungszweck, Betrag und Status **Entwurf** oder **Exportiert**.

## So geht's

- **Voraussetzung:** Du brauchst mindestens ein aktives Mandat. Lege es unter [Mandate](/payments/mandates) an oder importiere eine pain.008-Datei.
- **Lastschrift anlegen:** **+ Lastschrift** klicken, **Mandat** und **Auftraggeberkonto (Ziel des Einzugs)** wählen, **Betrag (€)**, **Fällig am** und **Verwendungszweck** eintragen, dann **Speichern**. Zahlungspflichtiger, IBAN und Mandatsdatum kommen aus dem Mandat.
- **Exportieren:** **pain.008 exportieren** lädt alle Entwürfe in einer XML-Datei herunter und markiert sie als **Exportiert**. Diese Datei reichst du bei deiner Bank ein.
- **Importieren:** Optional ein Auftraggeberkonto für den Fall wählen, dass die Datei keines deiner Konten nennt, die XML-Datei auswählen oder hineinziehen und **Importieren** klicken. Danach siehst du, wie viele Lastschriften und Mandate übernommen wurden und was bereits vorhanden war.
- **Bearbeiten oder löschen:** Stift bzw. Papierkorb, nur solange die Lastschrift ein Entwurf ist.

## Begriffe

- **pain.008:** das standardisierte XML-Format für SEPA-Lastschrift-Aufträge, das Banken zum Einreichen annehmen.
- **Sequenz:** Erstlastschrift (FRST), Folgelastschrift (RCUR), letzte Lastschrift (FNAL) oder Einmallastschrift (OOFF). Sie kommt aus dem Mandat; ändern kannst du sie dort.
- **End-to-End-Referenz (optional):** deine eigene Kennung für den Einzug, die mit der Zahlung mitläuft.

## Tipps

- Nach dem Export ist eine Lastschrift nicht mehr änderbar. Prüfe die Entwürfe also vorher.
- Ein Import sendet nichts an die Bank; die Einzüge entstehen nur als Entwürfe. Bereits vorhandene Einträge werden übersprungen.
- Mit einem inaktiven Mandat kannst du keine neuen Lastschriften anlegen.
