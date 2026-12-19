defmodule Finance.Banking.PinCache do
  @moduledoc """
  Keeps FinTS PINs in memory so a sync does not ask for them every time.

  PINs never touch the disk or the database: they live in this process only
  and are gone after the TTL (24 hours by default) or a restart. Each PIN is
  wrapped in a closure so it does not show up in `:sys.get_state/1`, crash
  reports or log output.
  """

  use Agent

  @ttl_ms :timer.hours(24)

  def start_link(_opts), do: Agent.start_link(fn -> %{} end, name: __MODULE__)

  @doc "Returns the cached PIN for `key`, or `nil` when none is cached or it expired."
  @spec fetch(term()) :: String.t() | nil
  def fetch(key) do
    now = now()

    Agent.get_and_update(__MODULE__, fn entries ->
      entries = drop_expired(entries, now)

      case entries do
        %{^key => {secret, _expires_at}} -> {secret.(), entries}
        _other -> {nil, entries}
      end
    end)
  end

  @doc "Caches `pin` for `key` for `ttl_ms` milliseconds."
  @spec put(term(), String.t(), non_neg_integer()) :: :ok
  def put(key, pin, ttl_ms \\ @ttl_ms) when is_binary(pin) do
    now = now()

    Agent.update(__MODULE__, fn entries ->
      entries
      |> drop_expired(now)
      |> Map.put(key, {fn -> pin end, now + ttl_ms})
    end)
  end

  @doc "Forgets the PIN for `key`."
  @spec delete(term()) :: :ok
  def delete(key), do: Agent.update(__MODULE__, &Map.delete(&1, key))

  @doc "Whether a valid PIN is cached for `key`."
  @spec cached?(term()) :: boolean()
  def cached?(key), do: not is_nil(fetch(key))

  defp drop_expired(entries, now) do
    Map.reject(entries, fn {_key, {_secret, expires_at}} -> expires_at <= now end)
  end

  defp now, do: System.monotonic_time(:millisecond)
end
