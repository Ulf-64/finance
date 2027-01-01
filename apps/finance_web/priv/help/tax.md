# Steuern

Hier siehst du eine Schätzung der Abgeltungsteuer eines Jahres auf realisierte Gewinne, Dividenden, Ausschüttungen, Vorabpauschalen und Zinsen aus deinen Depots und Konten. Das ist eine Schätzung, keine Steuerberatung.

## Was du hier siehst

- **Jahre:** oben wählst du das Steuerjahr. Angeboten werden das laufende Jahr und alle Jahre mit Verkäufen oder Erträgen.
- **Kapitalerträge nach Verrechnung**, **Sparer-Pauschbetrag genutzt** und **Geschätzte Steuer:** die wichtigsten Zahlen des Jahres.
- **Freistellungsaufträge je Depot:** wie viel jedes Depot im Jahr erwirtschaftet hat, verglichen mit seinem Freistellungsauftrag.
- **Aktien** und **Fonds und Sonstiges:** die beiden Verlusttöpfe mit Gewinnen, Verlusten und **Saldo inkl. Vortrag**.
- **Steuer:** steuerpflichtiger Betrag, **Abgeltungsteuer**, **Solidaritätszuschlag**, **Kirchensteuer** und was auf Zinsen und Dividenden schon einbehalten wurde.
- **Verlustvortrag ins Folgejahr:** Verluste, die ins nächste Jahr übertragen werden.
- **Verkäufe** und **Zinsen, Dividenden, Ausschüttungen und Vorabpauschalen:** die einzelnen Vorgänge des Jahres. Bei einem Fondsverkauf steht unter dem Gewinn, wie viel Vorabpauschale früherer Jahre abgezogen wurde.
- **Absetzbare Ausgaben:** je Steuerposten (z. B. Spenden, Handwerkerleistungen) die Summe der Buchungen aus den zugeordneten Kategorien im Jahr. Erstattungen werden abgezogen. Ein Klick auf den Posten zeigt die einzelnen Buchungen.

## So geht's

- **Verkauf simulieren:** Unter **Verkauf simulieren** **Position** und **Stück** wählen, optional einen **Kurs** und **Gebühren** (in der Währung der Position), dann **Berechnen**. Ohne Angabe gelten die Gebühren des letzten Verkaufs in diesem Depot, sonst keine. Die Gebühren mindern den Erlös und damit den Gewinn. Du siehst den **Gewinn nach FIFO**, die **Zusätzliche Steuer** für das laufende Jahr, den **Erlös nach Steuer**, die angesetzten Gebühren und welche Kauflose verkauft würden. Gespeichert wird nichts.
- **Jahr exportieren:** **XLSX** lädt eine Arbeitsmappe mit den Blättern **Übersicht**, **Kapitalerträge** und **Absetzbare Ausgaben**, **CSV** dieselben Zeilen in einer Tabelle. Exportiert wird das gewählte Jahr.
- **Kategorien Steuerposten zuordnen:** In den [Steuereinstellungen](/einstellungen/steuern) unter **Absetzbare Ausgaben** wählst du für jede Kategorie einen Posten.
- **Einstellungen ändern:** **Einstellungen** führt zu den [Steuereinstellungen](/einstellungen/steuern). Dort legst du Zusammenveranlagung, Kirchensteuer, Freistellungsaufträge und die Fondsart fest.

## Begriffe

- **Sparer-Pauschbetrag:** steuerfreier Betrag pro Jahr, 1.000 €, bei Zusammenveranlagung 2.000 €. Er wird von den Kapitalerträgen nach Verrechnung abgezogen.
- **Freistellungsauftrag:** der Teil des Pauschbetrags, den du einer Bank zuweist. Jede Bank verrechnet nur ihre eigenen Erträge; liegen sie darüber, behält die Bank Steuer ein.
- **Verlusttöpfe:** Aktienverluste werden nur mit Aktiengewinnen verrechnet. Verluste aus Fonds und Sonstigem mindern dagegen alle Kapitalerträge, auch Aktiengewinne.
- **Teilfreistellung:** bei Fonds bleibt ein Teil steuerfrei, 30 % bei Aktienfonds und 15 % bei Mischfonds. Das gilt für Gewinne, Verluste und Ausschüttungen. Fonds ohne Angabe gelten als Aktienfonds.
- **Abgeltungsteuer:** 25 % auf den steuerpflichtigen Betrag, dazu 5,5 % Solidaritätszuschlag auf die Steuer. Mit Kirchensteuer (8 % oder 9 %) sinkt die Abgeltungsteuer etwas, die Kirchensteuer kommt hinzu.
- **Vorabpauschale:** bei thesaurierenden oder wenig ausschüttenden Fonds wird jedes Jahr ein Mindestertrag versteuert: Kurs zum Jahresanfang × 70 % des Basiszinses (2026: 3,20 %), abzüglich der Ausschüttungen des Jahres und höchstens der Wertzuwachs des Jahres. Für Stücke, die im Lauf des Jahres gekauft wurden, sinkt sie um ein Zwölftel je vollem Monat vor dem Kauf. Sie gilt am ersten Werktag des Folgejahres als zugeflossen, die für 2026 also im Steuerjahr 2027, und bekommt die Teilfreistellung des Fonds. Beim späteren Verkauf mindert sie den Gewinn, damit nichts doppelt versteuert wird.
- **FIFO:** verkauft werden immer zuerst die ältesten Stücke; ihr Einstand bestimmt den Gewinn.
- **geschätzt / unbekannt:** Stücke aus der Zeit vor der Broker-Historie bekommen einen geschätzten Einstand aus dem heutigen Einstandskurs. Verkäufe ohne bekannten Einstand oder Wechselkurs fehlen in der Schätzung; ein Hinweis nennt ihre Zahl.

## Tipps

- Deutsche Banken behalten die Steuer meist selbst ein. Die Anlage KAP brauchst du vor allem bei ausländischen Brokern oder um Verluste und Pauschbetrag über mehrere Banken zu verrechnen.
- Zinsen, Dividenden und Ausschüttungen auf Konten werden beim Abruf erkannt, am Buchungstext oder an einem per Regel gesetzten Tag wie `steuer:zinsen`, `steuer:dividende` oder `steuer:ausschuettung`.
- Verluste aus früheren Jahren fließen automatisch als Vortrag in spätere Jahre ein.
- Für die Vorabpauschale braucht finance je Fonds den Kurs zum Jahresende. Fehlt einer, weist ein Hinweis darauf hin; du trägst ihn in den [Steuereinstellungen](/einstellungen/steuern) unter **Fondskurse zum Jahresende** ein.
- Stücke aus der Zeit vor der Broker-Historie zählen ab dem Kaufdatum der Position. Fehlt es, merkt sich finance den Tag, an dem die Position zum ersten Mal im Depot auftaucht. Kommt sie erst nach dem ersten Abruf des Depots hinzu, gilt dieser Tag als Kaufdatum. War sie schon beim ersten Abruf da, zählt sie ab Anfang jenes Jahres; ihre Vorabpauschale ist dann als **geschätzt** markiert.
- Die absetzbaren Ausgaben sind einfache Summen deiner Buchungen. Höchstbeträge, bei Handwerkerrechnungen nur der Lohnanteil und die nötigen Belege prüfst du selbst.
