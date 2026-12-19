defmodule Finance.Depots.TradeRepublicSocketStub do
  @moduledoc """
  Deterministic stand-in for `Finance.Depots.TradeRepublicSocket` in tests.

  Answers each subscription with a canned Trade Republic payload so the client's
  mapping (portfolio, cash, instruments, tickers, timeline pages) runs without
  a real WebSocket.
  """

  def connect(_url, _cookies, _opts \\ []), do: {:ok, %{stub: true}}
  def close(_socket), do: :ok

  # These details fail, to cover the error handling of the detail dump and
  # of the income import.
  def subscribe(socket, [%{"type" => "timelineDetailV2", "id" => id}])
      when id in ["TR-INTEREST-LOST"] do
    {:error, {:trade_republic, :subscription_timeout, [1]}, socket}
  end

  def subscribe(socket, subscriptions) do
    {:ok, Enum.map(subscriptions, &response/1), socket}
  end

  def subscribe(socket, subscriptions, _timeout), do: subscribe(socket, subscriptions)

  defp response(%{"type" => "cash"}) do
    [%{"currencyId" => "EUR", "amount" => 500.0}]
  end

  defp response(%{"type" => "accountPairs"}) do
    %{
      "accounts" => [
        %{
          "securitiesAccountNumber" => "1234567890",
          "cashAccountNumber" => "1234567891",
          "productType" => "DEFAULT"
        }
      ]
    }
  end

  defp response(%{"type" => "compactPortfolio"}) do
    %{"positions" => []}
  end

  defp response(%{"type" => "compactPortfolioByType"}) do
    %{
      "categories" => [
        %{
          "positions" => [
            %{"instrumentId" => "DE0007164600", "netSize" => "10", "averageBuyIn" => "120.0"},
            %{"instrumentId" => "IE00B4L5Y983", "netSize" => "25", "averageBuyIn" => "70.0"}
          ]
        }
      ]
    }
  end

  defp response(%{"type" => "instrument", "id" => "DE0007164600"}) do
    %{
      "shortName" => "SAP SE",
      "name" => "SAP SE",
      "typeId" => "stock",
      "wkn" => "716460",
      "exchangeIds" => ["LSX"]
    }
  end

  defp response(%{"type" => "instrument", "id" => "IE00B4L5Y983"}) do
    %{
      "shortName" => "iShares Core MSCI World",
      "name" => "iShares Core MSCI World UCITS ETF",
      "typeId" => "fund",
      "wkn" => "A0RPWH",
      "exchangeIds" => ["LSX"]
    }
  end

  defp response(%{"type" => "ticker", "id" => "IE00B4L5Y983.LSX"}) do
    %{"last" => %{"price" => 90.0, "currencyId" => "EUR"}}
  end

  defp response(%{"type" => "ticker"}) do
    %{"last" => %{"price" => 150.0, "currencyId" => "EUR"}}
  end

  defp response(%{"type" => "timelineTransactions", "after" => "cursor-1"}) do
    %{
      "items" => [
        %{
          "id" => "TR-DEPOSIT",
          "timestamp" => "2026-11-01T09:00:00.000+0100",
          "title" => "Einzahlung",
          "subtitle" => "Einzahlung",
          "eventType" => "INCOMING_TRANSFER",
          "amount" => %{"value" => 600.0}
        },
        %{
          "id" => "TR-INTEREST-OLD",
          "timestamp" => "2024-07-01T05:25:12.644+0000",
          "title" => "Zinsen",
          "eventType" => "INTEREST_PAYOUT_CREATED",
          "amount" => %{"currency" => "EUR", "fractionDigits" => 2, "value" => 13.62}
        },
        %{
          "id" => "TR-INTEREST-LOST",
          "timestamp" => "2024-06-01T05:25:12.644+0000",
          "title" => "Zinsen",
          "eventType" => "INTEREST_PAYOUT",
          "amount" => %{"currency" => "EUR", "fractionDigits" => 2, "value" => 2.0}
        }
      ],
      "cursors" => %{}
    }
  end

  defp response(%{"type" => "timelineTransactions"}) do
    %{
      "items" => [
        %{
          "id" => "TR-INTEREST",
          "timestamp" => "2026-12-01T04:49:33.501+0000",
          "title" => "Zinsen",
          "eventType" => "INTEREST_PAYOUT",
          "amount" => %{"currency" => "EUR", "fractionDigits" => 2, "value" => 1.34}
        },
        %{
          "id" => "TR-BUY",
          "timestamp" => "2026-11-10T10:00:00.000+0100",
          "title" => "SAP SE",
          "subtitle" => "Kauforder",
          "eventType" => "ORDER_EXECUTED",
          "amount" => %{"value" => -100.0}
        },
        %{
          "id" => "TR-CANCELED",
          "timestamp" => "2026-11-09T10:00:00.000+0100",
          "title" => "SAP SE",
          "subtitle" => "Kauforder storniert",
          "eventType" => "ORDER_EXECUTED",
          "status" => "canceled",
          "amount" => %{"value" => -20.0}
        },
        %{
          "id" => "TR-ZERO",
          "timestamp" => "2026-11-08T10:00:00.000+0100",
          "title" => "Aktiensplit",
          "subtitle" => "Aktiensplit",
          "eventType" => "SSP_CORPORATE_ACTION",
          "amount" => %{"value" => 0}
        },
        %{
          "id" => "TR-DIVIDEND",
          "timestamp" => "2026-11-05T10:00:00.000+0100",
          "title" => "SAP SE",
          "subtitle" => "Bardividende",
          "eventType" => "CREDIT",
          "details" => %{
            "sections" => [
              %{
                "title" => "Überblick",
                "data" => [%{"title" => "Gesamt", "detail" => %{"text" => "12,34 €"}}]
              }
            ]
          }
        }
      ],
      "cursors" => %{"after" => "cursor-1"}
    }
  end

  # Shaped like the live payloads of 2026-12-09: current payouts keep the tax
  # in a modal behind the "Steuern" row.
  defp response(%{"type" => "timelineDetailV2", "id" => "TR-INTEREST"}) do
    %{
      "id" => "TR-INTEREST",
      "sections" => [
        %{"title" => "Du hast 1,34 € erhalten", "type" => "header"},
        %{
          "title" => "Übersicht",
          "type" => "table",
          "data" => [
            %{"title" => "Zinsen", "detail" => %{"type" => "status", "text" => "Ausgeführt"}},
            %{
              "title" => "Steuern",
              "detail" => %{
                "action" => %{
                  "displayMode" => "modal",
                  "payload" => %{
                    "sections" => [
                      %{"title" => "Gezahlte Steuern: 0,48 €", "type" => "header"},
                      %{
                        "title" => "Besteuerungsgrundlage",
                        "type" => "table",
                        "data" => [
                          %{"title" => "Zinsen", "detail" => %{"text" => "1,82 €"}},
                          %{"title" => "Summe", "detail" => %{"text" => "1,82 €"}}
                        ]
                      },
                      %{
                        "title" => "Steuern",
                        "type" => "table",
                        "data" => [
                          %{"title" => "Kapitalertragsteuer", "detail" => %{"text" => "0,46 €"}},
                          %{"title" => "Solidaritätszuschlag", "detail" => %{"text" => "0,02 €"}},
                          %{"title" => "Summe", "detail" => %{"text" => "0,48 €"}}
                        ]
                      }
                    ]
                  }
                }
              }
            },
            %{"title" => "Gesamt", "detail" => %{"type" => "text", "text" => "1,34 €"}}
          ]
        }
      ]
    }
  end

  # Older payouts show the tax directly in the "Transaktion" table.
  defp response(%{"type" => "timelineDetailV2", "id" => "TR-INTEREST-OLD"}) do
    %{
      "id" => "TR-INTEREST-OLD",
      "sections" => [
        %{
          "title" => "Übersicht",
          "type" => "table",
          "data" => [
            %{"title" => "Durchschnittssaldo", "detail" => %{"text" => "6.519,51 €"}}
          ]
        },
        %{
          "title" => "Transaktion",
          "type" => "table",
          "data" => [
            %{"title" => "Angefallen", "detail" => %{"text" => "+ 18,50 €"}},
            %{"title" => "Steuern", "detail" => %{"text" => "4,88 €"}},
            %{"title" => "Gesamt", "detail" => %{"text" => "+ 13,62 €"}}
          ]
        }
      ]
    }
  end

  # A dividend shows the gross amount and the tax in the detail; the timeline
  # event itself only carries the net payout.
  defp response(%{"type" => "timelineDetailV2", "id" => "TR-DIVIDEND"}) do
    %{
      "id" => "TR-DIVIDEND",
      "sections" => [
        %{
          "title" => "Übersicht",
          "type" => "table",
          "data" => [
            %{"title" => "SAP SE", "detail" => %{"text" => "Bardividende"}},
            %{"title" => "ISIN", "detail" => %{"text" => "DE0007164600"}},
            %{"title" => "Gesamt", "detail" => %{"text" => "12,34 €"}}
          ]
        },
        %{
          "title" => "Transaktion",
          "type" => "table",
          "data" => [
            %{"title" => "Brutto", "detail" => %{"text" => "14,68 €"}},
            %{"title" => "Steuern", "detail" => %{"text" => "2,34 €"}},
            %{"title" => "Gesamt", "detail" => %{"text" => "12,34 €"}}
          ]
        }
      ]
    }
  end

  defp response(%{"type" => "timelineDetailV2", "id" => id}) do
    %{
      "id" => id,
      "sections" => [
        %{
          "title" => "Übersicht",
          "data" => [
            %{"title" => "Depot", "detail" => %{"text" => "1234567890"}},
            %{"title" => "Konto", "detail" => %{"text" => "DE89 3704 0044 0532 0130 00"}},
            %{"title" => "Aktien", "detail" => %{"text" => "1"}}
          ]
        }
      ]
    }
  end

  defp response(%{"type" => "timelineActivityLog"}) do
    %{"items" => [], "cursors" => %{}}
  end
end
