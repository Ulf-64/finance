defmodule FinanceWeb.LoginThrottle do
  @moduledoc """
  Limits password guesses on the log-in form and on the session unlock.

  Failures are counted per key (the email address for log-ins, the user for
  unlocks) in an ETS table. After 10 failures within 15 minutes the key
  is blocked until the window ends; a successful attempt clears it. Keys are
  not IP based: behind `tailscale serve` every request comes from 127.0.0.1.
  """

  use GenServer

  @table __MODULE__
  @max_failures 10
  @window_ms :timer.minutes(15)

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(nil) do
    :ets.new(@table, [:named_table, :public, :set, write_concurrency: true])
    {:ok, nil}
  end

  @doc """
  `:ok` while `key` may try again, `{:error, :throttled}` once blocked.

  Never blocks in demo mode: the demo login is public, so blocking it would
  only let one visitor lock out the next.
  """
  def check(key) do
    case not Finance.Demo.enabled?() && lookup(key) do
      {count, _first_at} when count >= @max_failures -> {:error, :throttled}
      _ -> :ok
    end
  end

  @doc "Records a failed attempt for `key`."
  def fail(key) do
    {count, first_at} = lookup(key) || {0, now()}
    :ets.insert(@table, {key, count + 1, first_at})
    :ok
  end

  @doc "Clears the failures of `key` after a successful attempt."
  def reset(key) do
    :ets.delete(@table, key)
    :ok
  end

  @doc "The flash shown while a key is blocked."
  def message, do: "Zu viele Fehlversuche. Bitte in 15 Minuten erneut versuchen."

  # The window starts with the first failure; an expired entry counts as none.
  defp lookup(key) do
    case :ets.lookup(@table, key) do
      [{^key, count, first_at}] ->
        if now() - first_at < @window_ms, do: {count, first_at}, else: nil

      [] ->
        nil
    end
  end

  defp now, do: System.monotonic_time(:millisecond)
end
