# Abos

Diese Seite erkennt wiederkehrende Buchungen automatisch aus deinen Umsätzen der letzten 18 Monate, etwa Streaming, Versicherungen, Miete oder Gehalt. Du musst nichts anlegen.

## Was du hier siehst

- **Monatliche Ausgaben**, **Monatliche Einnahmen** und **Netto pro Monat:** Summen aller aktiven Abos, umgerechnet auf einen Monat.
- Ein Hinweis **überfällig** unter den Einnahmen bedeutet: Eine regelmäßige Einnahme ist ausgeblieben. Das kann an fehlenden Daten liegen oder an einem echten Problem.
- **Die Liste aktiver Abos:** Name, Rhythmus, Anzahl Buchungen, letzte Buchung, nächster erwarteter Termin und Stabilität. Rechts steht der Betrag **je Buchung**, bei nicht-monatlichen Abos zusätzlich der Monatswert.
- **Gekündigte / inaktive Buchungen:** eingeklappt und abgeblendet am Ende der Liste.
- **Verworfene Buchungen:** Einträge, die du ausgeblendet hast.

## So geht's

- **Buchungen ansehen:** Klick auf den Namen öffnet die passenden Transaktionen.
- **Abo ausblenden:** Fahr über die Zeile und klick auf **verwerfen**. Der Empfänger wird dann nicht mehr erkannt.
- **Wieder einblenden:** Unter **verworfene Buchungen anzeigen** auf **wiederherstellen** klicken.

## Begriffe

- **Erkennung:** Buchungen werden nach Empfänger gruppiert, SEPA-Lastschriften nach Gläubiger-IBAN. Ein Abo entsteht, wenn der Abstand zwischen den Buchungen einem Rhythmus entspricht (alle 2 Wochen, monatlich, quartalsweise, halbjährlich, jährlich) und die Beträge höchstens 25 % vom Median abweichen. Nötig sind mindestens 3 Buchungen, bei halbjährlich und jährlich 2.
- **Ausreißer:** Einzelne stark abweichende Buchungen (z. B. Weihnachtsgeld, Jahresabrechnung) werden ignoriert, damit sie das Muster nicht zerstören. Abweichungen bis 30 % zählen nie als Ausreißer.
- **Stabilität:** **Sehr stabil** heißt weniger als 2 % Schwankung, **Stabil** unter 10 %, **Schwankend** 10 bis 25 %.
- **Preisänderung:** Die letzte Buchung weicht um mehr als 10 % vom bisherigen Median ab.
- **Gekündigt:** Seit der letzten Buchung ist mehr als das 1,5-Fache des üblichen Abstands vergangen. Stichtag ist die letzte importierte Buchung, nicht das heutige Datum.
- **Monatswert:** Betrag je Buchung, umgerechnet auf einen Monat. Nur aktive Abos fließen in die Summen oben ein.

## Tipps

- Liegt deine letzte importierte Buchung mehr als 14 Tage zurück, erscheint oben ein Hinweis. Nach einem Import können Abos, die als gekündigt markiert sind, wieder aktiv werden.
- Für Zahlungen, deren Empfängertext schwankt oder deren Preis du verfolgen willst, lege besser einen [Vertrag](/contracts) an.
- Aktive Abos fließen in die [Liquidität](/liquiditaet)-Prognose ein.
