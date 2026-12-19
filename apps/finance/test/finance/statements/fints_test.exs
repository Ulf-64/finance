defmodule Finance.Statements.FinTSTest do
  use Finance.DataCase, async: false

  import Finance.AccountsFixtures
  import Finance.BankingFixtures

  alias Finance.Accounts
  alias Finance.Banking.{BankConnection, FinTSClient, FinTSState, PinCache}
  alias Finance.Repo
  alias Finance.Statements.FinTS, as: StatementSource
  alias FinTS.{Envelope, Wire}

  @fixtures Path.expand("../../../../fints/test/fixtures", __DIR__)

  setup do
    user = user_fixture()
    scope = Finance.Accounts.Scope.for_user(user)

    connection =
      bank_connection_fixture(scope, %{
        provider: "fints",
        aspsp_name: "comdirect bank",
        institution_id: "20041111",
        metadata: %{"profile" => "statements"}
      })

    {:ok, _state} =
      %FinTSState{
        bank_connection_id: connection.id,
        system_id: "SYSTEM",
        user_id: "99999999",
        customer_id: "99999999",
        endpoint: "https://example.invalid/fints",
        product_name: "finance",
        product_version: "1.0",
        bpd_version: 57,
        upd_version: 2,
        tan_method: "901"
      }
      |> Repo.insert()

    {:ok, account} =
      Accounts.create_account(scope, %{
        "name" => "Girokonto",
        "iban" => "DE89370400440532013000",
        "balance" => "0"
      })

    account =
      account
      |> Ecto.Changeset.change(
        bank_connection_id: connection.id,
        iban: "XX99999999999999999999",
        external_id: "999999999"
      )
      |> Repo.update!()

    PinCache.put(FinTSClient.pin_key(scope, "statements"), "12345")

    on_exit(fn ->
      PinCache.delete(FinTSClient.pin_key(scope, "statements"))
      Repo.delete_all(FinTSState)
      Repo.delete_all(BankConnection)
    end)

    %{scope: scope, account: account}
  end

  test "writes native statement PDFs to a temporary directory", %{scope: scope, account: account} do
    transport = fn _url, body, _opts ->
      request = Wire.decode!(body)
      types = request |> inner_segments() |> Enum.map(&segment_type/1)

      response =
        cond do
          "HKKAU" in types ->
            envelope([
              [["HIKAU", "3", "2"], "1", "0", "J", "2026", "20260131"],
              [["HIRMG", "2", "2"], ["0010", "", "ok"]]
            ])

          "HKEKA" in types ->
            envelope([
              [
                ["HIEKA", "3", "5"],
                "3",
                ["20260101", "20260131"],
                "20260131",
                "2026",
                "1",
                [{:binary, "%PDF-1.4\n%%EOF\n"}],
                nil,
                nil,
                nil,
                "XX99999999999999999999",
                "COBADEHDXXX",
                "Kontoauszug",
                "Januar"
              ],
              [["HIRMG", "2", "2"], ["0010", "", "ok"]]
            ])

          true ->
            File.read!(Path.join(@fixtures, "comdirect_login_response.fints"))
        end

      {:ok, response}
    end

    assert {:ok, %{entries: [entry], temp_dir: temp}} =
             StatementSource.fetch(scope, account, transport: transport)

    assert entry.filename == "2026-00001.pdf"
    assert entry.name == "Kontoauszug Januar"
    assert entry.statement_number == 1
    assert entry.statement_year == 2026
    assert entry.statement_date == ~D[2026-01-31]
    assert File.read!(entry.path) == "%PDF-1.4\n%%EOF\n"

    File.rm_rf(temp)
  end

  test "refuses an account whose connection belongs to another user", %{account: account} do
    other_scope = user_fixture() |> Finance.Accounts.Scope.for_user()

    transport = fn _url, _body, _opts -> flunk("must not contact the bank") end

    assert {:error, :offline} =
             FinTSClient.fetch_statements(other_scope, account, transport: transport)
  end

  defp envelope(segments) do
    {:ok, binary} =
      Envelope.encode(%Envelope{
        dialog_id: "DIALOG",
        message_number: 2,
        security: nil,
        segments: segments
      })

    binary
  end

  defp inner_segments(request) do
    case Enum.find(request, &(segment_type(&1) == "HNVSD")) do
      nil -> request
      [_header, {:binary, data}] -> Wire.decode!(data)
    end
  end

  defp segment_type([header | _fields]) when is_list(header), do: hd(header)
  defp segment_type(_segment), do: nil
end
