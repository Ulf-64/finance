defmodule FinTS.Transactions do
  @moduledoc """
  Fetches account transactions with `HKCAZ` (camt) or `HKKAZ` (MT940).

  The bank parameters decide which job is used:

    * `HKCAZ` when the UPD allows it and the BPD has `HICAZS`
    * otherwise `HKKAZ` when the UPD allows it and the BPD has `HIKAZS`
    * otherwise `{:error, {:not_cleared, account}}`

  The requested period is split into windows of the bank's storage duration
  (`HICAZS`/`HIKAZS`). A response may be split over several `HICAZ`/`HIKAZ`
  segments; the `HIRMS 3040` touchdown point continues the fetch until the
  bank returns no further point.

  Booked and pending entries are returned as `FinTS.Transaction` structs;
  pending entries have `status: :pending`.
  """

  alias FinTS.{Camt, Dialog, Mt940, Params, Quirks, Segments, VoP}

  @default_camt_format "urn:iso:std:iso:20022:tech:xsd:camt.052.001.02"
  @default_max_days 90
  @max_pages 50

  @type transaction :: FinTS.Transaction.t()

  @doc """
  Fetches all transactions of `account` between `from` and `to`.

  Options:

    * `:on_challenge` – callback for PIN/TAN challenges
    * `:bics` – map of bank code to BIC, see `FinTS.Quirks.bic/2`
  """
  @spec fetch(Dialog.session(), map(), Date.t(), Date.t(), keyword()) ::
          {:ok, [transaction()], Dialog.session()}
          | {:tan, FinTS.Challenge.t(), Dialog.session()}
          | {:error, term()}
  def fetch(%Dialog{} = session, account, %Date{} = from, %Date{} = to, opts \\ []) do
    params = session.params || %Params{}
    bics = opts[:bics]

    with {:ok, job, version, max_days} <- plan(params, account) do
      windows = from |> windows(to, max_days)

      case fetch_windows(session, account, job, version, windows, bics, opts, [], [], true) do
        {:ok, booked, pending, session} -> {:ok, booked ++ pending, session}
        other -> other
      end
    end
  end

  @doc "Parses all `HICAZ` segments into booked and pending transactions."
  @spec parse_camt([FinTS.segment()]) :: {:ok, [transaction()]} | {:error, term()}
  def parse_camt(segments) do
    case statement_segments(segments, "HICAZ") do
      [] ->
        missing(segments, :missing_hicaz)

      hicaz ->
        with {:ok, booked} <- parse_camt_documents(hicaz, 2),
             {:ok, pending} <- parse_camt_documents(hicaz, 3) do
          {:ok, booked ++ pending}
        end
    end
  end

  @doc "Parses all `HIKAZ` segments into booked and pending transactions."
  @spec parse_mt940([FinTS.segment()]) :: {:ok, [transaction()]} | {:error, term()}
  def parse_mt940(segments) do
    case statement_segments(segments, "HIKAZ") do
      [] ->
        missing(segments, :missing_hikaz)

      hikaz ->
        with {:ok, booked} <- parse_mt940_blob(hikaz, 0, :booked),
             {:ok, pending} <- parse_mt940_blob(hikaz, 1, :pending) do
          {:ok, booked ++ pending}
        end
    end
  end

  ## Job selection

  defp plan(params, account) do
    allowed = allowed_jobs(account)

    cond do
      camt_available?(params, allowed) ->
        {:ok, :camt, 1, max_days(params, "HKCAZ")}

      mt940_available?(params, allowed) ->
        case mt940_version(params) do
          {:ok, version} -> {:ok, :mt940, version, max_days(params, "HKKAZ")}
          :error -> not_cleared(account)
        end

      true ->
        not_cleared(account)
    end
  end

  defp not_cleared(account) do
    {:error, {:not_cleared, account_label(account)}}
  end

  defp camt_available?(params, allowed) do
    upd_allows?(allowed, "HKCAZ") and job_enabled?(params, "HKCAZ", [1])
  end

  defp mt940_available?(params, allowed) do
    upd_allows?(allowed, "HKKAZ") and mt940_version(params) != :error
  end

  defp mt940_version(params) do
    Params.command_version(params, "HKKAZ", [7, 6, 5])
  end

  defp allowed_jobs(%{allowed_transactions: transactions}) do
    transactions
    |> List.wrap()
    |> Enum.map(&(&1[:transaction] || &1["transaction"]))
    |> Enum.reject(&is_nil/1)
  end

  defp upd_allows?([], _job), do: true
  defp upd_allows?(allowed, job), do: job in allowed

  defp job_enabled?(params, job, versions) do
    case Map.fetch(params.jobs || %{}, job) do
      {:ok, false} -> false
      _other -> Params.command_version(params, job, versions) != :error
    end
  end

  defp max_days(params, job) do
    case Params.statement_max_days(params, job) do
      days when is_integer(days) and days > 0 -> days
      _other -> @default_max_days
    end
  end

  ## Period windows

  defp windows(from, to, max_days) do
    do_windows(to, from, max_days, [])
    |> Enum.reverse()
  end

  defp do_windows(to, from, max_days, acc) do
    if Date.compare(to, from) == :lt do
      acc
    else
      start = Date.add(to, -max_days)
      start = if Date.compare(start, from) == :lt, do: from, else: start
      do_windows(Date.add(start, -1), from, max_days, [{start, to} | acc])
    end
  end

  ## Fetching

  defp fetch_windows(
         session,
         _account,
         _job,
         _version,
         [],
         _bics,
         _opts,
         booked,
         pending,
         _first?
       ) do
    {:ok, booked, pending, session}
  end

  defp fetch_windows(session, account, job, version, windows, bics, opts, booked, pending, first?) do
    [{from, to} | rest] = windows

    case fetch_window(session, account, job, version, from, to, first?, bics, opts) do
      {:ok, window_booked, window_pending, session} ->
        fetch_windows(
          session,
          account,
          job,
          version,
          rest,
          bics,
          opts,
          booked ++ window_booked,
          pending ++ window_pending,
          false
        )

      {:tan, challenge, session} ->
        {:tan, challenge, session}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp fetch_window(session, account, job, version, from, to, newest?, bics, opts) do
    fetch_pages(session, account, job, version, from, to, newest?, bics, opts, nil, [], [], 0)
  end

  defp fetch_pages(
         _session,
         _account,
         _job,
         _version,
         _from,
         _to,
         _newest?,
         _bics,
         _opts,
         _touchdown,
         _booked,
         _pending,
         page
       )
       when page > @max_pages do
    {:error, :too_many_transaction_pages}
  end

  defp fetch_pages(
         session,
         account,
         job,
         version,
         from,
         to,
         newest?,
         bics,
         opts,
         touchdown,
         booked,
         pending,
         page
       ) do
    segment = request_segment(job, version, account, from, to, touchdown, session.params, bics)

    with {:ok, segments, session} <-
           Dialog.request_with_tan(session, [segment], job_name(job), opts[:on_challenge]),
         {:ok, page_transactions} <- parse(job, segments) do
      page_booked = Enum.reject(page_transactions, &(&1.status == :pending))
      page_pending = Enum.filter(page_transactions, &(&1.status == :pending))
      page_pending = if(newest?, do: page_pending, else: [])
      next = touchdown(segments)

      if is_nil(next) or next == touchdown do
        {:ok, booked ++ page_booked, pending ++ page_pending, session}
      else
        fetch_pages(
          session,
          account,
          job,
          version,
          from,
          to,
          newest?,
          bics,
          opts,
          next,
          booked ++ page_booked,
          pending ++ page_pending,
          page + 1
        )
      end
    end
  end

  defp parse(:camt, segments), do: parse_camt(segments)
  defp parse(:mt940, segments), do: parse_mt940(segments)

  defp job_name(:camt), do: "HKCAZ"
  defp job_name(:mt940), do: "HKKAZ"

  ## Requests

  defp request_segment(:camt, version, account, from, to, touchdown, params, bics) do
    %{
      type: "HKCAZ",
      number: 99,
      version: version,
      fields: %{
        account: kti1(account, bics),
        supported_camt_messages: %{expected_type: camt_formats(params)},
        all_accounts: false,
        date_start: from,
        date_end: to,
        touchdown_point: touchdown
      }
    }
  end

  defp request_segment(:mt940, version, account, from, to, touchdown, _params, _bics)
       when version in [5, 6] do
    %{
      type: "HKKAZ",
      number: 99,
      version: version,
      fields: %{
        account: account2(account),
        all_accounts: false,
        date_start: from,
        date_end: to,
        touchdown_point: touchdown
      }
    }
  end

  defp request_segment(:mt940, version, account, from, to, touchdown, _params, bics) do
    %{
      type: "HKKAZ",
      number: 99,
      version: version,
      fields: %{
        account: kti1(account, bics),
        all_accounts: false,
        date_start: from,
        date_end: to,
        touchdown_point: touchdown
      }
    }
  end

  defp camt_formats(params) do
    formats = Map.get(params, :camt_formats, [])
    descriptors = formats |> Enum.reject(&String.ends_with?(&1, ".xsd")) |> Enum.uniq()

    cond do
      descriptors != [] ->
        descriptors

      formats != [] ->
        formats |> Enum.map(&String.trim_trailing(&1, ".xsd")) |> Enum.uniq()

      true ->
        [@default_camt_format]
    end
  end

  defp kti1(account, bics) do
    %{
      iban: account.iban,
      bic: Quirks.bic(account.bank_code, bics)
    }
  end

  defp account2(account) do
    %{
      account_number: account.account_number,
      subaccount_number: account.subaccount,
      country_identifier: account.bank_country,
      bank_code: account.bank_code
    }
  end

  ## Parsing

  defp parse_camt_documents(segments, index) do
    segments
    |> Enum.flat_map(&statement_blobs(&1, index))
    |> Enum.reduce_while({:ok, []}, fn document, {:ok, acc} ->
      case Camt.parse(document) do
        {:ok, transactions} -> {:cont, {:ok, acc ++ transactions}}
        {:error, reason} -> {:halt, {:error, {:camt, reason}}}
      end
    end)
  end

  defp parse_mt940_blob(segments, index, status) do
    blob = segments |> Enum.flat_map(&statement_blobs(&1, index)) |> Enum.join()

    if String.trim(blob) == "" do
      {:ok, []}
    else
      Mt940.parse(blob, status)
    end
  end

  defp statement_blobs(segment, index) do
    case Segments.decode_raw(segment) do
      {:ok, %{elements: elements}} ->
        elements
        |> Enum.at(index)
        |> binary_values()

      {:error, _reason} ->
        []
    end
  end

  defp binary_values({:binary, data}) when is_binary(data) and data != "", do: [data]
  defp binary_values(element) when is_list(element), do: Enum.flat_map(element, &binary_values/1)
  defp binary_values(_element), do: []

  defp statement_segments(segments, type) do
    Enum.filter(segments, &(segment_type(&1) == type))
  end

  defp missing(segments, fallback) do
    responses = VoP.responses(segments)

    cond do
      responses == [] -> {:error, fallback}
      Enum.any?(responses, &error_response?/1) -> {:error, {:bank, responses}}
      true -> {:ok, []}
    end
  end

  defp error_response?(%{code: code}) when is_binary(code), do: String.starts_with?(code, "9")
  defp error_response?(_response), do: false

  defp account_label(account) do
    account.iban || account.account_number || account.subaccount || "unbekannt"
  end

  defp touchdown(segments) do
    Enum.find_value(segments, fn segment ->
      case Segments.decode_raw(segment) do
        {:ok, %{type: "HIRMS", elements: elements}} ->
          Enum.find_value(elements, &touchdown_response/1)

        _other ->
          nil
      end
    end)
  end

  defp touchdown_response(["3040" | rest]) do
    case Enum.drop(rest, 2) do
      [point | _] when is_binary(point) and point != "" -> point
      _other -> nil
    end
  end

  defp touchdown_response(_element), do: nil

  defp segment_type([header | _fields]) when is_list(header), do: hd(header)
  defp segment_type(_segment), do: nil
end
