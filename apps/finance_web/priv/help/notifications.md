# Benachrichtigungen

Hier legst du fest, was dir Finance per Telegram meldet.

## Was du hier siehst

- **Meldungen:** die Arten von Hinweisen, die du ein- oder ausschalten kannst.
- **Reserve:** die Schwelle für die Liquiditätswarnung.
- **Kündigungsfristen:** wie viele Tage vor einer Frist du erinnert wirst.
- **Zustellung prüfen:** ein Test, ob Nachrichten bei dir ankommen.
- **Verlauf:** wie viele Meldungen schon verschickt wurden.

## So geht's

- **Meldungen wählen:** Hake unter **Meldungen** an, was du bekommen möchtest – **Budget überschritten**, **Anomalien (Kategorie oder einzelne Buchung)**, **Neues Abo, Preisänderung oder neuer regelmäßiger Eingang**, **Liquidität fällt unter die Reserve** oder **Kündigungsfrist eines Vertrags naht** – und klicke **Speichern**.
- **Reserve festlegen:** Trage unter **Schwelle in Euro** den Betrag ein, unter den der vorhergesagte Kontostand nicht fallen soll, und **Speichern**. 0 € heißt „nicht ins Minus“.
- **Erinnerung an Kündigungsfristen:** Trage unter **Tage vorher erinnern** ein, wie früh du vor einer Frist Bescheid bekommen möchtest (Standard 30), und **Speichern**. Die Fristen selbst trägst du bei den [Verträgen](/contracts) ein.
- **Zustellung testen:** **Testnachricht senden**. Kommt nichts an, prüfe Bot-Token und Chat-ID unter [Einstellungen › Benachrichtigungen](/einstellungen/benachrichtigungen).
- **Alles erneut melden:** **Verlauf zurücksetzen** löscht die Liste der verschickten Meldungen. Beim nächsten Import wird alles, was gerade zutrifft, noch einmal gemeldet.

## Begriffe

- **Anomalie:** eine Kategorie mit auffällig hohen Ausgaben oder eine einzelne Buchung, die deutlich über dem üblichen Betrag liegt – dieselben Hinweise wie unter **Aufgefallen** in den [Auswertungen](/reports).
- **Reserve:** die Untergrenze für den vorhergesagten Tiefpunkt deines Kontostands. Dieselbe Schwelle erscheint als Linie in der [Liquidität](/liquiditaet).

## Tipps

- Geprüft wird nach jedem Import, nicht zu festen Uhrzeiten. Ausnahme sind die Kündigungsfristen: Sie werden jeden Morgen geprüft, weil eine Frist auch ohne neue Buchungen näher rückt.
- Jede Meldung geht genau einmal raus; Wiederholungen gibt es erst nach **Verlauf zurücksetzen**.
