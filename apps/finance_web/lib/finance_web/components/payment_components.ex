defmodule FinanceWeb.PaymentComponents do
  @moduledoc """
  Shared building blocks of the payment pages: the sub-navigation and the
  recipient fields with autocomplete from the saved recipient list.
  """

  use Phoenix.Component

  import FinanceWeb.CoreComponents

  @tabs [
    {:outbox, "Ausgangskorb", "/payments"},
    {:templates, "Vorlagen", "/payments/templates"},
    {:standing_orders, "Daueraufträge", "/payments/standing-orders"},
    {:direct_debits, "Lastschriften", "/payments/direct-debits"},
    {:mandates, "Mandate", "/payments/mandates"},
    {:recipients, "Empfänger", "/payments/recipients"}
  ]

  attr :active, :atom, required: true

  def payment_tabs(assigns) do
    assigns = assign(assigns, :tabs, @tabs)

    ~H"""
    <nav id="payment-tabs" class="mb-6 flex gap-1 overflow-x-auto border-b border-base-300">
      <.link
        :for={{key, label, path} <- @tabs}
        id={"payment-tab-#{key}"}
        navigate={path}
        class={[
          "-mb-px whitespace-nowrap border-b-2 px-3 py-2 text-sm transition-colors",
          if(key == @active,
            do: "border-primary font-medium text-base-content",
            else: "border-transparent text-base-content/60 hover:text-base-content"
          )
        ]}
      >
        {label}
      </.link>
    </nav>
    """
  end

  @doc """
  Name, IBAN and BIC inputs. The name input suggests saved recipients; the
  LiveView fills IBAN and BIC through `autofill_recipient/2` on change.
  """
  attr :form, Phoenix.HTML.Form, required: true
  attr :recipients, :list, required: true

  def creditor_fields(assigns) do
    ~H"""
    <datalist id="recipient-suggestions">
      <option :for={r <- @recipients} value={r.name}>{r.iban}</option>
    </datalist>
    <.input
      field={@form[:creditor_name]}
      label="Empfänger"
      list="recipient-suggestions"
      autocomplete="off"
      required
    />
    <div class="grid grid-cols-1 gap-x-3 sm:grid-cols-2">
      <.input
        field={@form[:creditor_iban]}
        label="IBAN des Empfängers"
        placeholder="DE00 0000 0000 0000 0000 00"
        class={input_class() <> " font-mono"}
        required
      />
      <.input
        field={@form[:creditor_bic]}
        label="BIC (optional)"
        class={input_class() <> " font-mono"}
      />
    </div>
    """
  end

  @doc """
  Fills IBAN and BIC from the recipient list when the entered name matches a
  saved recipient and no IBAN was typed yet.
  """
  def autofill_recipient(attrs, recipients) do
    name = attrs |> Map.get("creditor_name", "") |> to_string() |> String.trim()
    iban = attrs |> Map.get("creditor_iban", "") |> to_string() |> String.trim()

    case iban == "" && Enum.find(recipients, &(&1.name == name)) do
      %{} = recipient ->
        Map.merge(attrs, %{
          "creditor_iban" => recipient.iban,
          "creditor_bic" => recipient.bic || ""
        })

      _ ->
        attrs
    end
  end

  def payment_type_options do
    [{"SEPA-Überweisung (Standard)", "SEPA"}, {"SEPA-Instant (Sofortüberweisung)", "INST_SEPA"}]
  end

  def account_options(accounts) do
    Enum.map(accounts, fn a ->
      {"#{a.name}#{if a.bank, do: " · #{a.bank}"} · #{a.iban}", a.id}
    end)
  end
end
