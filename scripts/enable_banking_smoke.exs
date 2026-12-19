# End-to-end smoke test for the Enable Banking (PSD2) integration.
#
# It does NOT need the Phoenix UI. Instead it starts a tiny local callback
# listener, opens the bank's authorization URL, waits for the redirect, then
# completes the session and runs one sync.
#
# Prerequisites:
#
#   1. An Enable Banking application (sandbox or production) with:
#        - app id
#        - private RSA key (PEM)
#        - the redirect URL below registered in the control panel
#   2. Environment:
#
#        export ENABLE_BANKING_APP_ID=...
#        export ENABLE_BANKING_PRIVATE_KEY_PATH=/path/to/private.key
#
#      The script starts its own callback listener. Its URL must be registered
#      with Enable Banking:
#
#        export BANKING_SCRIPT_REDIRECT_URL=http://localhost:4001/callback
#
#      Optional:
#        export BANKING_BANK=DKB                  # default
#        export BANKING_USER_EMAIL=you@example.com
#        export BANKING_SCRIPT_PORT=4001
#        export BANKING_NO_OPEN=1                 # don't open the browser
#
#      (ENABLE_BANKING_REDIRECT_URL is only used by the Phoenix UI, not by
#      this script.)
#
#   3. Migrations are applied (`mix ecto.migrate`).
#
# Run:
#
#     mix run scripts/enable_banking_smoke.exs
#
# For the DKB sandbox use the credentials `aspsp1` / `aspsp1`.

defmodule EnableBankingSmoke.Callback do
  import Plug.Conn

  def init(opts), do: opts

  def call(conn, opts) do
    send(opts[:pid], {:banking_callback, conn.query_params})

    conn
    |> put_resp_content_type("text/html")
    |> send_resp(200, """
    <!doctype html>
    <html lang="de">
      <body style="font-family: system-ui, sans-serif; padding: 2rem">
        <h1>Autorisierung abgeschlossen</h1>
        <p>Du kannst dieses Fenster schließen und zum Terminal zurückkehren.</p>
      </body>
    </html>
    """)
  end
end

defmodule EnableBankingSmoke do
  import Ecto.Query

  alias Finance.Accounts
  alias Finance.Accounts.Scope
  alias Finance.Banking
  alias Finance.Banking.Sync
  alias Finance.Repo
  alias Finance.Transaction

  @callback_timeout 5 * 60 * 1000

  def run do
    ensure_provider_config!()

    scope = scope!()
    aspsp = find_aspsp!()
    {listener, redirect_url} = start_callback_listener!()

    try do
      {_connection, url} = start_authorization!(scope, aspsp, redirect_url)

      IO.puts("""

      Bank:       #{aspsp["name"]} (#{aspsp["country"]})
      Redirect:   #{redirect_url}
      Auth-URL:   #{url}

      Warte auf die Freigabe in der Bank-App bzw. im Browser …
      """)

      open_browser(url)

      {code, state} = wait_for_callback!(scope)
      IO.puts("Callback empfangen. Tausche Code gegen Provider-Session …")

      case Banking.complete_auth(scope, state, code, enqueue: false) do
        {:ok, connection} -> report!(scope, connection)
        {:error, reason} -> fail!("Session konnte nicht abgeschlossen werden: #{inspect(reason)}")
      end
    after
      Plug.Cowboy.shutdown(listener)
    end
  end

  ## Steps

  defp ensure_provider_config! do
    config = Application.get_env(:finance, :enable_banking, [])
    app_id = config[:app_id]
    private_key = config[:private_key]
    key_path = config[:private_key_path]
    key_available? = is_binary(private_key) or (is_binary(key_path) and File.exists?(key_path))

    if is_nil(app_id) or app_id == "" or not key_available? do
      fail!("""
      Enable Banking ist nicht konfiguriert.

      Setze mindestens:
        ENABLE_BANKING_APP_ID
        ENABLE_BANKING_PRIVATE_KEY_PATH  (oder ENABLE_BANKING_PRIVATE_KEY)
        BANKING_SCRIPT_REDIRECT_URL      (z. B. http://localhost:4001/callback)

      Die Redirect-URL muss im Enable-Banking-Control-Panel registriert sein.
      """)
    end
  end

  defp scope! do
    email = System.get_env("BANKING_USER_EMAIL")

    user =
      if is_binary(email) and email != "" do
        Accounts.get_user_by_email(email)
      else
        Repo.one(from(u in Finance.Accounts.User, order_by: [asc: u.id], limit: 1))
      end

    if is_nil(user) do
      fail!(
        "Kein User gefunden. Setze BANKING_USER_EMAIL oder lege zuerst einen User in der App an."
      )
    end

    IO.puts("User: #{user.email}")
    Scope.for_user(user)
  end

  defp find_aspsp! do
    bank = System.get_env("BANKING_BANK", "DKB")

    case Banking.list_aspsps("DE") do
      {:ok, aspsps} ->
        term = String.downcase(bank)

        aspsp =
          Enum.find(aspsps, &(String.downcase(&1["name"] || "") == term)) ||
            Enum.find(aspsps, &String.contains?(String.downcase(&1["name"] || ""), term))

        if is_nil(aspsp) do
          names =
            aspsps
            |> Enum.map(& &1["name"])
            |> Enum.reject(&is_nil/1)
            |> Enum.take(20)
            |> Enum.join(", ")

          fail!("Bank „#{bank}“ nicht gefunden. Beispiele: #{names}")
        end

        aspsp

      {:error, :not_configured} ->
        fail!("Enable Banking ist nicht konfiguriert (siehe Kopf dieser Datei).")

      {:error, reason} ->
        fail!("ASPSP-Liste konnte nicht geladen werden: #{inspect(reason)}")
    end
  end

  defp start_callback_listener! do
    port = String.to_integer(System.get_env("BANKING_SCRIPT_PORT", "4001"))

    redirect_url =
      System.get_env("BANKING_SCRIPT_REDIRECT_URL") ||
        "http://localhost:#{port}/callback"

    {:ok, _} = Application.ensure_all_started(:plug_cowboy)

    case Plug.Cowboy.http(EnableBankingSmoke.Callback, [pid: self()], port: port) do
      {:ok, listener} ->
        {listener, redirect_url}

      {:error, reason} ->
        fail!("Callback-Listener konnte nicht auf Port #{port} starten: #{inspect(reason)}")
    end
  end

  defp start_authorization!(scope, aspsp, redirect_url) do
    case Banking.start_auth(scope, aspsp, redirect_url) do
      {:ok, %{connection: connection, url: url}} ->
        {connection, url}

      {:error, :already_connected} ->
        connection =
          Enum.find(Banking.list_connections(scope), fn connection ->
            connection.aspsp_name == aspsp["name"] and connection.status == "active"
          end)

        IO.puts("Es besteht bereits eine aktive Verbindung — starte eine erneute Autorisierung.")

        case Banking.reconnect(scope, connection, redirect_url) do
          {:ok, %{url: url}} -> {connection, url}
          {:error, reason} -> fail!("Erneute Autorisierung fehlgeschlagen: #{inspect(reason)}")
        end

      {:error, :not_configured} ->
        fail!("Enable Banking ist nicht konfiguriert.")

      {:error, reason} ->
        fail!("Autorisierung konnte nicht gestartet werden: #{inspect(reason)}")
    end
  end

  defp wait_for_callback!(scope) do
    receive do
      {:banking_callback, %{"code" => code, "state" => state}} ->
        {code, state}

      {:banking_callback, %{"error" => error} = params} ->
        description = params["error_description"] || error
        Banking.fail_auth(scope, params["state"], description)
        fail!("Autorisierung abgebrochen: #{description}")
    after
      @callback_timeout ->
        fail!("Timeout: kein Callback innerhalb von 5 Minuten.")
    end
  end

  defp report!(scope, connection) do
    IO.puts("\nVerbindung ##{connection.id} ist aktiv: #{connection.aspsp_name}")
    IO.puts("Konten:")

    Enum.each(connection.accounts, fn account ->
      IO.puts("  - #{account.name}  #{account.iban || "ohne IBAN"}  #{account.currency}")
    end)

    IO.puts("\nStarte Sync (90 Tage Historie) …")

    case Sync.run(connection.id) do
      {:ok, counts} ->
        IO.puts("Sync: #{inspect(counts)}")
        reloaded = Banking.get_connection!(scope, connection.id)

        IO.puts(
          "Status: #{reloaded.status}, zuletzt synchronisiert: #{inspect(reloaded.last_synced_at)}"
        )

        print_recent_transactions(connection)

      {:discard, reason} ->
        fail!("Sync verworfen: #{inspect(reason)}")

      {:rate_limited, reason} ->
        fail!("Sync rate-limited: #{inspect(reason)}")

      {:error, reason} ->
        fail!("Sync fehlgeschlagen: #{inspect(reason)}")
    end
  end

  defp print_recent_transactions(connection) do
    account_ids = Enum.map(connection.accounts, & &1.id)

    transactions =
      Repo.all(
        from(t in Transaction,
          where: t.account_id in ^account_ids,
          order_by: [desc: t.booking_date, desc: t.id],
          limit: 10,
          preload: [:account]
        )
      )

    IO.puts("\nLetzte Buchungen:")

    if transactions == [] do
      IO.puts("  (keine)")
    else
      Enum.each(transactions, fn t ->
        IO.puts(
          "  #{t.booking_date}  #{t.account.name}  #{t.amount} #{t.currency}  #{t.payee || t.payer || ""}  #{t.purpose || ""}"
        )
      end)
    end
  end

  ## Helpers

  defp open_browser(url) do
    if System.get_env("BANKING_NO_OPEN") do
      IO.puts("Öffne die Auth-URL manuell im Browser.")
    else
      result =
        case :os.type() do
          {:unix, :darwin} -> System.cmd("open", [url], stderr_to_stdout: true)
          {:unix, _} -> System.cmd("xdg-open", [url], stderr_to_stdout: true)
          _ -> {nil, 1}
        end

      if elem(result, 1) != 0 do
        IO.puts("Konnte den Browser nicht öffnen. Bitte die Auth-URL manuell aufrufen.")
      end
    end
  end

  defp fail!(message) do
    IO.puts("\nFEHLER: #{message}")
    raise RuntimeError, message
  end
end

EnableBankingSmoke.run()
