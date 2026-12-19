defmodule Finance.Repo.Migrations.CreateMerchantIcons do
  use Ecto.Migration

  def change do
    create table(:merchant_icons) do
      # The canonical merchant key (see FinanceWeb.MerchantIcon.key/1). Treated
      # as an opaque string here — the context only stores and serves bytes, it
      # doesn't decide what a merchant is.
      add :merchant_key, :string, null: false
      add :content_type, :string, null: false
      add :data, :binary, null: false
      add :byte_size, :integer, null: false
      # "upload" (user supplied the file) or "fetch" (pulled from source_url).
      add :source, :string, null: false
      add :source_url, :string

      add :user_id, references(:users, on_delete: :delete_all), null: false

      timestamps()
    end

    create unique_index(:merchant_icons, [:user_id, :merchant_key])
  end
end
