# Konten

Hier verwaltest du deine Bankkonten, ordnest sie in Gruppen und steuerst die Bankverbindungen, über die Salden und Umsätze abgerufen werden.

## Was du hier siehst

- **Summe aktueller Salden:** alle Konten zusammen, je Währung getrennt.
- **Kontoliste:** Gruppen mit ihrer Saldensumme, darunter die Konten mit Typ, Bank, IBAN, Anzahl der Buchungen und aktuellem Saldo. Geschlossene Konten sind blass und als **geschlossen** markiert.
- **Saldo … · Datum** unter einem Betrag: der Saldo laut Bank bzw. dein Startsaldo, falls er vom errechneten aktuellen Saldo abweicht.
- **Bankverbindungen:** je Bank eine Karte mit Status, Anzahl Konten, letzter Synchronisation, ggf. Ablauf der Einwilligung und der letzten Fehlermeldung.

## So geht's

- **Bank verbinden:** **Bank verbinden** startet den Einrichtungsassistenten. Dort legst du auch ein Offline-Konto ohne Bankanbindung an.
- **Konto bearbeiten:** mit der Maus über die Zeile fahren (am Handy antippen) und **Bearbeiten**. Hier änderst du Name, Kontotyp, IBAN, Gruppe, Bank, Saldo und Stichtag, Icon und Sortierung.
- **Konto schließen:** beim Bearbeiten **Konto geschlossen** anhaken. Es bleibt erhalten, zählt aber nicht mehr zum Gesamtvermögen.
- **Konto löschen:** **Löschen** entfernt das Konto samt allen seinen Buchungen.
- **Gruppe anlegen:** **Gruppe** oben, Name und optional **Übergeordnete Gruppe** wählen. Konten ordnest du über das Feld **Gruppe** beim Bearbeiten zu.
- **Gruppe auf- oder zuklappen:** Klick auf den Gruppennamen. Der Zustand bleibt gespeichert.
- **Gruppe löschen:** Untergruppen und Konten rücken eine Ebene nach oben.
- **Umsätze abrufen:** **Jetzt synchronisieren** auf der Karte der Bank. Bei FinTS holt **Historie (360 Tage)** ältere Umsätze, soweit die Bank sie liefert.
- **Freigabe:** verlangt die Bank PIN oder TAN, erscheint ein Dialog. Bei App-Freigabe bestätigst du in deiner Banking-App.
- **Einwilligung erneuern:** **Erneut verbinden**, wenn eine Verbindung abgelaufen ist oder bald abläuft.
- **Verbindung trennen:** **Trennen** beendet den Abruf. Konten und Buchungen bleiben erhalten.
- **Ungezuordnete Buchungen:** gibt es importierte Buchungen ohne Konto, erscheint ein Hinweis. **Buchungen zuordnen** an einem Konto übergibt alle auf einmal diesem Konto.

## Begriffe

- **Aktueller Saldo:** Saldo zum Stichtag plus alle Buchungen nach dem Stichtag. Ohne Stichtag zählen alle Buchungen. So kannst du einen Kontostand jederzeit von Hand auf den neuesten Stand bringen.
- **FinTS:** das deutsche Online-Banking-Verfahren, über das die App direkt mit deiner Bank spricht.
- **Einwilligung:** bei PSD2-Verbindungen gibst du der App für eine begrenzte Zeit Zugriff. Danach musst du sie erneuern.
- **PIN vergessen:** die FinTS-PIN wird bis zu 24 Stunden im Arbeitsspeicher gehalten, damit du sie nicht bei jedem Abruf neu eingeben musst. Der Knopf löscht sie sofort. Nach einem Neustart fragt die App wieder; speicherst du die PIN in deinem Passwort-Manager, füllt er das Feld aus – er erkennt die Bank am FinTS-Anmeldenamen, der im Dialog über dem PIN-Feld steht.

## Tipps

- **s** startet den Abruf für alle Verbindungen, die ohne PIN oder TAN auskommen.
- Ein Klick auf ein Konto in der [Übersicht](/dashboard) zeigt dessen Umsätze.
- Depots verwaltest du unter [Depots](/depots).
- **g k** öffnet diese Seite von überall, **?** zeigt alle Tastenkürzel.
