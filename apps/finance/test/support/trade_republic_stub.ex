defmodule Finance.Depots.TradeRepublicStub do
  @moduledoc """
  Deterministic Trade Republic source for tests — no network, no real
  credentials.

    * `login`: phone number `"FAIL"` → `{:error, :login_failed}`; else a fake
      session that carries the Trade Republic `required_action`.
    * `fetch`: for `:depots` one depot with two canonical positions, for
      `:accounts` one cash account with a balance and two bookings; a session
      from phone number `"INTEREST"` also carries one interest and one dividend
      payout.
  """

  @behaviour Finance.Depots.BrokerageSource

  @impl true
  def login("FAIL", _pin), do: {:error, :login_failed}
  def login("INTEREST", _pin), do: {:ok, %{stub: true, required_action: nil, interest: true}}
  def login(_phone, _pin), do: {:ok, %{stub: true, required_action: nil}}

  @impl true
  def fetch(_session, _code, :depots), do: {:ok, %{depots: depots()}}

  def fetch(%{interest: true}, _code, :accounts),
    do: {:ok, %{ledger: ledger(), incomes: incomes()}}

  def fetch(_session, _code, :accounts), do: {:ok, %{ledger: ledger()}}

  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second)

  defp depots do
    now = now()

    [
      %{
        external_id: "TR-DEPOT1",
        display_id: "1234567890",
        positions: [
          %{
            name: "SAP SE",
            isin: "DE0007164600",
            wkn: "716460",
            type: "Aktie",
            quantity: Decimal.new("10"),
            current_price: Decimal.new("150.0000"),
            currency: "EUR",
            price_updated_at: now,
            purchase_price: Decimal.new("120.0000")
          },
          %{
            name: "iShares Core MSCI World",
            isin: "IE00B4L5Y983",
            wkn: "A0RPWH",
            type: "ETF",
            quantity: Decimal.new("25"),
            current_price: Decimal.new("90.0000"),
            currency: "USD",
            price_updated_at: now,
            purchase_price: Decimal.new("70.0000")
          }
        ]
      }
    ]
  end

  defp ledger do
    now = now()

    %{
      "bank" => "Trade Republic",
      "bank_name" => "Trade Republic",
      "blz" => "10012345",
      "fetched_at" => DateTime.to_iso8601(now),
      "accounts" => [
        %{
          "kind" => "sepa",
          "accountnumber" => "1234567890",
          "currency" => "EUR",
          "type_label" => "Verrechnungskonto",
          "balance" => %{
            "amount" => "500.00",
            "currency" => "EUR",
            "date" => Date.to_iso8601(Date.utc_today())
          },
          "transactions" => [
            %{
              "external_id" => "TR-1",
              "booking_date" => "2026-11-10",
              "value_date" => "2026-11-10",
              "amount" => "-100.00",
              "currency" => "EUR",
              "payee" => "SAP SE",
              "purpose" => "Sparplan ausgeführt",
              "status" => "BOOK"
            },
            %{
              "external_id" => "TR-2",
              "booking_date" => "2026-11-01",
              "value_date" => "2026-11-01",
              "amount" => "600.00",
              "currency" => "EUR",
              "payer" => "Einzahlung",
              "purpose" => "Einzahlung",
              "status" => "BOOK"
            }
          ]
        }
      ]
    }
  end

  defp incomes do
    %{
      depot: %{external_id: "TR-DEPOT1", display_id: "1234567890"},
      items: [
        %{
          kind: "dividend",
          name: "SAP SE",
          isin: "DE0007164600",
          received_on: "2026-11-05",
          gross_eur: Decimal.new("14.68"),
          tax_withheld_eur: Decimal.new("2.34"),
          source: "trade_republic",
          external_id: "TR-DIVIDEND"
        },
        %{
          kind: "interest",
          name: "Zinsen",
          received_on: "2026-12-01",
          gross_eur: Decimal.new("1.82"),
          tax_withheld_eur: Decimal.new("0.48"),
          source: "trade_republic",
          external_id: "TR-INTEREST"
        }
      ]
    }
  end
end
