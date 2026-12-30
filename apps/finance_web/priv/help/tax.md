# Steuern

Hier siehst du eine Schätzung der Abgeltungsteuer eines Jahres auf realisierte Gewinne, Dividenden, Ausschüttungen und Zinsen aus deinen Depots und Konten. Das ist eine Schätzung, keine Steuerberatung.

## Was du hier siehst

- **Jahre:** oben wählst du das Steuerjahr. Angeboten werden das laufende Jahr und alle Jahre mit Verkäufen oder Erträgen.
- **Kapitalerträge nach Verrechnung**, **Sparer-Pauschbetrag genutzt** und **Geschätzte Steuer:** die wichtigsten Zahlen des Jahres.
- **Freistellungsaufträge je Depot:** wie viel jedes Depot im Jahr erwirtschaftet hat, verglichen mit seinem Freistellungsauftrag.
- **Aktien** und **Fonds und Sonstiges:** die beiden Verlusttöpfe mit Gewinnen, Verlusten und **Saldo inkl. Vortrag**.
- **Steuer:** steuerpflichtiger Betrag, **Abgeltungsteuer**, **Solidaritätszuschlag**, **Kirchensteuer** und was auf Zinsen und Dividenden schon einbehalten wurde.
- **Verlustvortrag ins Folgejahr:** Verluste, die ins nächste Jahr übertragen werden.
- **Verkäufe** und **Zinsen, Dividenden und Ausschüttungen:** die einzelnen Vorgänge des Jahres.
- **Absetzbare Ausgaben:** je Steuerposten (z. B. Spenden, Handwerkerleistungen) die Summe der Buchungen aus den zugeordneten Kategorien im Jahr. Erstattungen werden abgezogen. Ein Klick auf den Posten zeigt die einzelnen Buchungen.

## So geht's

- **Verkauf simulieren:** Unter **Verkauf simulieren** **Position** und **Stück** wählen, optional einen **Kurs**, dann **Berechnen**. Du siehst den **Gewinn nach FIFO**, die **Zusätzliche Steuer** für das laufende Jahr, den **Erlös nach Steuer** und welche Kauflose verkauft würden. Gespeichert wird nichts; Gebühren sind nicht berücksichtigt.
- **Jahr exportieren:** **XLSX** lädt eine Arbeitsmappe mit den Blättern **Übersicht**, **Kapitalerträge** und **Absetzbare Ausgaben**, **CSV** dieselben Zeilen in einer Tabelle. Exportiert wird das gewählte Jahr.
- **Kategorien Steuerposten zuordnen:** In den [Steuereinstellungen](/einstellungen/steuern) unter **Absetzbare Ausgaben** wählst du für jede Kategorie einen Posten.
- **Einstellungen ändern:** **Einstellungen** führt zu den [Steuereinstellungen](/einstellungen/steuern). Dort legst du Zusammenveranlagung, Kirchensteuer, Freistellungsaufträge und die Fondsart fest.

## Begriffe

- **Sparer-Pauschbetrag:** steuerfreier Betrag pro Jahr, 1.000 €, bei Zusammenveranlagung 2.000 €. Er wird von den Kapitalerträgen nach Verrechnung abgezogen.
- **Freistellungsauftrag:** der Teil des Pauschbetrags, den du einer Bank zuweist. Jede Bank verrechnet nur ihre eigenen Erträge; liegen sie darüber, behält die Bank Steuer ein.
- **Verlusttöpfe:** Aktienverluste werden nur mit Aktiengewinnen verrechnet. Verluste aus Fonds und Sonstigem mindern dagegen alle Kapitalerträge, auch Aktiengewinne.
- **Teilfreistellung:** bei Fonds bleibt ein Teil steuerfrei, 30 % bei Aktienfonds und 15 % bei Mischfonds. Das gilt für Gewinne, Verluste und Ausschüttungen. Fonds ohne Angabe gelten als Aktienfonds.
- **Abgeltungsteuer:** 25 % auf den steuerpflichtigen Betrag, dazu 5,5 % Solidaritätszuschlag auf die Steuer. Mit Kirchensteuer (8 % oder 9 %) sinkt die Abgeltungsteuer etwas, die Kirchensteuer kommt hinzu.
- **FIFO:** verkauft werden immer zuerst die ältesten Stücke; ihr Einstand bestimmt den Gewinn.
- **geschätzt / unbekannt:** Stücke aus der Zeit vor der Broker-Historie bekommen einen geschätzten Einstand aus dem heutigen Einstandskurs. Verkäufe ohne bekannten Einstand oder Wechselkurs fehlen in der Schätzung; ein Hinweis nennt ihre Zahl.

## Tipps

- Deutsche Banken behalten die Steuer meist selbst ein. Die Anlage KAP brauchst du vor allem bei ausländischen Brokern oder um Verluste und Pauschbetrag über mehrere Banken zu verrechnen.
- Zinsen, Dividenden und Ausschüttungen auf Konten werden beim Abruf erkannt, am Buchungstext oder an einem per Regel gesetzten Tag wie `steuer:zinsen`, `steuer:dividende` oder `steuer:ausschuettung`.
- Verluste aus früheren Jahren fließen automatisch als Vortrag in spätere Jahre ein.
- Die absetzbaren Ausgaben sind einfache Summen deiner Buchungen. Höchstbeträge, bei Handwerkerrechnungen nur der Lohnanteil und die nötigen Belege prüfst du selbst.
