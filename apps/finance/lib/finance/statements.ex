defmodule Finance.Statements do
  @moduledoc """
  Statement archive and retrieval (SPECIFICATION.md §8.6).

  Three concerns meet here:

    * **Archive** — list, preview, edit, delete and mark statements as read.
      The PDFs live on disk (`Finance.Statements.Storage`), the database keeps
      metadata and the duplicate digest.
    * **Duplicate detection** — a SHA-256 digest plus the bank-specific
      identifiers prevent storing a statement twice, even when file names
      differ (§8.6.1.4).
    * **Retrieval** — per-account settings, capability checks and a pluggable
      source (`Finance.Statements.Source`). The default source fetches PDFs
      with the native FinTS client.

  The three states from the specification stay separate: `fetched_at` means a
  PDF is on disk, `visited` is only the local read mark, and
  `receipt_required`/`receipt_sent_at` describe the confirmation owed to the
  bank.
  """

  import Ecto.Query, warn: false
  import Ecto.Changeset, only: [fetch_change: 2, put_change: 3]

  alias Finance.Account
  alias Finance.Accounts
  alias Finance.Accounts.Scope
  alias Finance.Banking.BankConnection
  alias Finance.Repo
  alias Finance.Statement
  alias Finance.StatementSetting
  alias Finance.Statements.Storage

  @source_key :statements_source
  @default_source Finance.Statements.FinTS

  ## Archive

  @doc """
  Lists statements without loading the PDFs.

  Options: `:account_id`, `:bank`, `:unvisited` (boolean).

  The order follows §8.6.1.4: `user_order` desc, statement date desc, bank
  order desc, then oldest row first as a stable tie-breaker.
  """
  def list(%Scope{} = scope, opts \\ []) do
    Statement
    |> where([s], s.user_id == ^scope.user.id)
    |> maybe_filter_account(opts[:account_id])
    |> maybe_filter_bank(opts[:bank])
    |> maybe_filter_unvisited(opts[:unvisited])
    |> order_by([s],
      desc: s.user_order,
      desc_nulls_last: s.statement_date,
      desc_nulls_last: s.order_id,
      asc: s.id
    )
    |> preload(:account)
    |> Repo.all()
  end

  @doc "Groups the archive by bank, keeping the list order."
  def list_by_bank(%Scope{} = scope, opts \\ []) do
    scope
    |> list(opts)
    |> Enum.group_by(&(&1.bank || "Ohne Bank"))
  end

  @doc "Number of statements the user has not marked as read."
  def unvisited_count(%Scope{} = scope) do
    Statement
    |> where([s], s.user_id == ^scope.user.id and s.visited == false)
    |> Repo.aggregate(:count)
  end

  def get(%Scope{} = scope, id) do
    Statement
    |> where([s], s.user_id == ^scope.user.id)
    |> preload(:account)
    |> Repo.get(id)
  end

  def get!(%Scope{} = scope, id) do
    case get(scope, id) do
      nil -> raise Ecto.NoResultsError, queryable: Statement
      statement -> statement
    end
  end

  @doc "Reads the PDF binary of a statement from disk."
  def read(%Scope{} = scope, id) do
    case get(scope, id) do
      nil -> {:error, :not_found}
      statement -> Storage.read(statement)
    end
  end

  @doc """
  Stores an uploaded PDF. `upload` carries `filename`, `content_type` and the
  raw `data` binary. Returns `{:error, :not_a_pdf}` for non-PDF payloads and a
  changeset for validation/duplicate errors.
  """
  def create(%Scope{} = scope, attrs, upload) when is_map(upload) do
    data = Map.fetch!(upload, :data)
    filename = Map.fetch!(upload, :filename)
    account = own_account(scope, attrs[:account_id])
    bank = bank_name(account)
    date = attrs[:statement_date]
    digest = digest(data)

    if pdf?(data) do
      name = blank_to_nil(attrs[:name]) || Path.rootname(filename)
      stored = stored_filename(filename, date, digest)

      with false <- duplicate?(scope, digest, []),
           {:ok, location} <- Storage.write(scope.user.id, bank, stored, data) do
        attrs = %{
          name: name,
          filename: location.filename,
          directory: location.directory,
          bank: bank,
          content_type: "application/pdf",
          byte_size: byte_size(data),
          digest: digest,
          statement_date: date,
          fetched_at: DateTime.utc_now() |> DateTime.truncate(:second),
          imported: true,
          visited: false,
          identifiers: [],
          source: "import",
          account_id: account && account.id
        }

        case %Statement{user_id: scope.user.id}
             |> Statement.changeset(attrs)
             |> Repo.insert() do
          {:ok, statement} ->
            {:ok, statement}

          {:error, changeset} ->
            Storage.delete(%Statement{directory: location.directory, filename: location.filename})
            {:error, changeset}
        end
      else
        true -> {:error, :duplicate}
        {:error, reason} -> {:error, reason}
      end
    else
      {:error, :not_a_pdf}
    end
  end

  def change(%Statement{} = statement, attrs \\ %{}) do
    Statement.metadata_changeset(statement, attrs)
  end

  def update(%Scope{} = scope, id, attrs) do
    case get(scope, id) do
      nil ->
        {:error, :not_found}

      statement ->
        changeset =
          statement
          |> change(attrs)
          |> validate_own_account(scope)

        changeset =
          case fetch_change(changeset, :account_id) do
            {:ok, account_id} ->
              account = own_account(scope, account_id)
              put_change(changeset, :bank, bank_name(account))

            :error ->
              changeset
          end

        Repo.update(changeset)
    end
  end

  @doc "Deletes the row and its PDF. A missing file does not block removal."
  def delete(%Scope{} = scope, id) do
    case get(scope, id) do
      nil ->
        {:error, :not_found}

      statement ->
        with :ok <- Storage.delete(statement) do
          Repo.delete(statement)
        end
    end
  end

  @doc "Sets or clears the local read mark."
  def mark_visited(%Scope{} = scope, id, visited \\ true) do
    case get(scope, id) do
      nil ->
        {:error, :not_found}

      statement ->
        statement
        |> Ecto.Changeset.change(visited: visited)
        |> Repo.update()
    end
  end

  @doc "Marks every statement of the user as read (§8.6.1.4)."
  def mark_all_visited(%Scope{} = scope) do
    Statement
    |> where([s], s.user_id == ^scope.user.id and s.visited == false)
    |> Repo.update_all(set: [visited: true, updated_at: now()])
    |> elem(0)
  end

  @doc """
  Moves a statement one position up or down (`user_order`, §8.6.1.4).

  The whole archive is renumbered from the visible order. This keeps the
  stored values stable even when many rows share the default `0`.
  """
  def move(%Scope{} = scope, id, direction) when direction in [:up, :down] do
    statements = list(scope)
    ids = Enum.map(statements, & &1.id)

    case Enum.find_index(ids, &(&1 == id)) do
      nil ->
        {:error, :not_found}

      index ->
        target = if direction == :up, do: index - 1, else: index + 1

        if target < 0 or target >= length(ids) do
          {:ok, :unchanged}
        else
          reordered =
            ids |> List.replace_at(index, Enum.at(ids, target)) |> List.replace_at(target, id)

          total = length(reordered)

          Enum.with_index(reordered)
          |> Enum.each(fn {statement_id, position} ->
            Statement
            |> where([s], s.id == ^statement_id and s.user_id == ^scope.user.id)
            |> Repo.update_all(set: [user_order: total - position, updated_at: now()])
          end)

          {:ok, :moved}
        end
    end
  end

  @doc """
  Checks whether a PDF (digest) or one of its bank identifiers is already in
  the archive (§8.6.1.4). Identifiers are compared in Elixir because SQLite
  stores the list as JSON.
  """
  def duplicate?(%Scope{} = scope, digest, identifiers) do
    identifiers = Enum.reject(identifiers || [], &is_nil/1)

    Statement
    |> where([s], s.user_id == ^scope.user.id)
    |> select([s], {s.digest, s.identifiers})
    |> Repo.all()
    |> Enum.any?(fn {known_digest, known_identifiers} ->
      known_digest == digest or
        (identifiers != [] and Enum.any?(identifiers, &(&1 in (known_identifiers || []))))
    end)
  end

  ## Retrieval

  @doc "The configured retrieval implementation (a stub in tests)."
  def source, do: Application.get_env(:finance, @source_key, @default_source)

  @doc """
  Checks whether an account can deliver PDF statements and over which
  protocol (§8.6.1.1). Only FinTS/HBCI is implemented in this application;
  PSD2 and the web-login providers do not expose PDF statements.
  """
  @spec capability(Account.t()) :: {:ok, String.t()} | {:error, term()}
  def capability(%Account{} = account) do
    case connection(account) do
      nil ->
        {:error, :offline}

      %BankConnection{provider: "fints"} = connection ->
        if is_binary(connection.metadata["profile"]) do
          {:ok, "fints"}
        else
          {:error, :missing_profile}
        end

      %BankConnection{provider: "enable_banking"} ->
        {:error, :psd2}

      %BankConnection{} = connection ->
        {:error, {:unsupported, account.bank || connection.aspsp_name || account.name}}
    end
  end

  @doc """
  Fetches new statements for one account.

  Options: `:mode` (`:manual` or `:auto`), `:on_challenge` (PIN/TAN callback)
  and `:on_log`. Returns `{:ok, summary}` or `{:error, reason}`. The summary
  carries `:new`, `:skipped` and `:errors`.

  A manual run leaves the schedule alone; an automatic run advances it or
  switches to daily retries while no new statement exists.
  """
  def fetch(%Scope{} = scope, %Account{} = account, opts \\ []) do
    mode = Keyword.get(opts, :mode, :manual)
    {log, opts} = collect_log(opts)

    result =
      with {:ok, protocol} <- capability(account) do
        case source().fetch(scope, account, Keyword.put(opts, :protocol, protocol)) do
          {:ok, fetched} ->
            try do
              store_fetched(scope, account, fetched, protocol)
            after
              cleanup(fetched)
            end

          {:error, reason} ->
            {:error, reason}
        end
      end

    record_run(scope, account, mode, result, log.())
    result
  end

  @doc """
  Stores statements returned by a source. Entries point to temporary PDFs;
  duplicates are skipped and the temp file is always removed.
  """
  def store_fetched(%Scope{} = scope, %Account{} = account, fetched, protocol \\ "fints") do
    entries = Map.get(fetched, :entries, [])
    bank = bank_name(account)

    Enum.reduce(entries, {:ok, %{new: 0, skipped: 0, errors: []}}, fn entry, {:ok, summary} ->
      case store_entry(scope, account, bank, entry, protocol) do
        :stored ->
          {:ok, %{summary | new: summary.new + 1}}

        :skipped ->
          {:ok, %{summary | skipped: summary.skipped + 1}}

        {:error, reason} ->
          {:ok,
           %{summary | errors: [{entry[:filename] || entry[:name], reason} | summary.errors]}}
      end
    end)
  end

  defp store_entry(scope, account, bank, entry, protocol) do
    path = entry[:path]
    date = entry[:statement_date]

    result =
      with {:ok, data} <- read_entry(path),
           true <- pdf?(data) || {:error, :not_a_pdf} do
        store_pdf(scope, account, bank, entry, protocol, data, date)
      end

    if is_binary(path), do: File.rm(path)
    result
  end

  defp store_pdf(scope, account, bank, entry, protocol, data, date) do
    digest = digest(data)

    if duplicate?(scope, digest, entry[:identifiers]) do
      remember_identifiers(scope, digest, entry[:identifiers])
      :skipped
    else
      with filename <- stored_filename(entry[:filename] || entry[:name], date, digest),
           {:ok, location} <- Storage.write(scope.user.id, bank, filename, data) do
        attrs = %{
          name: blank_to_nil(entry[:name]) || default_statement_name(entry),
          filename: location.filename,
          directory: location.directory,
          bank: bank,
          content_type: "application/pdf",
          byte_size: byte_size(data),
          digest: digest,
          statement_date: date,
          fetched_at: DateTime.utc_now() |> DateTime.truncate(:second),
          imported: false,
          visited: false,
          statement_number: entry[:statement_number],
          statement_year: entry[:statement_year],
          order_id: entry[:order_id] || entry[:statement_number],
          identifiers: Enum.reject(entry[:identifiers] || [], &is_nil/1),
          receipt_required: entry[:receipt_required] || false,
          receipt_code: entry[:receipt_code],
          source: protocol,
          account_id: account.id
        }

        case %Statement{user_id: scope.user.id}
             |> Statement.changeset(attrs)
             |> Repo.insert() do
          {:ok, _statement} ->
            :stored

          {:error, changeset} ->
            Storage.delete(%Statement{directory: location.directory, filename: location.filename})
            {:error, changeset_error(changeset)}
        end
      end
    end
  end

  # A digest match can carry identifiers the archive does not know yet. §8.6.1.4
  # keeps both, so later runs also recognise the statement by its bank id.
  defp remember_identifiers(%Scope{} = scope, digest, identifiers) do
    identifiers = Enum.reject(identifiers || [], &is_nil/1)

    if identifiers != [] do
      Statement
      |> where([s], s.user_id == ^scope.user.id and s.digest == ^digest)
      |> Repo.all()
      |> Enum.each(fn statement ->
        merged = Enum.uniq((statement.identifiers || []) ++ identifiers)

        if merged != statement.identifiers do
          statement
          |> Ecto.Changeset.change(identifiers: merged)
          |> Repo.update!()
        end
      end)
    end
  end

  defp read_entry(nil), do: {:error, :missing_file}
  defp read_entry(path), do: File.read(path)

  defp cleanup(%{temp_dir: dir}) when is_binary(dir), do: File.rm_rf(dir)
  defp cleanup(_fetched), do: :ok

  defp default_statement_name(entry) do
    case {entry[:statement_number], entry[:statement_year]} do
      {number, year} when is_integer(number) and is_integer(year) ->
        "Kontoauszug #{number}/#{year}"

      _ ->
        "Kontoauszug"
    end
  end

  ## Settings

  @doc "Accounts plus their statement settings and capability."
  def settings_overview(%Scope{} = scope) do
    accounts =
      scope
      |> Accounts.list_accounts()
      |> Repo.preload(:bank_connection)

    settings =
      StatementSetting
      |> where([s], s.user_id == ^scope.user.id)
      |> Repo.all()
      |> Map.new(&{&1.account_id, &1})

    Enum.map(accounts, fn account ->
      %{
        account: account,
        setting:
          Map.get(settings, account.id) ||
            %StatementSetting{account_id: account.id, user_id: scope.user.id},
        capability: capability(account)
      }
    end)
  end

  def get_setting(%Scope{} = scope, %Account{} = account) do
    Repo.get_by(StatementSetting, user_id: scope.user.id, account_id: account.id)
  end

  def get_or_default_setting(%Scope{} = scope, %Account{} = account) do
    get_setting(scope, account) ||
      %StatementSetting{user_id: scope.user.id, account_id: account.id}
  end

  @doc """
  Creates or updates the settings of one account and recalculates the next
  run. Disabling clears the schedule.
  """
  def update_setting(%Scope{} = scope, %Account{} = account, attrs) do
    setting = get_or_default_setting(scope, account)
    changeset = StatementSetting.changeset(setting, attrs)

    if changeset.valid? do
      changeset
      |> Ecto.Changeset.put_change(:next_run_on, next_run_for(changeset, setting))
      |> Repo.insert_or_update()
    else
      {:error, changeset}
    end
  end

  @doc "Settings that are due on `today` for automatic retrieval."
  def due_settings(today \\ Date.utc_today()) do
    StatementSetting
    |> where([s], s.enabled == true and s.automatic == true)
    |> where([s], not is_nil(s.next_run_on) and s.next_run_on <= ^today)
    |> preload(account: :bank_connection)
    |> Repo.all()
  end

  @doc "Formats a retrieval error for the settings UI (§8.6.1.5)."
  def error_message(:offline),
    do: "Von Offline-Konten können keine Kontoauszüge heruntergeladen werden."

  def error_message(:missing_profile),
    do: "Der FinTS-Verbindung fehlt das Profil."

  def error_message(:psd2),
    do: "Der PSD2-Server stellt keine PDF-Kontoauszüge zur Verfügung."

  def error_message({:unsupported, bank}),
    do: "Der Abruf von PDF-Kontoauszügen von der Website der #{bank} wird nicht unterstützt."

  def error_message(:no_pdf_support),
    do: "Die Bank stellt keine PDF-Kontoauszüge zur Verfügung."

  def error_message(:account_not_found),
    do: "Das Konto wurde von der Bank nicht zurückgeliefert."

  def error_message(:no_new_statements),
    do: "Es liegen keine neuen PDF-Kontoauszüge vor."

  def error_message(:not_a_pdf),
    do: "Die heruntergeladene Datei ist keine PDF-Datei."

  def error_message(:missing_file),
    do: "Die heruntergeladene Datei fehlt."

  def error_message(:timeout), do: "Zeitüberschreitung beim Abruf der Kontoauszüge."

  def error_message(:missing_product_id),
    do: "FINTS_PRODUCT_ID ist nicht gesetzt."

  def error_message(:unknown_profile), do: "FinTS-Profil nicht gefunden."

  def error_message(:missing_state),
    do:
      "Für diese FinTS-Verbindung fehlt der gespeicherte Zustand. Bitte das Profil neu einrichten."

  def error_message(:pin_required), do: "PIN erforderlich."

  def error_message({:tan_required, _challenge}),
    do: "Für den Abruf ist eine Freigabe nötig. Bitte den Abruf manuell starten."

  def error_message({:bank, responses}) do
    detail =
      responses
      |> Enum.map(fn response ->
        [response.code, response.text] |> Enum.reject(&is_nil/1) |> Enum.join(" ")
      end)
      |> Enum.join("; ")

    "Die Bank hat den Abruf abgelehnt: #{detail}"
  end

  def error_message({:statements_file, reason}),
    do: "Kontoauszug konnte nicht gespeichert werden (#{:file.format_error(reason)})."

  def error_message({:unhandled_challenge, _challenge}),
    do:
      "Für den automatischen Abruf ist eine Freigabe nötig. " <>
        "Bitte den Abruf manuell starten."

  def error_message({:challenge_failed, :tan_timeout}),
    do: "Zeitüberschreitung bei der Freigabe."

  def error_message({:challenge_failed, :user_cancelled}), do: "Freigabe abgebrochen."

  def error_message({:challenge_failed, :no_challenge_handler}),
    do:
      "Für den automatischen Abruf ist eine Freigabe nötig. " <>
        "Bitte den Abruf manuell starten."

  def error_message({:challenge_failed, reason}),
    do: "Freigabe fehlgeschlagen: #{inspect(reason)}"

  def error_message({:statements_dir, reason}),
    do:
      "Konnte nicht auf den Speicherort für Kontoauszugs-Dateien zugreifen " <>
        "(#{:file.format_error(reason)})."

  def error_message(reason), do: "Abruf fehlgeschlagen: #{inspect(reason)}"

  @doc "Human-readable summary of a retrieval run for the settings UI."
  def summary_message(%{new: 0}), do: "Es liegen keine neuen PDF-Kontoauszüge vor."

  def summary_message(%{new: count, skipped: skipped}) when skipped > 0 do
    "#{count} #{plural(count)} gespeichert, #{skipped} bereits vorhanden."
  end

  def summary_message(%{new: count}) do
    "#{count} #{plural(count)} gespeichert."
  end

  defp plural(1), do: "Auszug"
  defp plural(_), do: "Auszüge"

  ## Internals

  defp maybe_filter_account(query, nil), do: query

  defp maybe_filter_account(query, account_id) do
    where(query, [s], s.account_id == ^account_id)
  end

  defp maybe_filter_bank(query, nil), do: query
  defp maybe_filter_bank(query, bank), do: where(query, [s], s.bank == ^bank)

  defp maybe_filter_unvisited(query, true), do: where(query, [s], s.visited == false)
  defp maybe_filter_unvisited(query, _), do: query

  defp connection(%Account{bank_connection: %BankConnection{} = connection}), do: connection

  defp connection(%Account{bank_connection_id: nil}), do: nil

  defp connection(%Account{bank_connection_id: id}), do: Repo.get(BankConnection, id)

  defp own_account(_scope, nil), do: nil
  defp own_account(_scope, ""), do: nil

  defp own_account(scope, id) when is_binary(id) do
    case Integer.parse(id) do
      {id, ""} -> own_account(scope, id)
      _ -> nil
    end
  end

  defp own_account(scope, id) when is_integer(id) do
    Repo.get_by(Account, id: id, user_id: scope.user.id)
  end

  defp own_account(_scope, _id), do: nil

  defp bank_name(nil), do: "Ohne Bank"
  defp bank_name(%Account{bank: bank}) when is_binary(bank) and bank != "", do: bank
  defp bank_name(%Account{name: name}) when is_binary(name) and name != "", do: name
  defp bank_name(_account), do: "Ohne Bank"

  # The edit form lists only the user's accounts; a forged id must not link the
  # statement to someone else's account.
  defp validate_own_account(changeset, %Scope{} = scope) do
    Ecto.Changeset.validate_change(changeset, :account_id, fn _, id ->
      if own_account(scope, id), do: [], else: [account_id: "ist kein eigenes Konto"]
    end)
  end

  defp stored_filename(name, date, digest) do
    root =
      (name || "kontoauszug")
      |> Path.rootname()
      |> Storage.path_segment()

    prefix =
      case date do
        %Date{} = date -> Date.to_iso8601(date)
        _ -> "auszug"
      end

    "#{prefix}-#{root}-#{String.slice(digest, 0, 8)}.pdf"
  end

  defp digest(data), do: :crypto.hash(:sha256, data) |> Base.encode16(case: :lower)

  defp pdf?(data) when is_binary(data), do: String.starts_with?(data, "%PDF-")
  defp pdf?(_data), do: false

  defp blank_to_nil(nil), do: nil

  defp blank_to_nil(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp changeset_error(changeset) do
    changeset.errors
    |> Enum.map_join(", ", fn {_field, {message, _opts}} -> message end)
  end

  # Chains the caller's log callback with the one that records the last run.
  defp collect_log(opts) do
    {:ok, agent} = Agent.start_link(fn -> [] end)
    caller_log = opts[:on_log]

    on_log = fn line ->
      Agent.update(agent, &[line | &1])
      if is_function(caller_log, 1), do: caller_log.(line)
    end

    log = fn ->
      Agent.get(agent, & &1)
      |> Enum.reverse()
      |> Enum.take(-100)
      |> Enum.join("\n")
    end

    {log, Keyword.put(opts, :on_log, on_log)}
  end

  defp record_run(scope, account, mode, result, log) do
    setting = get_or_default_setting(scope, account)
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    changes =
      case result do
        {:ok, %{new: new}} when new > 0 ->
          %{
            last_run_at: now,
            last_status: "new",
            last_new_count: new,
            last_error: nil,
            last_log: log,
            retry_daily: false
          }
          |> maybe_advance(setting, mode)

        {:ok, summary} ->
          %{
            last_run_at: now,
            last_status: "empty",
            last_new_count: summary.new,
            last_error: nil,
            last_log: log,
            retry_daily: mode == :auto
          }
          |> maybe_retry(setting, mode)

        {:error, reason} ->
          %{
            last_run_at: now,
            last_status: "error",
            last_new_count: 0,
            last_error: error_message(reason),
            last_log: log,
            retry_daily: mode == :auto
          }
          |> maybe_retry(setting, mode)
      end

    setting
    |> Ecto.Changeset.change(changes)
    |> Repo.insert_or_update()
  end

  defp maybe_advance(changes, setting, :auto) do
    Map.put(changes, :next_run_on, advance_run(setting, Date.utc_today()))
  end

  defp maybe_advance(changes, _setting, :manual), do: changes

  defp maybe_retry(changes, setting, :auto) do
    if setting.enabled,
      do: Map.put(changes, :next_run_on, Date.add(Date.utc_today(), 1)),
      else: changes
  end

  defp maybe_retry(changes, _setting, :manual), do: changes

  defp next_run_for(changeset, setting) do
    if Ecto.Changeset.get_field(changeset, :enabled) do
      day = Ecto.Changeset.get_field(changeset, :day_of_month)
      setting.next_run_on || initial_run(day)
    else
      nil
    end
  end

  @doc false
  def initial_run(day, today \\ Date.utc_today()) do
    candidate = date_in_month(today.year, today.month, day)

    if Date.compare(candidate, today) == :lt, do: today, else: candidate
  end

  @doc false
  def advance_run(setting, today) do
    base = setting.next_run_on || today
    advance_until_future(base, setting.interval_months, setting.day_of_month, today)
  end

  defp advance_until_future(base, months, day, today) do
    {year, month} = shift_month(base.year, base.month, months)
    candidate = date_in_month(year, month, day)

    if Date.compare(candidate, today) == :lt do
      advance_until_future(Date.new!(year, month, 1), months, day, today)
    else
      candidate
    end
  end

  defp date_in_month(year, month, day) do
    Date.new!(year, month, min(day, Date.days_in_month(Date.new!(year, month, 1))))
  end

  defp shift_month(year, month, months) do
    total = year * 12 + (month - 1) + months
    {div(total, 12), rem(total, 12) + 1}
  end

  defp now, do: NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)
end
