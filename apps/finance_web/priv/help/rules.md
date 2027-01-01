# Regeln

Regeln ordnen Buchungen automatisch einer Kategorie zu und können Tags ergänzen. Sie verwenden die Syntax von MoneyMoney.

## Was du hier siehst

- **Tabelle:** alle Regeln in ihrer Reihenfolge, mit **Regel** (Name und Tags), **Ausdruck** und der zugewiesenen Kategorie unter **Aktion**.
- **Reihenfolge:** Die erste passende Regel gewinnt. Mit den Pfeilen links schiebst du eine Regel nach oben oder unten.
- **Wenn keine Regel passt:** Geht die Buchung an die IBAN eines deiner eigenen Konten, landet sie in der Kategorie **Umbuchung** und zählt weder als Einnahme noch als Ausgabe. Alle anderen landen in **Sonstiges**.
- **Aktiv / Inaktiv:** Ein Klick schaltet die Regel ein oder aus. Inaktive Regeln werden nie angewendet.
- **Suche:** filtert nach Name, Ausdruck, Kategorie oder Tag.

## So geht's

- **Regel anlegen:** **+ Regel**, einen **Name** vergeben, unter **Kategorie zuweisen** die Kategorie wählen, den Ausdruck ins Feld **Regel** schreiben und **Speichern**.
- **Vorschau nutzen:** Schon beim Tippen zeigt die **Vorschau**, wie viele Buchungen der Ausdruck trifft, mit einigen Beispielen.
- **Tags vergeben:** Unter **Tags hinzufügen** kommagetrennt eintragen, z. B. `online, abo`. Sie werden zu den vorhandenen Tags der Buchung ergänzt.
- **Beim Speichern:** Die Regel wird sofort auf alle offenen Buchungen angewendet, die sie trifft.
- **Auf offene Buchungen anwenden:** wendet alle aktiven Regeln auf Buchungen ohne Kategorie an. Von Hand gesetzte Kategorien bleiben unberührt.
- **Auf alle Buchungen anwenden:** wendet die Regeln auf alle Buchungen an und überschreibt dabei auch von Hand gesetzte Kategorien. Nur aufgeteilte Buchungen bleiben geschützt.
- **Aus einer Buchung heraus:** In den Details einer Buchung öffnet **Neue Regel** dieses Formular vorausgefüllt; **Regel erweitern** hängt den Begriff mit `OR` an eine bestehende Regel an.

## Syntax

- **Wörter:** `Rewe` trifft das ganze Wort in Empfänger, Zahler oder Verwendungszweck. Groß- und Kleinschreibung zählen nicht, Umlaute werden gleich behandelt wie ae, oe, ue und ß wie ss.
- **Platzhalter:** `*` steht für beliebig viele Zeichen, `?` für genau eins, z. B. `Blumen*` oder `*AMZN*`.
- **Wortfolge:** in Anführungszeichen, z. B. `"Bahn AG"`.
- **Verknüpfen:** `AND`, `OR` und `NOT` in Großbuchstaben, dazu Klammern. `NOT` bindet am stärksten, dann `AND`, dann `OR`. Zwei Begriffe ohne Operator gelten als `AND`.
- **Beispiel:** `"EC-Karte" AND (NOT "Barauszahlung")`
- **Felder:** Ein Schlüssel grenzt die Suche ein, direkt gefolgt vom Begriff, ohne Leerzeichen nach dem Doppelpunkt, z. B. `name:Rewe` oder `purpose:"AMZN Mktp"`.
- **Verfügbare Schlüssel:** `name:` (Empfänger und Zahler), `payee:`, `payer:`, `purpose:`, `comment:`, `booking_text:`, `reference:`, `mandate:`, `creditor_id:`, `currency:`, `remote_account:`, `local_account:`.
- **Ganze Werte:** `remote_account:`, `local_account:`, `creditor_id:` und `currency:` vergleichen den kompletten Wert, Leerzeichen werden ignoriert, z. B. `currency:USD`. Für Teile des Werts nimmst du `*`, z. B. `remote_account:DE89370400*`.
- **Eigenes Konto:** `local_account:` passt auf die IBAN oder den Namen des Kontos, auf dem die Buchung liegt, z. B. `local_account:*2051` oder `local_account:*Tagesgeld*`.
- **Betrag:** `amount` mit `=`, `!=`, `<`, `>`, `<=` oder `>=`, Komma oder Punkt als Dezimalzeichen, z. B. `amount<-50` oder `amount>0,00`. Ausgaben sind negativ.
- **Reguläre Ausdrücke:** zwischen Schrägstrichen, ohne Groß-/Kleinschreibung, z. B. `/GA NR[0-9]{8}/`.
- **Satzzeichen:** Ein Begriff mit Satzzeichen wie `EC-Karte` wird mit den durch Leerzeichen getrennten Wörtern verglichen.

## Begriffe

- **Offene Buchung:** eine Buchung ohne Kategorie, die nicht von Hand kategorisiert und nicht aufgeteilt ist.
- **Erste passende Regel gewinnt:** Treffen mehrere Regeln, zählt nur die oberste. Stell spezielle Regeln also über allgemeine.

## Tipps

- Ein Fehler im Ausdruck wird direkt unter dem Feld angezeigt; gespeichert wird erst ein gültiger Ausdruck.
- Die aufklappbare **Syntax-Hilfe** unter dem Feld fasst die Regeln kurz zusammen.
- Kategorien legst du unter [Kategorien](/categories) an.
