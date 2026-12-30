# Zahlungen

Hier bereitest du SEPA-Überweisungen und Umbuchungen zwischen deinen eigenen Konten vor und schickst sie zur Freigabe an die Bank. Ausgeführt wird nichts ohne deine Freigabe bei der Bank.

## Was du hier siehst

- **Ausgangskorb:** deine Entwürfe mit Anzahl und Gesamtsumme. Sie bleiben lokal gespeichert, bis du sie sendest.
- **Gesendet:** bereits an die Bank übergebene Zahlungen mit Status, Zeitpunkt, Konto und Art. Ein Hinweis **Sammelauftrag** zeigt, dass die Zahlung zusammen mit anderen freigegeben wurde.
- Die Reiter oben führen zu [Vorlagen](/payments/templates), [Daueraufträge](/payments/standing-orders), [Lastschriften](/payments/direct-debits), [Mandate](/payments/mandates) und [Empfänger](/payments/recipients).

## So geht's

- **Überweisung anlegen:** Klick auf **+ Überweisung**, Auftraggeberkonto wählen, Empfänger, IBAN, Betrag und Verwendungszweck eintragen. Bei **Art** wählst du zwischen normaler SEPA-Überweisung und SEPA-Instant.
- **Gespeicherten Empfänger nutzen:** Beim Tippen des Namens schlägt das Feld **Empfänger** deine gespeicherten Empfänger vor; IBAN und BIC werden dann ergänzt, solange noch keine IBAN eingetragen ist.
- **Bankverbindung einfügen (SmartPaste):** Kopiere die Bankverbindung einer Rechnung, z. B. aus dem PDF, und klicke im Formular auf **Einfügen aus Zwischenablage**. Empfänger, IBAN, BIC, Betrag und Verwendungszweck werden übernommen, soweit sie im Text stehen. Die übrigen Felder bleiben, wie sie sind. Erkannt werden Zeilen wie `IBAN: …`, `Empfänger: …` oder `Verwendungszweck: …`; die IBAN wird anhand ihrer Prüfziffer geprüft. Statt des Buttons geht auch ⌘V bzw. Strg+V, solange kein Eingabefeld ausgewählt ist.
- **Vorlage verwenden:** Im Formular über **Vorlage übernehmen …** eine Vorlage auswählen, die Felder werden vorausgefüllt.
- **Umbuchung anlegen:** **+ Umbuchung** wählen, Auftraggeberkonto und **Zielkonto** angeben. Diese Option gibt es nur, wenn du mehrere eigene Konten hast.
- **Später senden:** **In den Ausgangskorb** speichert die Zahlung als Entwurf.
- **Sofort senden:** **Sofort zur Bankfreigabe** schickt die Zahlung direkt an die Bank.
- **Entwürfe senden:** Im Ausgangskorb die gewünschten Entwürfe anhaken und **Ausgewählte senden** klicken. Mit dem Stift bearbeitest du einen Entwurf, mit dem Papierkorb löschst du ihn.
- **Freigeben:** Je nach Bankverbindung wirst du zur Freigabeseite der Bank weitergeleitet oder es erscheint ein Dialog für **PIN/TAN**. Gibst du in der Banking-App frei, kannst du das Feld leer lassen und **Bestätigen** klicken.
- **Status prüfen oder stornieren:** Bei noch nicht abgeschlossenen Zahlungen bieten manche Bankverbindungen **Status aktualisieren** und **Stornieren** an.
- **Terminüberweisung löschen:** Eine FinTS-Terminüberweisung, deren Ausführungsdatum noch in der Zukunft liegt, löschst du unter **Gesendet** mit **Löschen**. Dafür ist eine TAN-Freigabe nötig; danach steht sie auf **Storniert**.
- **Terminüberweisung ändern:** Mit **Ändern** passt du Betrag, Ausführungsdatum und Verwendungszweck an. Die Bank prüft den Empfänger erneut und verlangt eine TAN. Den Empfänger selbst kannst du nicht ändern; lösche dafür die Überweisung und lege sie neu an.
- **Gerade gesendet?** Die Bank nimmt eine neue Terminüberweisung erst nach einigen Minuten in ihre Liste auf. Vorher findet die App sie zum Ändern oder Löschen nicht; versuche es dann etwas später noch einmal.

## Begriffe

- **Entwurf:** eine gespeicherte, noch nicht gesendete Zahlung. Der Betrag wird vorher nicht reserviert.
- **Sammelauftrag:** Mehrere Entwürfe vom selben Konto werden mit einer einzigen Freigabe gesendet. Über FinTS geht das nicht; dort sendest du Entwürfe einzeln.
- **Namensabgleich:** Kennt die Bank für die IBAN einen anderen Namen als den eingetragenen, erscheint dieser Dialog. Prüfe den Empfänger; **Trotzdem freigeben** sendet die Zahlung, **Abbrechen** stoppt sie.
- **Ausführung am:** optionales Datum, an dem die Bank die Zahlung ausführen soll. Bei FinTS-Konten wird daraus eine Terminüberweisung, wenn das Datum nach heute liegt; heute oder ein vergangenes Datum führt die Bank sofort aus. Echtzeitüberweisungen lassen sich nicht terminieren.

## Tipps

- **u** öffnet von überall eine neue Überweisung, **g z** springt zu Zahlungen.
- Welcher Button im Formular der Standard ist (Enter), stellst du unter [Einstellungen → Zahlungen](/einstellungen/zahlungen) mit **Zahlungen standardmäßig im Ausgangskorb speichern** ein.
- Für Überweisungen brauchst du ein Konto mit aktiver Bankverbindung und IBAN; importierte Konten ohne Verbindung eignen sich nicht als Auftraggeberkonto.
