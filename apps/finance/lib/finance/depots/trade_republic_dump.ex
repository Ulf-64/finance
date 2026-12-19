defmodule Finance.Depots.TradeRepublicDump do
  @moduledoc """
  Writes sample Trade Republic timeline events with their detail payloads to a
  JSON file, so the undocumented formats (trades, dividends, interest) can be
  inspected before the importer relies on them.

  Enabled by `TRADE_REPUBLIC_DUMP_DIR` (`config :finance, :trade_republic,
  dump_dir: ...`). IBANs and digit runs of eight or more digits (account and
  securities account numbers) are redacted; names in transfer events are not,
  so the file must be reviewed before it is shared.
  """

  require Logger

  @per_event_type 3
  @max_events 40

  @doc "Picks up to three events per event type, canceled events excluded."
  def sample(events) do
    events
    |> Enum.reject(&(&1["status"] == "canceled" or &1["id"] == nil))
    |> Enum.group_by(& &1["eventType"])
    |> Enum.flat_map(fn {_type, group} -> Enum.take(group, @per_event_type) end)
    |> Enum.take(@max_events)
  end

  @doc """
  Writes the event type counts and the samples (`{event, detail}` pairs, the
  detail being a payload or `{:error, reason}`) to a timestamped file in `dir`.
  Returns the path, or `nil` when the file could not be written.
  """
  def write(dir, events, samples) do
    counts = Enum.frequencies_by(events, &(&1["eventType"] || "unknown"))

    payload = %{
      "event_type_counts" => counts,
      "samples" =>
        Enum.map(samples, fn {event, detail} ->
          %{"event" => redact(event), "detail" => detail_payload(detail)}
        end)
    }

    stamp = DateTime.utc_now() |> DateTime.to_unix() |> Integer.to_string()
    path = Path.join(dir, "trade_republic_details-#{stamp}.json")

    with :ok <- File.mkdir_p(dir),
         :ok <- File.write(path, Jason.encode_to_iodata!(payload, pretty: true)) do
      Logger.info("Trade Republic: wrote #{length(samples)} timeline details to #{path}")
      path
    else
      {:error, reason} ->
        Logger.warning("Trade Republic: could not write timeline details: #{inspect(reason)}")
        nil
    end
  end

  defp detail_payload({:error, reason}), do: %{"error" => inspect(reason)}
  defp detail_payload(detail), do: redact(detail)

  @doc "Redacts IBANs and digit runs of eight or more digits in all strings."
  def redact(value) when is_map(value), do: Map.new(value, fn {k, v} -> {k, redact(v)} end)
  def redact(value) when is_list(value), do: Enum.map(value, &redact/1)

  def redact(value) when is_binary(value) do
    value
    |> String.replace(~r/\b[A-Z]{2}\d{2}(?:\s?[A-Z0-9]){11,30}\b/, "<IBAN>")
    |> String.replace(~r/\d{8,}/, "<NUMBER>")
  end

  def redact(value), do: value
end
