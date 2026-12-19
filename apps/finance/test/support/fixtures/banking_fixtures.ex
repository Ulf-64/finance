defmodule Finance.BankingFixtures do
  @moduledoc """
  Test helpers for bank connections. A connection is inserted as `pending`
  by `BankConnection.changeset/2`; the status/consent fields are applied with
  the completion changeset afterwards.
  """

  alias Finance.Banking.BankConnection
  alias Finance.Repo

  def bank_connection_fixture(scope, attrs \\ %{}) do
    attrs =
      Enum.into(attrs, %{
        provider: "stub",
        aspsp_name: "DKB",
        aspsp_country: "DE",
        status: "active"
      })

    connection =
      %BankConnection{user_id: scope.user.id}
      |> BankConnection.changeset(attrs)
      |> Repo.insert!()

    connection
    |> BankConnection.complete_changeset(%{
      status: attrs.status,
      consent_valid_until: attrs[:consent_valid_until],
      last_consent_reminder_at: attrs[:last_consent_reminder_at]
    })
    |> Repo.update!()
  end
end
