defmodule Finance.Tax.FundPriceWorker do
  @moduledoc """
  Daily cron job that fetches the missing year-end fund prices of every user
  with a depot (see `Finance.Tax.fetch_fund_prices/1`). Cheap when nothing is
  missing: it only asks the price source for prices not stored yet.
  """

  use Oban.Worker, queue: :default, max_attempts: 3

  import Ecto.Query

  alias Finance.Accounts.Scope
  alias Finance.Accounts.User
  alias Finance.Depot
  alias Finance.Repo
  alias Finance.Tax

  @impl Oban.Worker
  def perform(_job) do
    from(u in User, where: u.id in subquery(from(d in Depot, select: d.user_id)))
    |> Repo.all()
    |> Enum.each(&Tax.fetch_fund_prices(Scope.for_user(&1)))

    :ok
  end
end
