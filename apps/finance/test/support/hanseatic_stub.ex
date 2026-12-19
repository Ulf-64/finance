defmodule Finance.Banking.HanseaticStub do
  @moduledoc """
  Deterministic Hanseatic Bank source for tests — no network, no real login.

    * `login`: login id `"FAIL"` → `{:error, {:hanseatic, :token, :invalid_credentials}}`;
      otherwise a fake session.
    * `fetch`: one credit card and one savings account with balances and
      bookings.
  """

  @behaviour Finance.Depots.BrokerageSource

  @impl true
  def login("FAIL", _password),
    do: {:error, {:hanseatic, :token, :invalid_credentials}}

  def login(_login_id, _password), do: {:ok, %{stub: true, sca_type: "app"}}

  @impl true
  def fetch(_session, _code, :accounts), do: {:ok, %{ledger: ledger()}}

  defp ledger do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    %{
      "bank" => "hanseatic",
      "bank_name" => "Hanseatic Bank",
      "blz" => "20120700",
      "fetched_at" => DateTime.to_iso8601(now),
      "accounts" => [
        %{
          "kind" => "credit_card",
          "accountnumber" => "1234567890123456",
          "currency" => "EUR",
          "type_label" => "GenialCard",
          "balance" => %{
            "amount" => "-120.00",
            "currency" => "EUR",
            "date" => Date.to_iso8601(Date.utc_today())
          },
          "transactions" => [
            %{
              "external_id" => "HB-1",
              "booking_date" => "2026-11-10",
              "value_date" => "2026-11-10",
              "amount" => "-20.00",
              "currency" => "EUR",
              "payee" => "REWE",
              "purpose" => "Wocheneinkauf",
              "status" => "BOOK"
            },
            %{
              "external_id" => "HB-2",
              "booking_date" => "2026-11-09",
              "value_date" => "2026-11-09",
              "amount" => "-100.00",
              "currency" => "EUR",
              "payee" => "Miete",
              "purpose" => "Dauerauftrag",
              "status" => "BOOK"
            }
          ]
        },
        %{
          "kind" => "sepa",
          "iban" => "DE02120300000000202051",
          "accountnumber" => "9876543210",
          "currency" => "EUR",
          "type_label" => "Tagesgeld",
          "balance" => %{
            "amount" => "5000.00",
            "currency" => "EUR",
            "date" => Date.to_iso8601(Date.utc_today())
          },
          "transactions" => [
            %{
              "external_id" => "HB-3",
              "booking_date" => "2026-11-01",
              "value_date" => "2026-11-01",
              "amount" => "500.00",
              "currency" => "EUR",
              "payer" => "Einzahlung",
              "purpose" => "Sparrate",
              "status" => "BOOK"
            }
          ]
        }
      ]
    }
  end
end
