# Live-Test des nativen FinTS-Clients

Status: M2 sowie die native Einrichtung und der Sync (M3/M4) wurden live gegen
comdirect geprüft. Die Überweisungs-Tests aus M5 sind gegen Fixtures abgedeckt;
die Live-Prüfung mit kleinen Beträgen bleibt manuell.

## Sicherheit

- Nur **kleine Beträge** und **eigene Konten** verwenden.
- Immer nur **eine Überweisung** gleichzeitig; bei unklarem Status zuerst in
  der Banking-App und im Kontoauszug nachsehen, nicht erneut senden.
- PIN und TAN nie in eine Datei, ein Skript oder die Shell-History schreiben.
  Die Beispiele lesen sie mit `IO.gets/1` ein.
- Bei App-Freigabe (decoupled) das leere Feld mit Enter bestätigen; der Client
  fragt den Status bis zu fünf Minuten ab.
- `FINTS_CAMT_DUMP_DIR` enthält echte Kontodaten. Vor dem Einchecken
  anonymisieren.

## Vorbereitung

1. Branch ausrollen: auf dem Mac `make docker_deploy` (baut das Image, lädt es
   hoch und startet den Container neu; Migrationen laufen beim Start).
2. Prüfen, dass der Container läuft:
   ```bash
   ssh admin@<host> 'cd /opt/finance && docker compose ps'
   ssh admin@<host> 'cd /opt/finance && docker logs --tail 40 finance_web'
   ```
   In den Logs muss die Migration `fints_states` auftauchen.
3. Produkt-ID: `FINTS_PRODUCT_ID` setzen. Alternativ
   `config :finance, :fints, product_id: "..."` konfigurieren.
4. Die App ist unter `http://<host>:4000` erreichbar.

## M2: anonyme BPD (ohne PIN)

```bash
cd apps/fints
mix fints.bpd --endpoint https://fints.comdirect.de/fints/ --bank-code 20041111 \
  --product-id "$FINTS_PRODUCT_ID"
```

Erwartet: BPD-Version, `comdirect bank`, `HITANS v6` mit 901/902, VoP für
`HKCCS`/`HKIPZ`/`HKCCM`, camt.052.001.02. Es wird keine PIN benötigt.

## M3/M4: natives Profil und Sync

### Über die App

1. **Konten → Verbinden** und die Bank wählen.
2. **FinTS** als Verfahren wählen.
3. „Neues Profil“ öffnen.
4. Profilname, BLZ, Anmeldename und FinTS-URL ausfüllen.
5. Einrichtung starten; PIN und ggf. TAN im Dialog eingeben.

Ein vorhandenes Profil lässt sich unter **„Vorhandenes Profil“** auswählen und
mit **„Profil verbinden“** synchronisieren. Der Profilname bleibt erhalten; der
Zustand liegt in `fints_states`.

Für die Diagnose bleibt der IEx-Weg unten.

### Über IEx

Auf dem Zielsystem eine Konsole öffnen (Release: `bin/finance_app remote`,
lokal: `iex -S mix`) und:

```elixir
user = Finance.Repo.get_by!(Finance.Accounts.User, email: "du@example.com")
scope = Finance.Accounts.Scope.for_user(user)

challenge = fn c ->
  IO.inspect(c, label: "FinTS-Challenge")
  IO.gets("PIN/TAN (leer = App-Freigabe): ") |> String.trim()
end
```

### Einrichtung

```elixir
params = %{
  profile: "comdirect-native",
  bank_code: "20041111",
  login: "<Zugangsnummer>",
  server: "https://fints.comdirect.de/fints/",
  bank_name: "comdirect bank",
  product_id: System.get_env("FINTS_PRODUCT_ID"),
  product_version: "1.0",
  days: 30
}

Finance.Banking.setup_fints_profile(scope, params, on_challenge: challenge)
```

Ablauf:

1. `HKSYN` holt eine neue System-ID.
2. Login mit PIN und `HKTAN v6`; bei Bedarf TAN eingeben.
3. Konten aus der Login-UPD lesen.
4. BPD/UPD in `fints_states` speichern und das Profil an die Verbindung
   hängen.

Prüfen:

```elixir
Finance.Banking.list_connections(scope)
Finance.Banking.fints_pin_cached?(scope, "comdirect-native")
```

### Sync

```elixir
Finance.Banking.sync_fints(scope, "comdirect-native", on_challenge: challenge)
```

Erwartet: `{:ok, summary}` mit Konten/Umsätzen; die Konten erscheinen in der
App.

Wenn die PIN falsch ist: `{:error, {:bank, ...}}`, der PIN-Cache wird
gelöscht. Bei TAN-Abbruch: `{:challenge_failed, ...}`.

### camt-Prüfung

Der native Sync verarbeitet camt.052/053 direkt und übergibt die Umsätze an
`LedgerImport`; einen separaten Dump-Schalter gibt es nicht mehr. Für neue
Fixtures die Rohdaten aus den aufgezeichneten Bankantworten anonymisieren und
nach `apps/fints/test/fixtures/camt/` legen.

## M5: Überweisung

Nur mit kleiner Summe und eigenem Empfängerkonto. Zuerst über die App:

1. **Zahlungen → Neue Überweisung**.
2. Auftraggeberkonto: das native FinTS-Konto.
3. Empfänger: eigenes Konto, Betrag `0,01 €`, Verwendungszweck `FinTS Test`.
4. **Senden**; PIN/TAN im Dialog; bei einer Namensabweichung den VoP-Dialog
   prüfen.
5. Nach der Freigabe: Status „Angenommen“, Auftrag in der Banking-App prüfen,
   danach syncen und die Buchung im Ledger kontrollieren.

Varianten:

- **Echtzeit:** Zahlungsart „Instant“ wählen; der Client sendet `HKIPZ` mit
  `pain.001.001.09`.
- **Falscher Name:** absichtlich einen abweichenden Empfängernamen eintragen.
  Der VoP-Dialog zeigt den Namen, den die Bank kennt. Zuerst **Abbrechen**
  testen, danach mit `0,01 €` **Trotzdem freigeben**.
- **Abbruch:** TAN-Fenster schließen oder im VoP-Dialog abbrechen.

Erwartet: `status = accepted`, keine Fehlermeldung, Banking-App zeigt den
Auftrag.

Alternativ per IEx:

```elixir
on_vop = fn c ->
  IO.inspect(c, label: "VoP")
  case IO.gets("Name freigeben? (y/n) ") |> String.trim() do
    "y" -> :accept
    _ -> :reject
  end
end

params = %{
  account_iban: "<eigene IBAN>",
  creditor_iban: "<eigene IBAN>",
  creditor_bic: "COBADEHDXXX",
  creditor_name: "<eigener Name>",
  amount: Decimal.new("0.01"),
  remittance: "FinTS Test normal",
  end_to_end_id: "FINTS-TEST-1"
}

Finance.Banking.transfer_fints(scope, "comdirect-native", params,
  on_challenge: challenge,
  on_vop: on_vop
)
```

## Fehlersuche

| Fehler | Wahrscheinliche Ursache | Maßnahme |
|---|---|---|
| `:missing_hicaz` | `HKCAZ` von der Bank abgelehnt (z. B. 3010/3905) oder keine camt-Antwort | Deploy mit dem aktuellen Stand; im Fehlertext stehen jetzt die HIRMS-Codes. `HKCAZ` muss die IBAN und den BIC senden und alle camt-Formate aus der BPD angeben. |
| `9078` | Produkt-ID nicht registriert | `FINTS_PRODUCT_ID` prüfen. |
| `:missing_state` | `fints_states` fehlt | Verbindung neu einrichten bzw. umstellen. |
| `:pin_required` | Kein PIN-Cache und kein Challenge-Dialog | Über die App einrichten oder `on_challenge` mitgeben. |
| `{:bank, ...}` | Bankfehler | Codes/Texte aus der Meldung prüfen; bei 9076 VoP, bei 9xxx Authentifizierung. |
| `:missing_product_id` | Produkt-ID nicht gesetzt | ID in die Umgebung oder Config eintragen. |

## Was zurückmelden

Bitte ohne PIN/TAN weitergeben:

- Ausgabe von `mix fints.bpd` (M2).
- Ergebnis von `Finance.Banking.setup_fints_profile/3` bzw. der UI
  (M3), inklusive `summary` und Fehlertext.
- Ergebnis von `sync_fints/3` (M4): Konten, Salden, Anzahl Umsätze.
- Die anonymisierten camt-Dateien bzw. die Pfade der Dumps.
- Bei Überweisungen: `status`, `status_reason`, `bank_reference`, Betrag,
  Empfänger, ob VoP-Dialog/TAN erschienen; keine vollständigen Kontodaten.
- Logzeilen aus `docker logs finance_web` ab dem Fehler (PIN/TAN sind dort
  maskiert).

## Stop-Kriterien

Sofort abbrechen und nichts erneut senden, wenn:

- eine Überweisung als „accepted“ gemeldet wird, aber in der Banking-App
  fehlt,
- ein Betrag oder Empfänger abweicht,
- doppelte Umsätze nach dem Parallel-Sync auftauchen,
- ein `9076`/VoP-Ergebnis unklar ist,
- die Bank eine TAN für einen bereits freigegebenen Auftrag erneut verlangt.

## Rollback

- Bei unklarem Überweisungsstatus **nicht** erneut senden; zuerst Kontoauszug
  und Banking-App prüfen.
- `fints_states` kann bei einer Neu-Einrichtung bestehen bleiben; ein erneuter
  Setup überschreibt den Zustand.

## Bekannte Grenzen

- `HKCCS` und `HKIPZ` kommen in den alten AqBanking-Referenzlogs nicht vor; die
  Live-Tests sind die erste echte Prüfung.
- Die BIC-Zuordnung ist für comdirect und DKB eingebaut; andere Banken über
  `opts[:bics]` ergänzen.
- `camt`-Dumps und AqHBCI-Logs nie unanonymisiert einchecken.
- PDF-Kontoauszüge laufen über `HKKAU`/`HKEKA` im nativen Client; comdirect bietet diese Segmente in den BPD nicht an.
