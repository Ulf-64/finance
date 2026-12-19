defmodule Finance.TransactionsFixtures do
  @moduledoc """
  This module defines test helpers for creating
  entities via the `Finance.Transactions` context.
  """

  alias Finance.Repo

  # Provider-synced fields are not cast by the user-facing changeset; tests
  # that exercise foreign-currency bookings set them directly.
  @provider_fields ~w(
    currency
    original_amount
    original_currency
    exchange_rate
    charges
    charges_currency
    compensation_amount
    compensation_currency
    original_eur_amount
  )a

  def valid_transaction_attributes(attrs \\ %{}) do
    # `purpose` is part of the dedup unique index, so vary it per call to
    # prevent collisions when tests build multiple fixtures with defaults.
    unique = System.unique_integer([:positive])

    Enum.into(attrs, %{
      booking_date: ~D[2026-01-15],
      value_date: ~D[2026-01-16],
      status: "Gebucht",
      payer: "Max Mustermann",
      payee: "Stadtwerke",
      purpose: "Stromrechnung ##{unique}",
      # No default `transaction_type`: a direct debit groups subscriptions by
      # IBAN, and this shared default IBAN would merge every fixture into one.
      iban: "DE89370400440532013000",
      amount: "-42.50",
      creditor_id: "DE98ZZZ09999999999",
      mandate_reference: "M-12345",
      customer_reference: "K-67890"
    })
  end

  def transaction_fixture(scope, attrs \\ %{}) do
    {provider_fields, attrs} = Map.split(attrs, @provider_fields)

    {:ok, transaction} =
      Finance.Transactions.create_transaction(scope, valid_transaction_attributes(attrs))

    if provider_fields == %{} do
      Finance.Transactions.get_transaction!(scope, transaction.id)
    else
      transaction
      |> Ecto.Changeset.change(provider_fields)
      |> Repo.update!()
      |> then(fn transaction ->
        Repo.preload(transaction, [:group, parts: :group])
      end)
    end
  end

  def group_fixture(scope, name \\ "Test Group") do
    {:ok, group} = Finance.Transactions.find_or_create_group(scope.user.id, name)
    group
  end
end
