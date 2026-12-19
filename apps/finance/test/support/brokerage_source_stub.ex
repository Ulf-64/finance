defmodule Finance.Depots.BrokerageSourceStub do
  @moduledoc """
  Deterministic brokerage source for tests — no network, no real credentials.

    * `login`: Zugangsnummer `"FAIL"` → `{:error, :login_failed}`; else a fake session.
    * `fetch`: for `:depots` one depot with two canonical positions and one
      trade, for
      `:accounts` one ledger account with a balance and two bookings.
  """

  @behaviour Finance.Depots.BrokerageSource

  @impl true
  def login("FAIL", _pin), do: {:error, :login_failed}
  def login(_zugangsnummer, _pin), do: {:ok, %{stub: true}}

  @impl true
  def fetch(_session, _tan, :depots), do: {:ok, %{depots: depots()}}
  def fetch(_session, _tan, :accounts), do: {:ok, %{ledger: ledger()}}

  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second)

  defp depots do
    now = now()

    [
      %{
        external_id: "DEPOT1",
        display_id: "123456789",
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
            # USD on purpose: real Comdirect depots mix currencies, and the
            # sync has to attach an FX rate for the total to match the bank.
            currency: "USD",
            price_updated_at: now,
            purchase_price: Decimal.new("70.0000")
          }
        ],
        trades: [
          %{
            isin: "DE0007164600",
            name: "SAP SE",
            asset_class: "share",
            side: "buy",
            quantity: Decimal.new("10"),
            price: Decimal.new("120"),
            currency: "EUR",
            fees: Decimal.new(0),
            fx_rate_eur: Decimal.new(1),
            executed_at: ~U[2025-03-03 00:00:00Z],
            source: "comdirect",
            external_id: "T1"
          }
        ]
      }
    ]
  end

  defp ledger do
    now = now()

    %{
      "bank" => "comdirect",
      "bank_name" => "comdirect",
      "blz" => "20041111",
      "fetched_at" => DateTime.to_iso8601(now),
      "accounts" => [
        %{
          "kind" => "sepa",
          "iban" => "DE89370400440532013000",
          "accountnumber" => "1234567890",
          "currency" => "EUR",
          "type_label" => "Girokonto",
          "balance" => %{
            "amount" => "1234.56",
            "currency" => "EUR",
            "date" => Date.to_iso8601(Date.utc_today())
          },
          "transactions" => [
            %{
              "external_id" => "CD-1",
              "booking_date" => "2026-11-09",
              "value_date" => "2026-11-09",
              "amount" => "-12.34",
              "currency" => "EUR",
              "payee" => "REWE",
              "purpose" => "Wocheneinkauf",
              "status" => "BOOK"
            },
            %{
              "external_id" => "CD-2",
              "booking_date" => "2026-11-01",
              "value_date" => "2026-11-01",
              "amount" => "2500.00",
              "currency" => "EUR",
              "payer" => "Arbeitgeber",
              "purpose" => "Gehalt",
              "status" => "BOOK"
            }
          ]
        }
      ]
    }
  end
end
