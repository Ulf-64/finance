defmodule Finance.CapitalIncome do
  @moduledoc """
  One interest, dividend or fund distribution payment, either to a depot's bank
  (broker timeline) or to a settlement/savings account (booked transaction).
  Amounts are in EUR; `gross_eur` is before tax.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias Finance.Account
  alias Finance.Depot

  @kinds ~w(interest dividend distribution)
  @sources ~w(trade_republic comdirect fints account)

  schema "capital_incomes" do
    field :kind, :string
    field :isin, :string
    field :name, :string
    field :received_on, :date
    field :gross_eur, :decimal
    field :tax_withheld_eur, :decimal
    field :source, :string
    field :external_id, :string

    belongs_to :depot, Depot
    belongs_to :account, Account

    timestamps()
  end

  # `depot_id` and `account_id` are set programmatically by
  # `Finance.CapitalIncomes`, never cast from user input.
  def changeset(income, attrs) do
    income
    |> cast(attrs, [
      :kind,
      :isin,
      :name,
      :received_on,
      :gross_eur,
      :tax_withheld_eur,
      :source,
      :external_id
    ])
    |> validate_required([:kind, :name, :received_on, :gross_eur, :source, :external_id])
    |> validate_inclusion(:kind, @kinds)
    |> validate_inclusion(:source, @sources)
    |> validate_number(:gross_eur, greater_than: 0)
    |> validate_number(:tax_withheld_eur, greater_than_or_equal_to: 0)
    |> validate_length(:isin, is: 12)
    |> unique_constraint([:depot_id, :source, :external_id])
    |> unique_constraint([:account_id, :source, :external_id])
  end

  @doc """
  Builds a changeset with its owner (`depot_id` and/or `account_id`) from a
  trusted internal map. At least one owner is required.
  """
  def import_changeset(attrs) do
    %__MODULE__{}
    |> changeset(Map.drop(attrs, [:depot_id, :account_id]))
    |> put_change(:depot_id, Map.get(attrs, :depot_id))
    |> put_change(:account_id, Map.get(attrs, :account_id))
    |> validate_owner()
  end

  defp validate_owner(changeset) do
    depot_id = get_field(changeset, :depot_id)
    account_id = get_field(changeset, :account_id)

    if depot_id || account_id do
      changeset
    else
      add_error(changeset, :depot_id, "must belong to a depot or account")
    end
  end
end
