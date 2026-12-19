defmodule Mix.Tasks.Fints.Bpd do
  @shortdoc "Fetches BPD/UPD over an anonymous FinTS dialog"

  @moduledoc """
  Fetches the bank parameters over an anonymous FinTS dialog, without a PIN.

      mix fints.bpd --endpoint https://fints.example-bank.de/fints \
        --bank-code 12345678 --product-id FINTS123

  Options:

    * `--endpoint` – FinTS URL of the bank (required)
    * `--bank-code` – bank routing number (required)
    * `--country` – numeric country code (default `280`)
    * `--product-id` – registered FinTS product id; defaults to `FINTS_PRODUCT_ID`
    * `--product-version` – defaults to `1.0`
    * `--customer-id` – defaults to the anonymous `9999999999`
    * `--system-id` – defaults to `0`
    * `--timeout` – transport timeout in milliseconds
  """

  use Mix.Task

  @default_product_version "1.0"

  @impl true
  def run(args) do
    Mix.Task.run("app.start")

    {opts, _argv, _invalid} =
      OptionParser.parse(args,
        strict: [
          endpoint: :string,
          bank_code: :string,
          country: :string,
          product_id: :string,
          product_version: :string,
          customer_id: :string,
          system_id: :string,
          timeout: :integer
        ]
      )

    endpoint = required!(opts, :endpoint)
    country = Keyword.get(opts, :country, "280")
    bank_code = required!(opts, :bank_code)

    product_id =
      Keyword.get(opts, :product_id) ||
        System.get_env("FINTS_PRODUCT_ID")

    if is_nil(product_id) or product_id == "" do
      Mix.raise("missing --product-id (or FINTS_PRODUCT_ID)")
    end

    dialog_opts = [
      endpoint: endpoint,
      bank: %{country: country, bank_code: bank_code},
      product_name: product_id,
      product_version: Keyword.get(opts, :product_version, @default_product_version),
      timeout: Keyword.get(opts, :timeout, 30_000)
    ]

    dialog_opts =
      dialog_opts
      |> maybe_put(:customer_id, opts[:customer_id])
      |> maybe_put(:system_id, opts[:system_id])

    case FinTS.Dialog.fetch_params(dialog_opts) do
      {:ok, %{params: params}} ->
        print(params)

      {:error, reason} ->
        Mix.raise("FinTS BPD fetch failed: #{inspect(reason)}")
    end
  end

  defp required!(opts, key) do
    case Keyword.get(opts, key) do
      value when is_binary(value) and value != "" ->
        value

      _missing ->
        Mix.raise("missing --#{key |> Atom.to_string() |> String.replace("_", "-")}")
    end
  end

  defp maybe_put(opts, _key, nil), do: opts
  defp maybe_put(opts, key, value), do: Keyword.put(opts, key, value)

  defp print(params) do
    Mix.shell().info("BPD version: #{params.bpd_version}")
    Mix.shell().info("Bank: #{params.bank_name} (#{bank(params.bank_identifier)})")
    Mix.shell().info("Endpoint: #{params.communication_address}")
    Mix.shell().info("Max message length: #{params.max_message_length}")

    Mix.shell().info("TAN methods:")

    Enum.each(params.tan_methods, fn method ->
      Mix.shell().info("  #{method.code} #{method.name} (input #{method.max_length_input})")
    end)

    Mix.shell().info("PIN/TAN: #{inspect(params.pin_tan)}")

    Mix.shell().info("VoP: #{inspect(params.vop && params.vop.payment_order_segments)}")
    Mix.shell().info("camt: #{inspect(params.camt_formats)}")
    Mix.shell().info("SEPA: #{inspect(params.sepa_formats)}")
    Mix.shell().info("Instant: #{inspect(params.instant_formats)}")

    enabled =
      params.jobs
      |> Enum.filter(fn {_job, enabled?} -> enabled? end)
      |> Enum.map(&elem(&1, 0))
      |> Enum.sort()

    Mix.shell().info("Enabled jobs: #{Enum.join(enabled, ", ")}")
    Mix.shell().info("Accounts: #{length(params.accounts)}")
  end

  defp bank(nil), do: "unknown"

  defp bank(%{country: country, bank_code: bank_code}) do
    "#{country}:#{bank_code}"
  end
end
