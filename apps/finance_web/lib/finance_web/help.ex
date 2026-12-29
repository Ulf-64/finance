defmodule FinanceWeb.Help do
  @moduledoc """
  Page help shown in the help panel of `FinanceWeb.Layouts.app/1`.

  Each page has a Markdown file in `priv/help`, rendered to HTML at compile
  time by `FinanceWeb.Help.Markdown`. A page without a file shows no help.
  """

  alias FinanceWeb.Help.Markdown

  @help_dir Path.expand("../../priv/help", __DIR__)

  @pages %{
    FinanceWeb.DashboardLive => "dashboard",
    FinanceWeb.TransactionLive => "transactions",
    FinanceWeb.AccountLive => "accounts",
    FinanceWeb.DepotLive => "depots",
    FinanceWeb.StatementLive => "statements",
    FinanceWeb.PaymentsLive => "payments",
    FinanceWeb.SubscriptionLive => "subscriptions",
    FinanceWeb.ContractLive => "contracts",
    FinanceWeb.SavingsLive => "savings",
    FinanceWeb.LiquidityLive => "liquidity",
    FinanceWeb.ReportLive => "reports",
    FinanceWeb.CategoryLive => "categories",
    FinanceWeb.RuleLive => "rules",
    FinanceWeb.MerchantLive => "merchants",
    FinanceWeb.NotificationLive => "notifications",
    FinanceWeb.SettingsLive => "settings",
    # Sub-pages
    FinanceWeb.MatchLive => "match",
    FinanceWeb.TransactionImportLive => "transaction_import",
    FinanceWeb.MoneyMoneyImportLive => "moneymoney_import",
    FinanceWeb.StatementSettingsLive => "statement_settings",
    FinanceWeb.ConnectLive => "connect",
    FinanceWeb.PaymentTemplateLive => "payment_templates",
    FinanceWeb.StandingOrderLive => "standing_orders",
    FinanceWeb.DirectDebitLive => "direct_debits",
    FinanceWeb.MandateLive => "mandates",
    FinanceWeb.RecipientLive => "recipients",
    FinanceWeb.AccountReportLive => "account_report",
    FinanceWeb.CategoryReportLive => "category_report",
    FinanceWeb.TaxLive => "tax",
    FinanceWeb.DatabaseLive => "database",
    FinanceWeb.LogLive => "log"
  }

  @doc """
  Returns the rendered help for a LiveView module, or `nil` if it has none.
  """
  @spec page(module() | nil) :: Phoenix.HTML.safe() | nil
  def page(view)

  for {view, slug} <- @pages do
    path = Path.join(@help_dir, slug <> ".md")
    @external_resource path

    html = path |> File.read!() |> Markdown.to_html!(path)

    def page(unquote(view)), do: {:safe, unquote(html)}
  end

  def page(_view), do: nil
end
