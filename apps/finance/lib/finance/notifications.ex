defmodule Finance.Notifications do
  @moduledoc """
  Turns the analyses this app already runs into push messages, so the user
  hears about a breached budget or a coming shortfall instead of having to
  open the page that happens to show it.

  ## Why on import, not on a timer

  Nothing in this app changes between two CSV imports: the balances, the
  budgets and the subscription detection all read the same rows. A daily cron
  would recompute identical results and, without dedup, resend identical
  messages. So the checks run when the data actually moves — after an import,
  and again once the classification queue drains (budget and anomaly checks
  need categories, which the classification agent fills in asynchronously).

  ## Why that's safe to run repeatedly

  Every alert carries a key identifying the occasion rather than the moment
  (see `Finance.Notifications.Alert`). Delivery records the key first and
  sends second: a failed send costs one message, whereas sending before
  recording would resend on every later run. Same trade-off, and the same
  reasoning, as `Finance.Contracts.analyze/2`.
  """

  import Ecto.Query

  alias Finance.Accounts.Scope
  alias Finance.Contract
  alias Finance.Contracts.Deadline
  alias Finance.Liquidity
  alias Finance.NotificationSetting
  alias Finance.Notifications.Alert
  alias Finance.Notifications.TelegramChannel
  alias Finance.Notifier
  alias Finance.Repo
  alias Finance.SentNotification
  alias Finance.Transactions

  # Marks the first-ever check for a user. Its presence means the existing
  # subscriptions have been recorded as known, so only genuinely new ones are
  # announced from then on.
  @seed_key "subscriptions:seeded"

  # Same idea for booking anomalies and subscription price changes, which
  # were added later. A separate marker, so users seeded before they existed
  # still get their current history recorded silently once.
  @seed_anomalies_key "booking-anomalies-and-prices:seeded"

  ## Settings

  @doc """
  The user's alert settings, creating the defaults on first access so callers
  never deal with a `nil`.
  """
  @spec get_settings(Scope.t()) :: NotificationSetting.t()
  def get_settings(%Scope{} = scope) do
    case Repo.get_by(NotificationSetting, user_id: scope.user.id) do
      nil -> insert_default_settings(scope)
      setting -> setting
    end
  end

  @spec change_settings(NotificationSetting.t(), map()) :: Ecto.Changeset.t()
  def change_settings(%NotificationSetting{} = setting, attrs \\ %{}),
    do: NotificationSetting.changeset(setting, attrs)

  @spec update_settings(NotificationSetting.t(), map()) ::
          {:ok, NotificationSetting.t()} | {:error, Ecto.Changeset.t()}
  def update_settings(%NotificationSetting{} = setting, attrs) do
    setting
    |> NotificationSetting.changeset(attrs)
    |> Repo.update()
  end

  defp insert_default_settings(scope) do
    %NotificationSetting{user_id: scope.user.id}
    |> NotificationSetting.changeset(%{})
    |> Repo.insert(on_conflict: :nothing, conflict_target: :user_id)
    |> case do
      # `on_conflict: :nothing` yields a struct without an id when a
      # concurrent caller won the race; re-read to get theirs.
      {:ok, %NotificationSetting{id: nil}} ->
        Repo.get_by!(NotificationSetting, user_id: scope.user.id)

      {:ok, setting} ->
        setting
    end
  end

  ## Channels

  @doc """
  The saved Telegram channel, or an unsaved default when it was never set up
  (delivery then still uses the environment, see `Finance.Notifier.Telegram`).
  """
  @spec get_telegram_channel() :: TelegramChannel.t()
  def get_telegram_channel, do: Repo.one(TelegramChannel) || %TelegramChannel{}

  @spec change_telegram_channel(TelegramChannel.t(), map()) :: Ecto.Changeset.t()
  def change_telegram_channel(%TelegramChannel{} = channel, attrs \\ %{}),
    do: TelegramChannel.changeset(channel, attrs)

  @spec update_telegram_channel(TelegramChannel.t(), map()) ::
          {:ok, TelegramChannel.t()} | {:error, Ecto.Changeset.t()}
  def update_telegram_channel(%TelegramChannel{} = channel, attrs) do
    channel
    |> TelegramChannel.changeset(attrs)
    |> Repo.insert_or_update()
  end

  @doc """
  Sends a test message through Telegram alone and returns the outcome, so the
  settings page can say why nothing arrived.
  """
  @spec send_telegram_test() :: :ok | {:error, term()}
  def send_telegram_test do
    Finance.Notifier.Telegram.send_test(
      "✅ <b>Finance</b> — Testnachricht. Telegram ist eingerichtet."
    )
  end

  ## Checks

  @doc """
  Runs every enabled check for `scope` and delivers the alerts that haven't
  been sent yet. Returns the number of messages actually pushed.

  Options are forwarded to the liquidity forecast (`:today`), which lets tests
  pin the reference date.
  """
  @spec run_checks(Scope.t(), keyword()) :: non_neg_integer()
  def run_checks(%Scope{} = scope, opts \\ []) do
    settings = get_settings(scope)

    # Unconditionally, even when subscription alerts are off: otherwise
    # switching them on later would announce years of history at once.
    seed_known_subscriptions(scope)
    seed_known_anomalies(scope)

    [
      {settings.budget_alerts, fn -> budget_alerts(scope, opts) end},
      {settings.anomaly_alerts, fn -> anomaly_alerts(scope) end},
      {settings.subscription_alerts, fn -> subscription_alerts(scope) end},
      {settings.liquidity_alerts, fn -> liquidity_alerts(scope, settings, opts) end}
    ]
    |> Enum.filter(&elem(&1, 0))
    |> Enum.flat_map(fn {_enabled, build} -> build.() end)
    |> Enum.count(&deliver(scope, &1))
  end

  @doc """
  Fire-and-forget variant used by the import and classification paths.
  Delivery must never hold up or fail the work that produced the data.
  """
  @spec run_checks_async(integer()) :: :ok
  def run_checks_async(user_id) when is_integer(user_id) do
    alias Finance.Notifications.NotificationAgent

    if Application.get_env(:finance, :auto_notify, true) do
      # `data` becomes the action's params verbatim, so the keys must be
      # atoms — the NimbleOptions schema on RunChecks won't match strings.
      signal =
        Jido.Signal.new!(%{
          type: "run_notification_checks",
          source: "/finance/notifications",
          data: %{user_id: user_id}
        })

      case Finance.Jido.whereis(NotificationAgent.id()) do
        pid when is_pid(pid) -> Jido.AgentServer.cast(pid, signal)
        _ -> :ok
      end
    end

    :ok
  end

  defp budget_alerts(scope, opts) do
    today = today(opts)

    scope
    |> Transactions.budgets_with_current_spend(today: today)
    |> Enum.filter(&(&1.progress_pct >= 100))
    |> Enum.map(&Alert.budget_exceeded/1)
  end

  defp anomaly_alerts(scope) do
    category_alerts = Enum.map(Transactions.detect_anomalies(scope), &Alert.anomaly/1)

    booking_alerts =
      Enum.map(Transactions.detect_booking_anomalies(scope), &Alert.booking_anomaly/1)

    category_alerts ++ booking_alerts
  end

  defp subscription_alerts(scope) do
    scope
    |> active_subscriptions()
    |> Enum.flat_map(fn subscription ->
      [Alert.new_subscription(subscription)] ++ price_increase_alert(subscription)
    end)
  end

  defp price_increase_alert(%{price_anomaly: %{} = change} = subscription) do
    # Only a rise is "silently more expensive"; a cheaper renewal is good news
    # and already visible on /subscriptions. A `:variable` series (usage-based
    # bills) swings past the 10 % price threshold as a matter of course, and
    # every swing would carry new amounts and thus a new dedup key.
    if change.delta_pct > 0 and subscription.stability != :variable,
      do: [Alert.subscription_price_increase(subscription)],
      else: []
  end

  defp price_increase_alert(_subscription), do: []

  defp liquidity_alerts(scope, settings, opts) do
    forecast = Liquidity.forecast(scope, opts)

    # No accounts and no recurring items means a flat zero line — a warning
    # there would be about missing data, not about money. `tight?/2` is the
    # same rule the dashboard uses.
    if Liquidity.tight?(forecast, settings.liquidity_threshold) do
      [Alert.low_liquidity(forecast, settings.liquidity_threshold)]
    else
      []
    end
  end

  defp today(opts), do: Keyword.get(opts, :today, Date.utc_today())

  defp active_subscriptions(scope) do
    scope
    |> Transactions.detect_subscriptions()
    |> Enum.filter(&(&1.status == :active))
  end

  @doc """
  Reminds of cancellation deadlines within the user's reminder window
  (`contract_reminder_days`). Run daily by `Finance.Contracts.DeadlineWorker`,
  because a deadline approaches without any import. Returns the number of
  messages pushed; each deadline goes out once.
  """
  @spec remind_contract_deadlines(Scope.t(), Date.t()) :: non_neg_integer()
  def remind_contract_deadlines(%Scope{} = scope, today \\ Date.utc_today()) do
    settings = get_settings(scope)

    if settings.contract_deadline_alerts do
      horizon = Date.add(today, settings.contract_reminder_days)

      from(c in Contract, where: c.user_id == ^scope.user.id and not is_nil(c.notice_months))
      |> Repo.all()
      |> Enum.flat_map(&contract_deadline_alert(&1, today, horizon))
      |> Enum.count(&deliver(scope, &1))
    else
      0
    end
  end

  defp contract_deadline_alert(contract, today, horizon) do
    case Deadline.next(contract, today) do
      %{deadline: deadline} = next ->
        if Date.compare(deadline, horizon) == :gt,
          do: [],
          else: [Alert.contract_deadline(contract, next)]

      nil ->
        []
    end
  end

  ## Delivery

  # Record first, then send — see the moduledoc. Returns true when a message
  # went out, false when this alert was already delivered earlier.
  defp deliver(scope, %{key: key, text: text}) do
    case record(scope, key) do
      :recorded ->
        Notifier.notify(text)
        true

      :duplicate ->
        false
    end
  end

  # The unique index is the dedup, not a prior SELECT: two checks racing after
  # an import would both read "not sent yet" and both deliver.
  defp record(scope, key) do
    %SentNotification{user_id: scope.user.id, key: key}
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.unique_constraint([:user_id, :key],
      name: :sent_notifications_user_id_key_index
    )
    |> Repo.insert()
    |> case do
      {:ok, _} -> :recorded
      {:error, _changeset} -> :duplicate
    end
  end

  # On the very first run every subscription in the imported history looks
  # new. Record them all silently; from the next run on, "new" means new.
  defp seed_known_subscriptions(scope) do
    case record(scope, @seed_key) do
      :duplicate ->
        :ok

      :recorded ->
        now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

        rows =
          Enum.map(active_subscriptions(scope), fn subscription ->
            %{
              user_id: scope.user.id,
              key: Alert.subscription_key(subscription),
              inserted_at: now
            }
          end)

        Repo.insert_all(SentNotification, rows, on_conflict: :nothing)
        :ok
    end
  end

  # Booking anomalies and price changes already in the history are not news
  # either: without this, the first check after they were introduced (or
  # after enabling alerts) would announce up to 18 months of them at once.
  defp seed_known_anomalies(scope) do
    case record(scope, @seed_anomalies_key) do
      :duplicate ->
        :ok

      :recorded ->
        now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

        booking_keys =
          Enum.map(Transactions.detect_booking_anomalies(scope), &Alert.booking_anomaly(&1).key)

        price_keys =
          for subscription <- active_subscriptions(scope),
              subscription.price_anomaly,
              do: Alert.subscription_price_key(subscription)

        rows =
          for key <- booking_keys ++ price_keys do
            %{user_id: scope.user.id, key: key, inserted_at: now}
          end

        Repo.insert_all(SentNotification, rows, on_conflict: :nothing)
        :ok
    end
  end

  ## Diagnostics

  @doc """
  Sends a fixed message so the user can verify the Telegram wiring from the
  settings page. Bypasses the settings switches — it's an explicit action.
  """
  @spec send_test_message() :: :ok
  def send_test_message do
    Notifier.notify("✅ <b>Finance</b> — Testnachricht. Die Benachrichtigungen funktionieren.")
  end

  @doc """
  Drops the user's dedup history, so the next check re-announces everything
  currently true. Backs the "Verlauf zurücksetzen" action; also the escape
  hatch if an alert was missed because delivery failed after the key was
  recorded.
  """
  @spec reset_history(Scope.t()) :: non_neg_integer()
  def reset_history(%Scope{} = scope) do
    {count, _} =
      SentNotification
      |> where(user_id: ^scope.user.id)
      |> Repo.delete_all()

    count
  end

  @doc """
  Number of alerts already delivered — shown on the settings page so the
  dedup ledger isn't invisible magic.
  """
  @spec sent_count(Scope.t()) :: non_neg_integer()
  def sent_count(%Scope{} = scope) do
    SentNotification
    |> where([s], s.user_id == ^scope.user.id and s.key not in ^[@seed_key, @seed_anomalies_key])
    |> Repo.aggregate(:count)
  end
end
