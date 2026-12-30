defmodule Finance.PaymentsFintsTest do
  use Finance.DataCase, async: false
  use Oban.Testing, repo: Finance.Repo, engine: Oban.Engines.Lite

  import Finance.AccountsFixtures
  import Finance.BankingFixtures

  alias Finance.Accounts
  alias Finance.Banking.{FinTSClient, FinTSState, PinCache}
  alias Finance.Payments
  alias Finance.Payments.FintsSyncWorker
  alias Finance.Payments.PaymentOrder
  alias Finance.Repo
  alias Finance.Transaction
  alias FinTS.{Segments, Wire}

  @fixtures Path.expand("../../../fints/test/fixtures", __DIR__)

  setup do
    user = user_fixture()
    scope = Finance.Accounts.Scope.for_user(user)

    connection =
      bank_connection_fixture(scope, %{
        provider: "fints",
        institution_id: "20041111",
        metadata: %{"profile" => "comdirect"}
      })

    {:ok, account} =
      Accounts.create_account(scope, %{
        "name" => "Girokonto",
        "iban" => "DE89370400440532013000",
        "balance" => "1000"
      })

    account =
      account
      |> Ecto.Changeset.change(%{bank_connection_id: connection.id})
      |> Repo.update!()

    %{scope: scope, account: account, connection: connection}
  end

  defp attrs(account, overrides \\ %{}) do
    Map.merge(
      %{
        "account_id" => to_string(account.id),
        "creditor_name" => "Vermieter GmbH",
        "creditor_iban" => "DE02120300000000202051",
        "amount" => "850.00",
        "remittance" => "Miete Januar",
        "payment_type" => "SEPA"
      },
      overrides
    )
  end

  defp draft!(scope, account) do
    assert {:ok, order} = Payments.create_draft(scope, attrs(account))
    order
  end

  defp sent_order!(scope, account, connection) do
    order = draft!(scope, account)

    order
    |> PaymentOrder.provider_changeset(%{
      provider: "fints",
      bank_connection_id: connection.id,
      aspsp_name: connection.aspsp_name,
      status: "accepted",
      final_status: false,
      sent_at: DateTime.utc_now() |> DateTime.truncate(:second),
      raw: %{}
    })
    |> Repo.update!()
  end

  defp booked_transaction!(scope, account, overrides \\ %{}) do
    attrs =
      Map.merge(
        %{
          user_id: scope.user.id,
          account_id: account.id,
          booking_date: Date.utc_today(),
          value_date: Date.utc_today(),
          amount: Decimal.new("-850.00"),
          iban: "DE02120300000000202051",
          purpose: "Miete Januar",
          status: "BOOK",
          currency: "EUR",
          external_id: "TX-RECON-1"
        },
        overrides
      )

    struct(Transaction, attrs) |> Repo.insert!()
  end

  describe "drafts on a FinTS account" do
    test "require remittance information", %{scope: scope, account: account} do
      assert {:error, changeset} =
               Payments.create_draft(scope, attrs(account, %{"remittance" => ""}))

      assert %{remittance: [_]} = errors_on(changeset)
    end

    test "cannot drop the remittance information on update", %{scope: scope, account: account} do
      draft = draft!(scope, account)

      assert {:error, changeset} =
               Payments.update_draft(scope, draft, attrs(account, %{"remittance" => " "}))

      assert %{remittance: [_]} = errors_on(changeset)
    end

    test "on other accounts stay optional", %{scope: scope} do
      {:ok, account} =
        Accounts.create_account(scope, %{
          "name" => "Ohne FinTS",
          "iban" => "DE75512108001245126199",
          "balance" => "0"
        })

      assert {:ok, %PaymentOrder{remittance: nil}} =
               Payments.create_draft(scope, attrs(account, %{"remittance" => ""}))
    end
  end

  describe "send_orders_fints/3" do
    test "rejects batches", %{scope: scope, account: account} do
      first = draft!(scope, account)
      second = draft!(scope, account)

      assert {:error, :batch_not_supported} =
               Payments.send_orders_fints(scope, [first.id, second.id])
    end

    test "requires a FinTS connection", %{scope: scope, account: account} do
      connection =
        bank_connection_fixture(scope, %{
          provider: "stub",
          aspsp_name: "Andere Bank"
        })

      account
      |> Ecto.Changeset.change(%{bank_connection_id: connection.id})
      |> Repo.update!()

      order = draft!(scope, account)
      assert {:error, :not_a_fints_connection} = Payments.send_orders_fints(scope, [order.id])
    end

    test "sends INST_SEPA as HKIPZ", %{scope: scope, account: account, connection: connection} do
      account = fints_account!(account)
      transport = stubbed_fints(scope, connection)

      {:ok, order} =
        Payments.create_draft(
          scope,
          attrs(account, %{"payment_type" => "INST_SEPA", "amount" => "1.00"})
        )

      assert {:ok, [sent]} =
               Payments.send_orders_fints(scope, [order.id],
                 transport: transport,
                 on_challenge: fn _challenge -> "123456" end
               )

      assert sent.payment_type == "INST_SEPA"
      assert sent.status == "accepted"

      assert_enqueued(
        worker: Finance.Payments.FintsSyncWorker,
        args: %{"user_id" => scope.user.id, "profile" => "comdirect"}
      )

      raw = Repo.get!(PaymentOrder, sent.id).raw
      warnings = Enum.find(raw["responses"], &(&1["code"] == "3091"))
      assert warnings["text"] == "VOP-Ausführungsauftrag nicht nötig."
      assert String.valid?(warnings["text"])

      assert_receive {:request, _login}
      assert_receive {:request, payment_request}
      assert_instant_request(payment_request)
    end

    test "sends a future execution date as scheduled HKCSE", %{
      scope: scope,
      account: account,
      connection: connection
    } do
      account = fints_account!(account)
      transport = stubbed_fints(scope, connection)
      date = Date.add(Date.utc_today(), 7)

      {:ok, order} =
        Payments.create_draft(scope, attrs(account, %{"requested_execution_date" => date}))

      assert {:ok, [%{status: "accepted"}]} =
               Payments.send_orders_fints(scope, [order.id],
                 transport: transport,
                 on_challenge: fn _challenge -> "123456" end
               )

      assert_receive {:request, _login}
      assert_receive {:request, payment_request}
      segments = inner_segments(payment_request)
      payment = Enum.find(segments, &(segment_type(&1) == "HKCSE"))
      assert {:ok, payment} = Segments.decode(payment)

      assert payment.fields.sepa_pain_message =~
               "<ReqdExctnDt>#{Date.to_iso8601(date)}</ReqdExctnDt>"
    end

    test "sends a past execution date as immediate HKCCS", %{
      scope: scope,
      account: account,
      connection: connection
    } do
      account = fints_account!(account)
      transport = stubbed_fints(scope, connection)

      {:ok, order} =
        Payments.create_draft(
          scope,
          attrs(account, %{"requested_execution_date" => Date.add(Date.utc_today(), -2)})
        )

      assert {:ok, [_sent]} =
               Payments.send_orders_fints(scope, [order.id],
                 transport: transport,
                 on_challenge: fn _challenge -> "123456" end
               )

      assert_receive {:request, _login}
      assert_receive {:request, payment_request}
      segments = inner_segments(payment_request)
      payment = Enum.find(segments, &(segment_type(&1) == "HKCCS"))
      assert {:ok, payment} = Segments.decode(payment)
      assert payment.fields.sepa_pain_message =~ "<ReqdExctnDt>1999-01-01</ReqdExctnDt>"
    end

    test "hands TAN challenges to on_challenge as the shared challenge map", %{
      scope: scope,
      account: account,
      connection: connection
    } do
      account = fints_account!(account)
      # Only for the stored state and the cached PIN; the transport below asks
      # for a TAN on the payment.
      _transport = stubbed_fints(scope, connection)
      parent = self()

      transport = fn _url, body, _opts ->
        types = body |> Wire.decode!() |> inner_segments() |> Enum.map(&segment_type/1)

        cond do
          "HKIDN" in types -> {:ok, fixture("comdirect_login_response.fints")}
          "HKVPP" in types -> {:ok, tan_challenge_response()}
          true -> {:ok, accepted_response()}
        end
      end

      {:ok, order} =
        Payments.create_draft(
          scope,
          attrs(account, %{"payment_type" => "INST_SEPA", "amount" => "1.00"})
        )

      assert {:ok, [_sent]} =
               Payments.send_orders_fints(scope, [order.id],
                 transport: transport,
                 on_challenge: fn challenge ->
                   send(parent, {:challenge, challenge})
                   "123456"
                 end
               )

      # FinTS structs must not leak into the callbacks the LiveViews provide.
      assert_receive {:challenge, %{"type" => "tan", "decoupled" => false} = challenge}
      assert challenge["task_reference"] == "ref-1"
      assert challenge["text"] == "Bitte TAN eingeben"
      refute is_struct(challenge)
    end

    test "sends INST_INTERNAL as HKIPZ", %{
      scope: scope,
      account: account,
      connection: connection
    } do
      account = fints_account!(account)
      transport = stubbed_fints(scope, connection)

      {:ok, target} =
        Accounts.create_account(scope, %{
          "name" => "Tagesgeld",
          "iban" => "DE44500105175407324931",
          "owner" => "Jonas Hinrichs"
        })

      {:ok, order} =
        Payments.create_draft(
          scope,
          attrs(account, %{"payment_type" => "INST_INTERNAL", "amount" => "1.00"})
          |> Map.put("target_account_id", target.id)
        )

      assert PaymentOrder.internal?(order)

      assert {:ok, [sent]} =
               Payments.send_orders_fints(scope, [order.id],
                 transport: transport,
                 on_challenge: fn _challenge -> "123456" end
               )

      assert sent.payment_type == "INST_INTERNAL"
      assert sent.status == "accepted"
      assert sent.target_account_id == target.id
      assert sent.creditor_iban == target.iban

      assert_receive {:request, _login}
      assert_receive {:request, payment_request}
      assert_instant_request(payment_request)
    end

    test "the PSD2 path rejects FinTS connections", %{scope: scope, account: account} do
      order = draft!(scope, account)
      assert {:error, :not_a_psd2_connection} = Payments.send_orders(scope, [order.id])
    end

    test "requires a profile on the connection", %{scope: scope, account: account} do
      connection =
        bank_connection_fixture(scope, %{provider: "fints", metadata: %{}})

      account
      |> Ecto.Changeset.change(%{bank_connection_id: connection.id})
      |> Repo.update!()

      order = draft!(scope, account)
      assert {:error, :missing_fints_profile} = Payments.send_orders_fints(scope, [order.id])
    end
  end

  describe "FintsSyncWorker" do
    test "cancels when the connection has no stored state", %{scope: scope} do
      assert {:cancel, :missing_state} =
               FintsSyncWorker.perform(%Oban.Job{
                 args: %{"user_id" => scope.user.id, "profile" => "comdirect"}
               })
    end
  end

  defp fixture(name), do: Path.join(@fixtures, name) |> File.read!()

  defp fints_account!(account) do
    account
    |> Ecto.Changeset.change(
      iban: "XX99999999999999999999",
      external_id: "999999999"
    )
    |> Repo.update!()
  end

  defp stubbed_fints(scope, connection) do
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

    PinCache.put(FinTSClient.pin_key(scope, "comdirect"), "12345")
    on_exit(fn -> PinCache.delete(FinTSClient.pin_key(scope, "comdirect")) end)

    parent = self()

    fn _url, body, _opts ->
      request = Wire.decode!(body)
      send(parent, {:request, request})
      types = request |> inner_segments() |> Enum.map(&segment_type/1)

      response =
        if "HKVPP" in types do
          accepted_response()
        else
          fixture("comdirect_login_response.fints")
        end

      {:ok, response}
    end
  end

  defp assert_instant_request(payment_request) do
    segments = inner_segments(payment_request)
    refute Enum.any?(segments, &(segment_type(&1) == "HKCCS"))

    payment = Enum.find(segments, &(segment_type(&1) == "HKIPZ"))
    assert payment

    assert {:ok, payment} = Segments.decode(payment)

    assert payment.fields.sepa_descriptor ==
             "urn:iso:std:iso:20022:tech:xsd:pain.001.001.09"

    assert payment.fields.sepa_pain_message =~ "<LclInstrm><Cd>INST</Cd></LclInstrm>"

    hktan = Enum.find(segments, &(segment_type(&1) == "HKTAN"))
    assert {:ok, hktan} = Segments.decode(hktan)
    assert hktan.fields.segment_type == "HKIPZ"
  end

  defp accepted_response do
    text = :unicode.characters_to_binary("VOP-Ausführungsauftrag nicht nötig.", :utf8, :latin1)

    {:ok, binary} =
      FinTS.Envelope.encode(%FinTS.Envelope{
        dialog_id: "DIALOG",
        message_number: 2,
        security: nil,
        segments: [
          [["HIRMG", "2", "2"], ["0010", "", "ok"]],
          [["HIRMS", "3", "2", "3"], ["0020", "", "Auftrag ausgefuehrt."], ["3091", "", text]]
        ]
      })

    binary
  end

  defp tan_challenge_response do
    {:ok, binary} =
      FinTS.Envelope.encode(%FinTS.Envelope{
        dialog_id: "DIALOG",
        message_number: 2,
        security: nil,
        segments: [
          [["HIRMG", "2", "2"], ["0010", "", "ok"]],
          [["HIRMS", "3", "2", "3"], ["0030", "", "TAN erforderlich"]],
          [["HITAN", "4", "6", "3"], "4", "", "ref-1", "Bitte TAN eingeben"]
        ]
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

  describe "reconcile_pending_fints/1" do
    test "finalises matching open orders", %{
      scope: scope,
      account: account,
      connection: connection
    } do
      sent = sent_order!(scope, account, connection)
      booked_transaction!(scope, account)

      assert [_result] = Payments.reconcile_pending_fints(scope.user.id)
      assert Repo.get!(PaymentOrder, sent.id).status == "booked"
    end

    test "leaves unmatched orders open", %{scope: scope, account: account, connection: connection} do
      sent = sent_order!(scope, account, connection)

      assert [{:error, :not_found}] = Payments.reconcile_pending_fints(scope.user.id)
      assert Repo.get!(PaymentOrder, sent.id).final_status == false
    end

    test "does not match two orders to the same booking", %{
      scope: scope,
      account: account,
      connection: connection
    } do
      first = sent_order!(scope, account, connection)
      second = sent_order!(scope, account, connection)
      transaction = booked_transaction!(scope, account)

      Payments.reconcile_pending_fints(scope.user.id)

      assert %{status: "booked", raw: raw} = Repo.get!(PaymentOrder, first.id)
      assert raw["reconciled_transaction_id"] == transaction.id

      # The identical second transfer must stay open until its own booking
      # arrives instead of claiming the first one again.
      assert %{status: "accepted", raw: raw} = Repo.get!(PaymentOrder, second.id)
      refute Map.has_key?(raw, "reconciled_transaction_id")
    end
  end

  describe "delete_scheduled_fints/3" do
    defp scheduled_order!(scope, account, connection, overrides) do
      date = Date.add(Date.utc_today(), 10)

      {:ok, draft} =
        Payments.create_draft(scope, attrs(account, %{"requested_execution_date" => date}))

      draft
      |> PaymentOrder.provider_changeset(
        Map.merge(
          %{
            provider: "fints",
            bank_connection_id: connection.id,
            status: "accepted",
            final_status: false,
            sent_at: DateTime.utc_now() |> DateTime.truncate(:second)
          },
          overrides
        )
      )
      |> Repo.update!()
    end

    # Login, then HKCSB answered with `listed`, then HKCSL answered with 0020.
    defp scheduled_transport(scope, connection, listed) do
      login = stubbed_fints(scope, connection)
      parent = self()

      fn url, body, opts ->
        request = Wire.decode!(body)
        types = request |> inner_segments() |> Enum.map(&segment_type/1)

        cond do
          "HKCSB" in types ->
            send(parent, {:scheduled, :list, request})
            {:ok, scheduled_envelope(listed)}

          "HKCSL" in types ->
            send(parent, {:scheduled, :delete, request})
            {:ok, scheduled_envelope([[["HIRMS", "3", "2", "3"], ["0020", "", "Geloescht."]]])}

          "HKCSA" in types ->
            send(parent, {:scheduled, :change, request})

            {:ok,
             scheduled_envelope([
               [["HIRMS", "3", "2", "3"], ["0020", "", "Geaendert."]],
               [["HICSA", "4", "1", "3"], "NEW-ID", "OLD-ID"]
             ])}

          true ->
            login.(url, body, opts)
        end
      end
    end

    defp hicsb(order_id, amount, date) do
      xml = """
      <?xml version="1.0" encoding="UTF-8"?>
      <Document xmlns="urn:iso:std:iso:20022:tech:xsd:pain.001.001.09">
        <CstmrCdtTrfInitn><PmtInf>
          <ReqdExctnDt><Dt>#{Date.to_iso8601(date)}</Dt></ReqdExctnDt>
          <CdtTrfTxInf>
            <PmtId><EndToEndId>NOTPROVIDED</EndToEndId></PmtId>
            <Amt><InstdAmt Ccy="EUR">#{amount}</InstdAmt></Amt>
            <Cdtr><Nm>Vermieter GmbH</Nm></Cdtr>
            <CdtrAcct><Id><IBAN>DE02120300000000202051</IBAN></Id></CdtrAcct>
          </CdtTrfTxInf>
        </PmtInf></CstmrCdtTrfInitn>
      </Document>
      """

      [
        ["HICSB", "4", "1", "3"],
        ["XX99999999999999999999"],
        "urn:iso:std:iso:20022:tech:xsd:pain.001.001.09",
        {:binary, xml},
        order_id
      ]
    end

    defp scheduled_envelope(segments) do
      {:ok, binary} =
        FinTS.Envelope.encode(%FinTS.Envelope{
          dialog_id: "DIALOG",
          message_number: 2,
          security: nil,
          segments: [[["HIRMG", "2", "2"], ["0010", "", "ok"]] | segments]
        })

      binary
    end

    defp hkcsl_order_id(request) do
      hkcsl = request |> inner_segments() |> Enum.find(&(segment_type(&1) == "HKCSL"))
      {:ok, hkcsl} = Segments.decode(hkcsl)
      hkcsl.fields.order_id
    end

    test "deletes the order with the id the bank returned on sending", %{
      scope: scope,
      account: account,
      connection: connection
    } do
      account = fints_account!(account)
      order = scheduled_order!(scope, account, connection, %{provider_payment_id: "ORDER-1"})
      date = order.requested_execution_date

      transport =
        scheduled_transport(scope, connection, [
          hicsb("ORDER-9", "850.00", date),
          hicsb("ORDER-1", "850.00", date)
        ])

      assert {:ok, revoked} =
               Payments.delete_scheduled_fints(scope, order.id,
                 transport: transport,
                 on_challenge: fn _challenge -> "123456" end
               )

      assert revoked.status == "revoked"
      assert revoked.final_status
      refute Payments.scheduled_deletable?(revoked)

      assert_receive {:scheduled, :list, _list}
      assert_receive {:scheduled, :delete, delete}
      assert hkcsl_order_id(delete) == "ORDER-1"
    end

    test "finds an order sent without a stored id by its payment data", %{
      scope: scope,
      account: account,
      connection: connection
    } do
      account = fints_account!(account)
      order = scheduled_order!(scope, account, connection, %{})
      date = order.requested_execution_date

      transport =
        scheduled_transport(scope, connection, [
          hicsb("ORDER-OTHER", "12.00", date),
          hicsb("ORDER-RENT", "850.00", date)
        ])

      assert {:ok, %{status: "revoked"}} =
               Payments.delete_scheduled_fints(scope, order.id,
                 transport: transport,
                 on_challenge: fn _challenge -> "123456" end
               )

      assert_receive {:scheduled, :list, _list}
      assert_receive {:scheduled, :delete, delete}
      assert hkcsl_order_id(delete) == "ORDER-RENT"
    end

    test "falls back to the payment data when the bank lists another id", %{
      scope: scope,
      account: account,
      connection: connection
    } do
      account = fints_account!(account)
      order = scheduled_order!(scope, account, connection, %{provider_payment_id: "SENT-ID"})
      date = order.requested_execution_date

      transport =
        scheduled_transport(scope, connection, [
          hicsb("LIST-OTHER", "12.00", date),
          hicsb("LIST-ID", "850.00", date)
        ])

      assert {:ok, %{status: "revoked"}} =
               Payments.delete_scheduled_fints(scope, order.id,
                 transport: transport,
                 on_challenge: fn _challenge -> "123456" end
               )

      assert_receive {:scheduled, :list, _list}
      assert_receive {:scheduled, :delete, delete}
      assert hkcsl_order_id(delete) == "LIST-ID"
    end

    test "accepts the business day the bank moved a weekend date to", %{
      scope: scope,
      account: account,
      connection: connection
    } do
      account = fints_account!(account)
      order = scheduled_order!(scope, account, connection, %{provider_payment_id: "SENT-ID"})
      date = order.requested_execution_date

      transport =
        scheduled_transport(scope, connection, [
          hicsb("LIST-FAR", "850.00", Date.add(date, 30)),
          hicsb("LIST-MOVED", "850.00", Date.add(date, 1))
        ])

      assert {:ok, %{status: "revoked"}} =
               Payments.delete_scheduled_fints(scope, order.id,
                 transport: transport,
                 on_challenge: fn _challenge -> "123456" end
               )

      assert_receive {:scheduled, :list, _list}
      assert_receive {:scheduled, :delete, delete}
      assert hkcsl_order_id(delete) == "LIST-MOVED"
    end

    test "leaves the order alone when the bank no longer lists it", %{
      scope: scope,
      account: account,
      connection: connection
    } do
      account = fints_account!(account)
      order = scheduled_order!(scope, account, connection, %{provider_payment_id: "ORDER-1"})

      transport =
        scheduled_transport(scope, connection, [
          hicsb("ORDER-9", "12.00", order.requested_execution_date)
        ])

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          assert {:error, :scheduled_not_found} =
                   Payments.delete_scheduled_fints(scope, order.id,
                     transport: transport,
                     on_challenge: fn _challenge -> "123456" end
                   )
        end)

      assert log =~ "not in the bank's list of 1"
      assert log =~ "amount: false"
      refute log =~ "850"
      refute log =~ "DE02120300000000202051"

      assert Repo.get!(PaymentOrder, order.id).status == "accepted"
      assert_receive {:scheduled, :list, _list}
      refute_receive {:scheduled, :delete, _delete}, 50
    end

    test "changes the order at the bank and stores the new data and id", %{
      scope: scope,
      account: account,
      connection: connection
    } do
      account = fints_account!(account)
      order = scheduled_order!(scope, account, connection, %{provider_payment_id: "ORDER-1"})
      new_date = Date.add(order.requested_execution_date, 14)

      transport =
        scheduled_transport(scope, connection, [
          hicsb("ORDER-1", "850.00", order.requested_execution_date)
        ])

      assert {:ok, changed} =
               Payments.change_scheduled_fints(
                 scope,
                 order.id,
                 %{
                   "amount" => "900.50",
                   "requested_execution_date" => new_date,
                   "remittance" => "Miete neu"
                 },
                 transport: transport,
                 on_challenge: fn _challenge -> "123456" end
               )

      assert Decimal.equal?(changed.amount, Decimal.new("900.50"))
      assert changed.requested_execution_date == new_date
      assert changed.remittance == "Miete neu"
      assert changed.provider_payment_id == "NEW-ID"
      assert changed.status == "accepted"
      assert changed.status_reason == "Bei der Bank geändert"
      assert Payments.scheduled_deletable?(changed)

      assert_receive {:scheduled, :list, _list}
      assert_receive {:scheduled, :change, request}
      hkcsa = request |> inner_segments() |> Enum.find(&(segment_type(&1) == "HKCSA"))
      assert {:ok, hkcsa} = Segments.decode(hkcsa)
      assert hkcsa.fields.order_id == "ORDER-1"
      assert hkcsa.fields.sepa_pain_message =~ ~s(<InstdAmt Ccy="EUR">900.50</InstdAmt>)
      assert hkcsa.fields.sepa_pain_message =~ Date.to_iso8601(new_date)
      assert hkcsa.fields.sepa_pain_message =~ "<Ustrd>Miete neu</Ustrd>"
      assert hkcsa.fields.sepa_pain_message =~ "<Nm>Vermieter GmbH</Nm>"
    end

    test "rejects invalid changes before contacting the bank", %{
      scope: scope,
      account: account,
      connection: connection
    } do
      account = fints_account!(account)
      order = scheduled_order!(scope, account, connection, %{provider_payment_id: "ORDER-1"})

      attrs = %{
        "amount" => "1.234",
        "requested_execution_date" => Date.utc_today(),
        "remittance" => " "
      }

      assert {:error, %Ecto.Changeset{} = changeset} =
               Payments.change_scheduled_fints(scope, order.id, attrs)

      assert %{amount: [_], requested_execution_date: [_], remittance: [_]} = errors_on(changeset)
      assert Repo.get!(PaymentOrder, order.id).amount |> Decimal.equal?(Decimal.new("850.00"))
    end

    test "refuses to change orders that are no longer scheduled", %{
      scope: scope,
      account: account,
      connection: connection
    } do
      order =
        scheduled_order!(scope, account, connection, %{status: "revoked", final_status: true})

      attrs = %{
        "amount" => "1.00",
        "requested_execution_date" => Date.add(Date.utc_today(), 5),
        "remittance" => "x"
      }

      assert {:error, :not_changeable} = Payments.change_scheduled_fints(scope, order.id, attrs)
    end

    test "refuses orders that are due, final or not FinTS", %{
      scope: scope,
      account: account,
      connection: connection
    } do
      due =
        scheduled_order!(scope, account, connection, %{})
        |> Ecto.Changeset.change(requested_execution_date: Date.utc_today())
        |> Repo.update!()

      final =
        scheduled_order!(scope, account, connection, %{status: "revoked", final_status: true})

      psd2 = scheduled_order!(scope, account, connection, %{provider: "enable_banking"})

      for order <- [due, final, psd2] do
        refute Payments.scheduled_deletable?(order)
        assert {:error, :not_deletable} = Payments.delete_scheduled_fints(scope, order.id)
      end

      assert Payments.scheduled_deletable?(scheduled_order!(scope, account, connection, %{}))
    end
  end
end
