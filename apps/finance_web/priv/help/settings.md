# Einstellungen

Hier stellst du ein, wie sich diese Installation für dein Konto verhält. Die Einstellungen sind auf Tabs verteilt.

## Allgemein

Unter **Konten** schaltest du mit **Konten automatisch aktualisieren** ein, ob deine Bankverbindungen regelmäßig im Hintergrund abgeglichen werden. **Jetzt synchronisieren** an einer Verbindung funktioniert unabhängig davon. Mit **Speichern** übernehmen.

## Sicherheit

Unter **Sperren** legst du fest, wann die Ansicht gesperrt wird und erst nach Eingabe deines Passworts wieder aufgeht:

- **Nach Inaktivität sperren** mit **Minuten bis zur Sperre** (1 bis 1440).
- **Sperren, wenn das Fenster im Hintergrund ist** greift nach 30 Sekunden in einem ausgeblendeten oder nicht fokussierten Fenster.
- Beim Schließen des Fensters oder des letzten Tabs wird immer gesperrt.

Unter **MCP-Zugang** erzeugst du Tokens für MCP-Clients wie Claude Code. **Token erzeugen** gibt nur Lesezugriff; **Token mit Schreibzugriff** erlaubt zusätzlich z. B. Kategorien setzen, Regeln anlegen sowie Notizen und Tags ändern. Der Token wird nur einmal angezeigt, also gleich kopieren. **Widerrufen** entzieht einem Token den Zugriff; eine Passwortänderung widerruft alle Tokens.

## Zahlungen

- **Zahlungen standardmäßig im Ausgangskorb speichern:** neue Überweisungen bleiben zunächst lokal und lassen sich später senden. Ohne die Option ist „Sofort zur Bankfreigabe“ voreingestellt. Beides bleibt im Formular wählbar.
- **Vorlagen standardmäßig mit Doppelklick abschicken:** ein Doppelklick auf eine Vorlage öffnet die Zahlung direkt zur Bestätigung statt des bearbeitbaren Formulars.

## Steuern

Grundlage der Steuerschätzung für deine [Depots](/depots) – eine Schätzung, keine Steuerberatung.

- **Veranlagung:** **Zusammenveranlagt** (Sparer-Pauschbetrag 2.000 € statt 1.000 €) und **Kirchensteuer** (keine, 8 % oder 9 %).
- **Freistellungsaufträge:** wie viel vom Sparer-Pauschbetrag du welchem Depot freigegeben hast. Übersteigt die Summe den Pauschbetrag, erscheint eine Warnung.
- **Absetzbare Ausgaben:** ordne Kategorien einem Steuerposten zu, z. B. „Spenden“ den **Spenden und Mitgliedsbeiträgen**, und speichere mit **Steuerposten speichern**. Die Jahressummen und den Export findest du unter [Steuern](/depots/steuern).
- **Fondsklassen:** bestimmen die Teilfreistellung je Fonds oder ETF – Aktienfonds 30 %, Mischfonds 15 %, sonstige Fonds keine. Ohne Angabe gilt ein Fonds als Aktienfonds.
- **Fondskurse zum Jahresende:** die Kurse je Fonds am letzten Handelstag eines Jahres, die die Vorabpauschale braucht. Fehlende Kurse sucht finance täglich bei Yahoo über die ISIN; **Fehlende Kurse abrufen** sucht sofort. Ein eigener Wert ersetzt den abgerufenen, ein leeres Feld löscht den Kurs.

## Benachrichtigungen

Hier richtest du den **Telegram**-Kanal ein: **Meldungen per Telegram senden**, **Bot-Token** und **Chat-ID**, dann **Speichern** und mit **Testnachricht senden** prüfen. Die Anleitung **So richtest du den Bot ein** erklärt, woher Token und Chat-ID kommen. Der Kanal gilt für die ganze Installation, deshalb können ihn nur Administratoren ändern. Welche Meldungen verschickt werden, legst du unter [Benachrichtigungen](/benachrichtigungen) fest.

## Konto

Hier änderst du **E-Mail-Adresse** und **Passwort**. Aus Sicherheitsgründen geht das nur direkt nach der Anmeldung; sonst siehst du **Erneut anmelden** mit einem Link zur Anmeldung. Administratoren finden hier zusätzlich den Zugang zu **Datenbank & Sicherung**.

## Tipps

- **g e** öffnet die Einstellungen von überall.
- Jeder Tab hat seine eigene Adresse, du kannst ihn also direkt als Lesezeichen speichern.
