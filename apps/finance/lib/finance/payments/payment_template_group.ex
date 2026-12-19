defmodule Finance.Payments.PaymentTemplateGroup do
  @moduledoc "A named folder for payment templates."
  use Ecto.Schema
  import Ecto.Changeset

  schema "payment_template_groups" do
    field :name, :string

    belongs_to :user, Finance.Accounts.User
    has_many :templates, Finance.Payments.PaymentTemplate, foreign_key: :group_id

    timestamps()
  end

  def changeset(group, attrs) do
    group
    |> cast(attrs, [:name])
    |> update_change(:name, &String.trim/1)
    |> validate_required([:name])
    |> validate_length(:name, max: 80)
    |> unique_constraint(:name,
      name: :payment_template_groups_user_id_name_index,
      message: "gibt es schon"
    )
  end
end
