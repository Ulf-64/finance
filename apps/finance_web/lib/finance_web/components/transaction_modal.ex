defmodule FinanceWeb.TransactionModal do
  @moduledoc """
  The "Umsatz hinzufügen/bearbeiten" dialog, shared by the transaction list
  and the dashboard. The host LiveView handles the `close_transaction_form`
  and `save_transaction` events and stores the result of `build_form/1`.
  """

  use Phoenix.Component

  import FinanceWeb.CoreComponents

  alias Finance.Transaction
  alias Finance.Transactions

  @doc "Builds the dialog form for `transaction`."
  def build_form(transaction) do
    transaction
    |> Ecto.Changeset.change()
    |> to_form()
  end

  @doc """
  Creates (`:new`) or updates the edited transaction. Bookings without a
  category go through the rules; subscribers get the reloaded transaction.
  """
  @spec save(Finance.Accounts.Scope.t(), :new | Transaction.t(), map()) ::
          {:ok, Transaction.t()} | {:error, Ecto.Changeset.t()}
  def save(scope, editing, attrs) do
    result =
      case editing do
        :new -> Transactions.create_transaction(scope, attrs)
        %Transaction{} = transaction -> Transactions.update_transaction(transaction, attrs)
      end

    with {:ok, transaction} <- result do
      if is_nil(transaction.group_id), do: Transactions.reclassify(transaction)

      reloaded = Transactions.get_transaction!(scope, transaction.id)
      Transactions.broadcast(scope.user.id, {:transaction_updated, reloaded})
      {:ok, reloaded}
    end
  end

  attr :form, :any, required: true
  attr :accounts, :list, required: true
  attr :groups, :list, required: true
  attr :new?, :boolean, required: true

  def transaction_modal(assigns) do
    ~H"""
    <div
      id="transaction-modal"
      class="fixed inset-0 z-50 flex items-end justify-center bg-black/40 sm:items-center sm:p-4"
      phx-window-keydown="close_transaction_form"
      phx-key="escape"
    >
      <%!-- On phones the dialog is a bottom sheet: header and buttons stay
            in place, only the fields scroll. Fields use 16px text there,
            smaller text makes iOS zoom in on focus. --%>
      <div class="flex max-h-[90dvh] w-full max-w-2xl flex-col rounded-t-2xl border border-base-300 bg-base-100 pb-[env(safe-area-inset-bottom)] shadow-xl sm:rounded-lg sm:pb-0">
        <div class="flex items-baseline justify-between border-b border-base-300 px-5 py-3">
          <h2 class="text-sm font-medium">
            {if @new?, do: "Umsatz hinzufügen", else: "Umsatz bearbeiten"}
          </h2>
          <button
            type="button"
            phx-click="close_transaction_form"
            aria-label="Schließen"
            class="text-base-content/40 hover:text-base-content"
          >
            <.icon name="hero-x-mark" class="size-4" />
          </button>
        </div>

        <.form
          for={@form}
          id="transaction-form"
          phx-submit="save_transaction"
          class="flex min-h-0 flex-1 flex-col"
        >
          <div class="min-h-0 flex-1 space-y-4 overflow-y-auto px-5 py-4">
            <div class="grid grid-cols-1 gap-3 sm:grid-cols-3">
              <div>
                <label class="text-xs text-base-content/70">Betrag (€)</label>
                <input
                  type="number"
                  step="0.01"
                  name={@form[:amount].name}
                  value={Phoenix.HTML.Form.normalize_value("number", @form[:amount].value)}
                  required
                  placeholder="-12.34"
                  class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-base sm:text-sm text-right font-mono tabular-nums"
                />
                <p
                  :for={msg <- Enum.map(@form[:amount].errors, &translate_error/1)}
                  class="mt-1 text-xs text-error"
                >
                  {msg}
                </p>
              </div>
              <div>
                <label class="text-xs text-base-content/70">Buchungsdatum</label>
                <input
                  type="date"
                  name={@form[:booking_date].name}
                  value={Phoenix.HTML.Form.normalize_value("date", @form[:booking_date].value)}
                  required
                  class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-base sm:text-sm"
                />
                <p
                  :for={msg <- Enum.map(@form[:booking_date].errors, &translate_error/1)}
                  class="mt-1 text-xs text-error"
                >
                  {msg}
                </p>
              </div>
              <div>
                <label class="text-xs text-base-content/70">
                  Wertstellung <span class="text-base-content/40">— optional</span>
                </label>
                <input
                  type="date"
                  name={@form[:value_date].name}
                  value={Phoenix.HTML.Form.normalize_value("date", @form[:value_date].value)}
                  class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-base sm:text-sm"
                />
              </div>
            </div>

            <div class="grid grid-cols-1 gap-3 sm:grid-cols-2">
              <div>
                <label class="text-xs text-base-content/70">Konto</label>
                <select
                  name={@form[:account_id].name}
                  required
                  class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-base sm:text-sm"
                >
                  <option value="">— Konto wählen —</option>
                  <option
                    :for={account <- @accounts}
                    value={account.id}
                    selected={to_string(account.id) == to_string(@form[:account_id].value)}
                  >
                    {account.name}
                  </option>
                </select>
                <p
                  :for={msg <- Enum.map(@form[:account_id].errors, &translate_error/1)}
                  class="mt-1 text-xs text-error"
                >
                  {msg}
                </p>
              </div>
              <div>
                <label class="text-xs text-base-content/70">Kategorie</label>
                <select
                  name={@form[:group_id].name}
                  class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-base sm:text-sm"
                >
                  <option value="">— keine Kategorie —</option>
                  <option
                    :for={{label, id} <- @groups}
                    value={id}
                    selected={to_string(id) == to_string(@form[:group_id].value)}
                  >
                    {label}
                  </option>
                </select>
              </div>
            </div>

            <div class="grid grid-cols-1 gap-3 sm:grid-cols-2">
              <div>
                <label class="text-xs text-base-content/70">Empfänger</label>
                <input
                  type="text"
                  name={@form[:payee].name}
                  value={Phoenix.HTML.Form.normalize_value("text", @form[:payee].value)}
                  placeholder="z. B. Supermarkt"
                  class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-base sm:text-sm"
                />
              </div>
              <div>
                <label class="text-xs text-base-content/70">Zahler</label>
                <input
                  type="text"
                  name={@form[:payer].name}
                  value={Phoenix.HTML.Form.normalize_value("text", @form[:payer].value)}
                  placeholder="z. B. Arbeitgeber"
                  class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-base sm:text-sm"
                />
              </div>
            </div>

            <div>
              <label class="text-xs text-base-content/70">Verwendungszweck</label>
              <input
                type="text"
                name={@form[:purpose].name}
                value={Phoenix.HTML.Form.normalize_value("text", @form[:purpose].value)}
                placeholder="z. B. Wocheneinkauf"
                class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-base sm:text-sm"
              />
            </div>

            <div class="grid grid-cols-1 gap-3 sm:grid-cols-2">
              <div>
                <label class="text-xs text-base-content/70">
                  Tags <span class="text-base-content/40">— durch Komma getrennt</span>
                </label>
                <input
                  type="text"
                  name={@form[:tags].name}
                  value={Enum.join(@form[:tags].value || [], ", ")}
                  placeholder="z. B. bar, urlaub"
                  class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-base sm:text-sm"
                />
              </div>
              <div>
                <label class="text-xs text-base-content/70">Notiz</label>
                <textarea
                  name={@form[:notes].name}
                  rows="2"
                  placeholder="Persönlicher Vermerk…"
                  class="mt-1 block w-full rounded-md border border-base-300 bg-base-100 px-3 py-1.5 text-base sm:text-sm"
                >{@form[:notes].value}</textarea>
              </div>
            </div>

            <p class="text-xs text-base-content/50">
              Negative Beträge sind Ausgaben, positive Einnahmen. Ohne Kategorie greifen die Regeln.
            </p>
          </div>

          <div class="flex justify-end gap-2 border-t border-base-300 px-5 py-3">
            <button
              type="button"
              phx-click="close_transaction_form"
              class="rounded-md border border-base-300 px-3 py-1.5 text-sm hover:bg-base-200"
            >
              Abbrechen
            </button>
            <button
              type="submit"
              class="rounded-md bg-primary px-3 py-1.5 text-sm font-medium text-primary-content hover:opacity-90"
            >
              Speichern
            </button>
          </div>
        </.form>
      </div>
    </div>
    """
  end
end
