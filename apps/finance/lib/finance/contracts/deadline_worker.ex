defmodule Finance.Contracts.DeadlineWorker do
  @moduledoc """
  Daily cron job that reminds every user of upcoming contract cancellation
  deadlines (see `Finance.Notifications.remind_contract_deadlines/2`).
  """

  use Oban.Worker, queue: :default, max_attempts: 3

  import Ecto.Query

  alias Finance.Accounts.Scope
  alias Finance.Accounts.User
  alias Finance.Contract
  alias Finance.Notifications
  alias Finance.Repo

  @impl Oban.Worker
  def perform(_job) do
    today = Date.utc_today()

    from(u in User,
      where:
        u.id in subquery(
          from(c in Contract, where: not is_nil(c.notice_months), select: c.user_id)
        )
    )
    |> Repo.all()
    |> Enum.each(&Notifications.remind_contract_deadlines(Scope.for_user(&1), today))

    :ok
  end
end
