defmodule Finance.Banking.Stub do
  @moduledoc """
  Deterministic banking source for tests. No network, no real consent.
  """

  @behaviour Finance.Banking.Source
  @behaviour Finance.Banking.PaymentSource

  @impl true
  def provider, do: "stub"

  @impl true
  def list_aspsps(_country) do
    {:ok,
     [
       %{"name" => "DKB", "country" => "DE"},
       %{"name" => "comdirect", "country" => "DE"}
     ]}
  end

  @impl true
  def start_auth(aspsp, _redirect_url, state) do
    bank = Map.get(aspsp, "name") || Map.get(aspsp, :name) || "bank"
    {:ok, %{url: "https://bank.example/auth?state=#{state}&bank=#{URI.encode_www_form(bank)}"}}
  end

  @impl true
  def complete_auth(_code) do
    {:ok,
     %{
       session_id: "stub-session",
       valid_until: DateTime.utc_now() |> DateTime.add(180, :day) |> DateTime.truncate(:second),
       accounts: Process.get({__MODULE__, :accounts}, [default_account()])
     }}
  end

  defp default_account do
    %{
      "uid" => "stub-account-1",
      "name" => "Stub Giro",
      "currency" => "EUR",
      "cash_account_type" => "CACC",
      "account_id" => %{"iban" => "DE89370400440532013000"}
    }
  end

  @impl true
  def fetch_balances(account_uid) do
    case Process.get({__MODULE__, :balances}) do
      nil -> {:ok, default_balances()}
      fun when is_function(fun, 1) -> fun.(account_uid)
      response -> {:ok, response}
    end
  end

  @impl true
  def fetch_transactions(account_uid, opts) do
    case Process.get({__MODULE__, :transactions}) do
      nil ->
        {:ok, %{transactions: [], continuation_key: nil}}

      fun when is_function(fun, 2) ->
        fun.(account_uid, opts)

      %{"transactions" => transactions} = response ->
        {:ok, %{transactions: transactions, continuation_key: response["continuation_key"]}}

      %{transactions: _transactions} = response ->
        {:ok, response}
    end
  end

  @impl true
  def delete_session(_session_id), do: :ok

  ## Payments (PIS)

  @impl true
  def start_payment(payment) do
    response =
      case Process.get({__MODULE__, :start_payment}) do
        nil ->
          {:ok,
           %{
             payment_id: "stub-payment-#{payment.state}",
             url: "https://bank.example/pay?state=#{payment.state}",
             status: "RCVD"
           }}

        fun when is_function(fun) ->
          fun.(payment)

        response ->
          response
      end

    response
  end

  @impl true
  def fetch_payment(payment_id) do
    case Process.get({__MODULE__, :fetch_payment}) do
      nil ->
        {:ok,
         %{
           status: "ACSC",
           final_status: true,
           status_reason: nil,
           raw: %{"payment_id" => payment_id, "status" => "ACSC"}
         }}

      fun when is_function(fun) ->
        fun.(payment_id)

      response ->
        response
    end
  end

  @impl true
  def delete_payment(payment_id) do
    case Process.get({__MODULE__, :delete_payment}) do
      nil -> :ok
      fun when is_function(fun) -> fun.(payment_id)
      response -> response
    end
  end

  @doc "Test helper: overrides the payment start response/fun."
  def put_start_payment(response), do: Process.put({__MODULE__, :start_payment}, response)

  @doc "Test helper: overrides the payment status response/fun."
  def put_fetch_payment(response), do: Process.put({__MODULE__, :fetch_payment}, response)

  @doc "Test helper: overrides the payment delete response/fun."
  def put_delete_payment(response), do: Process.put({__MODULE__, :delete_payment}, response)

  @doc "Test helper: overrides the balances response for the current process."
  def put_balances(response), do: Process.put({__MODULE__, :balances}, response)

  @doc "Test helper: overrides the transactions response/fun for the current process."
  def put_transactions(response), do: Process.put({__MODULE__, :transactions}, response)

  defp default_balances do
    %{
      "balances" => [
        %{
          "balance_amount" => %{"amount" => "1000.00", "currency" => "EUR"},
          "balance_type" => "CLBD"
        }
      ]
    }
  end
end
