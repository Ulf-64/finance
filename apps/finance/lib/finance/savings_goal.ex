defmodule Finance.SavingsGoal do
  use Ecto.Schema
  import Ecto.Changeset

  schema "savings_goals" do
    field :name, :string
    field :target_amount, :decimal
    field :current_amount, :decimal, default: Decimal.new(0)
    field :target_date, :date
    field :description, :string

    belongs_to :user, Finance.Accounts.User

    timestamps()
  end

  @fields ~w(name target_amount current_amount target_date description)a

  def changeset(goal, attrs) do
    goal
    |> cast(attrs, @fields)
    |> validate_required([:name, :target_amount])
    |> validate_number(:target_amount, greater_than: 0)
    |> validate_number(:current_amount, greater_than_or_equal_to: 0)
    |> unique_constraint(:name, name: :savings_goals_user_id_name_index)
  end

  @doc """
  Progress as a float percentage (e.g. 73.5 for 73.5%). Caps at no upper
  bound — values over 100 indicate the goal has been exceeded.
  """
  def progress_pct(%__MODULE__{
        target_amount: %Decimal{} = target,
        current_amount: %Decimal{} = current
      }) do
    if Decimal.equal?(target, 0) do
      0.0
    else
      current
      |> Decimal.div(target)
      |> Decimal.mult(100)
      |> Decimal.to_float()
    end
  end
end
