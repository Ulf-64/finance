defmodule FinTS.Statements do
  @moduledoc """
  Retrieves statement PDFs with `HKKAU` and `HKEKA`.

  The bank lists the available statements (`HIKAU`) for one account and the
  client downloads the selected ones as PDF (`HKEKA`, format `3`, response
  `HIEKA`). Both requests may ask for a TAN; `:on_challenge` answers it like
  the other FinTS jobs.

  A required receipt (`HIKAU` confirmation `2`) is recorded but not sent back,
  because the receipt message `HKEKP` is not implemented yet.
  """

  alias FinTS.{Dialog, Params, Quirks, Segments}

  @pdf_format "3"

  @type account :: %{
          iban: String.t() | nil,
          account_number: String.t() | nil,
          subaccount: String.t() | nil,
          bank_code: String.t() | nil,
          bank_country: String.t() | nil
        }

  @type statement :: %{
          number: integer(),
          year: integer(),
          name: String.t(),
          date: Date.t() | nil,
          identifiers: [String.t()],
          receipt_required: boolean(),
          receipt_code: String.t() | nil,
          data: binary()
        }

  @doc """
  Lists and downloads new statement PDFs for `account_ref`.

  `account_ref` selects the bank account by `:iban` or `:number`. Options:

    * `:known` – list of `{year, number}` pairs that are already stored
    * `:on_challenge` – callback for PIN/TAN challenges
    * `:bics` – map of bank code to BIC, see `FinTS.Quirks.bic/2`
  """
  @spec fetch(Dialog.session(), map(), keyword()) ::
          {:ok, [statement()], Dialog.session()}
          | {:tan, FinTS.Challenge.t(), Dialog.session()}
          | {:error, term()}
  def fetch(%Dialog{} = session, account_ref, opts \\ []) do
    with {:ok, account} <- find_account(session, account_ref),
         account = Map.put(account, :bic, Quirks.bic(account.bank_code, opts[:bics])),
         {:ok, list_version} <- command_version(session, "HKKAU", [2, 1]),
         {:ok, entries, session} <- list(session, account, list_version, opts),
         {:ok, download_version} <- command_version(session, "HKEKA", [5, 4, 3]),
         selected =
           entries
           |> Enum.reject(&known?(&1, opts[:known]))
           |> Enum.filter(& &1.collection_possible),
         {:ok, statements, session} <-
           download(session, account, download_version, selected, opts, []) do
      {:ok, statements, session}
    end
  end

  @doc "Parses `HIKAU` segments into statement list entries."
  @spec parse_list([FinTS.segment()]) :: {:ok, [map()]} | {:error, term()}
  def parse_list(segments) do
    segments
    |> Enum.filter(&(segment_type(&1) == "HIKAU"))
    |> Enum.reduce_while({:ok, []}, fn segment, {:ok, acc} ->
      case Segments.decode(segment) do
        {:ok, %{fields: fields}} ->
          entry = %{
            number: fields[:statement_number],
            year: fields[:year],
            confirmation: fields[:confirmation],
            collection_possible: fields[:collection_possible] != false,
            date_created: fields[:date_created]
          }

          {:cont, {:ok, [entry | acc]}}

        {:error, reason} ->
          {:halt, {:error, {:invalid_hikau, reason}}}
      end
    end)
    |> case do
      {:ok, entries} -> {:ok, Enum.reverse(entries)}
      error -> error
    end
  end

  @doc "Parses one `HIEKA` response into a statement with its PDF data."
  @spec parse_statement([FinTS.segment()], map(), String.t() | nil, String.t()) ::
          {:ok, map()} | {:error, term()}
  def parse_statement(segments, entry, bank_code, account_ref) do
    case Enum.find(segments, &(segment_type(&1) == "HIEKA")) do
      nil ->
        {:error, :missing_hieka}

      segment ->
        case Segments.decode(segment) do
          {:ok, %{fields: fields}} ->
            data = fields[:data]

            if is_binary(data) and String.starts_with?(data, "%PDF-") do
              year = entry.year || fields[:statement_year]
              number = entry.number || fields[:statement_number]

              {:ok,
               %{
                 number: number,
                 year: year,
                 name: statement_name(fields, number, year),
                 date: statement_date(fields, entry),
                 identifiers: identifiers(bank_code, account_ref, year, number),
                 receipt_required: entry.confirmation == "2",
                 receipt_code: confirmation_code(fields[:confirmation_code]),
                 data: data
               }}
            else
              {:error, :not_a_pdf}
            end

          {:error, reason} ->
            {:error, {:invalid_hieka, reason}}
        end
    end
  end

  ## Listing

  defp list(session, account, version, opts) do
    list_page(session, account, version, nil, opts, [], 0)
  end

  defp list_page(session, account, version, touchdown, opts, acc, page) do
    if page > 100 do
      {:error, :too_many_statement_pages}
    else
      segment = hkkau(version, account, touchdown)

      with {:ok, segments, session} <-
             Dialog.request_with_tan(session, [segment], "HKKAU", opts[:on_challenge]),
           {:ok, entries} <- parse_list(segments) do
        case touchdown(segments) do
          nil -> {:ok, acc ++ entries, session}
          next -> list_page(session, account, version, next, opts, acc ++ entries, page + 1)
        end
      end
    end
  end

  defp hkkau(1, account, touchdown) do
    %{
      type: "HKKAU",
      number: 99,
      version: 1,
      fields: %{account: account3(account), touchdown_point: touchdown}
    }
  end

  defp hkkau(2, account, touchdown) do
    %{
      type: "HKKAU",
      number: 99,
      version: 2,
      fields: %{account: kti1(account), touchdown_point: touchdown}
    }
  end

  ## Download

  defp download(session, account, version, entries, opts, acc) do
    result =
      Enum.reduce_while(entries, {:ok, acc, session}, fn entry, {:ok, acc, session} ->
        case download_one(session, account, version, entry, opts) do
          {:ok, statement, session} ->
            {:cont, {:ok, [statement | acc], session}}

          {:tan, challenge, session} ->
            {:halt, {:tan, challenge, session}}

          {:error, reason} ->
            {:halt, {:error, reason}}
        end
      end)

    case result do
      {:ok, statements, session} -> {:ok, Enum.reverse(statements), session}
      other -> other
    end
  end

  defp download_one(session, account, version, entry, opts) do
    account_ref = account_reference(account)
    segment = hkeka(version, account, entry.number, entry.year)

    with {:ok, segments, session} <-
           Dialog.request_with_tan(session, [segment], "HKEKA", opts[:on_challenge]),
         {:ok, statement} <- parse_statement(segments, entry, bank_code(session), account_ref) do
      {:ok, statement, session}
    end
  end

  defp hkeka(version, account, number, year) when version in [4, 5] do
    %{
      type: "HKEKA",
      number: 99,
      version: version,
      fields: %{
        account: kti1(account),
        statement_format: @pdf_format,
        statement_number: number,
        statement_year: year
      }
    }
  end

  defp hkeka(3, account, number, year) do
    %{
      type: "HKEKA",
      number: 99,
      version: 3,
      fields: %{
        account: account3(account),
        statement_format: @pdf_format,
        statement_number: number,
        statement_year: year
      }
    }
  end

  ## Accounts

  defp find_account(session, account_ref) do
    accounts = (session.params && session.params.accounts) || []

    case Enum.find(accounts, &match_account?(&1, account_ref)) do
      nil -> {:error, :account_not_found}
      account -> {:ok, account}
    end
  end

  defp match_account?(account, account_ref) do
    case account_ref[:iban] do
      iban when is_binary(iban) and iban != "" ->
        normalize_iban(account.iban) == normalize_iban(iban)

      _other ->
        number = account_ref[:number]

        is_binary(number) and number != "" and
          (account.account_number == number or account.subaccount == number)
    end
  end

  defp normalize_iban(nil), do: nil

  defp normalize_iban(value) do
    value |> String.replace(" ", "") |> String.upcase()
  end

  defp kti1(account) do
    %{
      iban: account.iban,
      bic: account.bic
    }
  end

  defp account3(account) do
    %{
      account_number: account.account_number,
      subaccount_number: account.subaccount,
      bank_identifier: %{
        country_identifier: account.bank_country || "280",
        bank_code: account.bank_code
      }
    }
  end

  defp account_reference(account) do
    normalize_iban(account.iban) || account.account_number || account.subaccount
  end

  defp bank_code(session), do: session.bank && session.bank.bank_code

  ## Parsing helpers

  defp known?(%{number: number, year: year}, known)
       when is_integer(number) and is_integer(year) do
    Enum.member?(known || [], {year, number})
  end

  defp known?(_entry, _known), do: true

  defp command_version(session, type, candidates) do
    case Params.command_version(session.params || %Params{}, type, candidates) do
      {:ok, version} -> {:ok, version}
      :error -> {:error, :no_pdf_support}
    end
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

  defp statement_name(fields, number, year) do
    name =
      [fields[:statement_name_1], fields[:statement_name_2]]
      |> Enum.reject(&(is_nil(&1) or &1 == ""))
      |> Enum.join(" ")

    if name == "", do: "Kontoauszug #{number}/#{year}", else: name
  end

  defp statement_date(fields, entry) do
    fields[:date_created] || period_date(fields[:statement_period]) || entry[:date_created]
  end

  defp period_date(%{end_date: end_date}) when not is_nil(end_date), do: end_date
  defp period_date(%{start_date: start_date}), do: start_date
  defp period_date(_period), do: nil

  defp confirmation_code(nil), do: nil
  defp confirmation_code(code) when is_binary(code), do: Base.encode64(code)

  defp identifiers(bank_code, account_ref, year, number) do
    ["fints:#{bank_code}:#{account_ref}:#{year}:#{number}"]
  end

  defp segment_type([header | _fields]) when is_list(header), do: hd(header)
  defp segment_type(_segment), do: nil
end
