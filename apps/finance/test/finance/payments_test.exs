defmodule Finance.PaymentsTest do
  use Finance.DataCase, async: false

  import Finance.BankingFixtures
  import Finance.AccountsFixtures

  alias Finance.Accounts
  alias Finance.Banking.Stub
  alias Finance.Payments
  alias Finance.Payments.PaymentOrder
  alias Finance.Repo

  setup do
    user = user_fixture()
    scope = Finance.Accounts.Scope.for_user(user)
    connection = bank_connection_fixture(scope)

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

  defp internal_account!(scope, overrides \\ %{}) do
    {:ok, account} =
      Accounts.create_account(
        scope,
        Map.merge(
          %{
            "name" => "Tagesgeld",
            "iban" => "DE44500105175407324931",
            "owner" => "Jonas Hinrichs",
            "balance" => "500"
          },
          overrides
        )
      )

    account
  end

  defp internal_attrs(account, target, overrides \\ %{}) do
    Map.merge(
      %{
        "account_id" => to_string(account.id),
        "target_account_id" => to_string(target.id),
        "amount" => "100.00",
        "remittance" => "Notgroschen",
        "payment_type" => "INTERNAL"
      },
      overrides
    )
  end

  describe "list_payable_accounts/1" do
    test "returns accounts with an active connection and IBAN", %{scope: scope, account: account} do
      assert [%{id: id}] = Payments.list_payable_accounts(scope)
      assert id == account.id
    end

    test "ignores accounts without a bank connection", %{scope: scope, account: account} do
      {:ok, _} =
        account
        |> Ecto.Changeset.change(%{bank_connection_id: nil})
        |> Repo.update()

      assert Payments.list_payable_accounts(scope) == []
    end
  end

  describe "create_transfer/2" do
    test "refuses PSD2 payments while PSD2 is disabled", %{scope: scope, account: account} do
      previous = Application.get_env(:finance, :psd2_enabled)
      Application.put_env(:finance, :psd2_enabled, false)
      on_exit(fn -> Application.put_env(:finance, :psd2_enabled, previous) end)

      {:ok, draft} = Payments.create_draft(scope, attrs(account))

      assert Payments.account_provider(scope, account.id) == :unsupported
      assert {:error, :psd2_disabled} = Payments.send_orders(scope, [draft.id])
    end

    test "stores the order and returns the bank's authorization URL", %{
      scope: scope,
      account: account
    } do
      assert {:ok, %PaymentOrder{} = order} = Payments.create_transfer(scope, attrs(account))

      assert order.creditor_name == "Vermieter GmbH"
      assert order.creditor_iban == "DE02120300000000202051"
      assert Decimal.equal?(order.amount, Decimal.new("850.00"))
      assert order.debtor_iban == "DE89370400440532013000"
      assert order.payment_type == "SEPA"
      assert order.provider == "stub"
      assert order.status == "RCVD"
      assert order.provider_payment_id == "stub-payment-#{order.state}"
      assert order.authorization_url =~ "https://bank.example/pay"
      assert order.account.id == account.id
    end

    test "refuses an account without a bank connection", %{scope: scope, account: account} do
      {:ok, _} =
        account
        |> Ecto.Changeset.change(%{bank_connection_id: nil})
        |> Repo.update()

      assert {:error, :no_bank_connection} = Payments.create_transfer(scope, attrs(account))
    end

    test "rejects an invalid IBAN before contacting the bank", %{scope: scope, account: account} do
      assert {:error, %Ecto.Changeset{errors: errors}} =
               Payments.create_transfer(scope, attrs(account, %{"creditor_iban" => "DE12"}))

      assert Keyword.has_key?(errors, :creditor_iban)
      assert Repo.aggregate(PaymentOrder, :count) == 0
    end

    test "marks the order failed when the provider refuses", %{scope: scope, account: account} do
      Stub.put_start_payment({:error, :bank_unavailable})

      assert {:error, :bank_unavailable} = Payments.create_transfer(scope, attrs(account))

      [order] = Repo.all(PaymentOrder)
      assert order.status == "failed"
      assert order.status_reason =~ "bank_unavailable"
    end
  end

  describe "refresh/1 and status" do
    test "copies the provider status and final flag", %{scope: scope, account: account} do
      {:ok, order} = Payments.create_transfer(scope, attrs(account))

      Stub.put_fetch_payment(
        {:ok,
         %{
           status: "RJCT",
           final_status: true,
           status_reason: "Konto nicht gedeckt",
           raw: %{"status" => "RJCT"}
         }}
      )

      assert {:ok, refreshed} = Payments.refresh(order)
      assert refreshed.status == "RJCT"
      assert refreshed.status_reason == "Konto nicht gedeckt"
      assert PaymentOrder.final?(refreshed)
      assert PaymentOrder.failed?(refreshed)
      assert Payments.open_orders() == []
    end
  end

  describe "complete_authorization/2" do
    test "finds the order by state and refreshes it", %{scope: scope, account: account} do
      {:ok, order} = Payments.create_transfer(scope, attrs(account))

      assert {:ok, %PaymentOrder{id: id, status: "ACSC"}} =
               Payments.complete_authorization(scope, order.state)

      assert id == order.id
    end

    test "rejects an unknown state", %{scope: scope} do
      assert {:error, :unknown_state} = Payments.complete_authorization(scope, "nope")
    end

    test "does not resolve another user's payment", %{scope: scope, account: account} do
      {:ok, order} = Payments.create_transfer(scope, attrs(account))
      other = Finance.Accounts.Scope.for_user(user_fixture())

      assert {:error, :unknown_state} = Payments.complete_authorization(other, order.state)
    end
  end

  describe "cancel/2" do
    test "asks the provider to cancel an open payment", %{scope: scope, account: account} do
      {:ok, order} = Payments.create_transfer(scope, attrs(account))

      Stub.put_fetch_payment(
        {:ok, %{status: "CNCL", final_status: true, status_reason: nil, raw: %{}}}
      )

      assert {:ok, cancelled} = Payments.cancel(scope, order)
      assert cancelled.status == "CNCL"
    end

    test "refuses a finished payment", %{scope: scope, account: account} do
      {:ok, order} = Payments.create_transfer(scope, attrs(account))

      Stub.put_fetch_payment(
        {:ok, %{status: "ACSC", final_status: true, status_reason: nil, raw: %{}}}
      )

      {:ok, done} = Payments.refresh(order)

      assert {:error, :already_final} = Payments.cancel(scope, done)
    end
  end

  describe "outbox" do
    test "create_draft/2 stores a draft without contacting the bank", %{
      scope: scope,
      account: account
    } do
      Stub.put_start_payment(fn _ -> flunk("bank must not be contacted") end)

      assert {:ok, draft} = Payments.create_draft(scope, attrs(account))
      assert PaymentOrder.draft?(draft)
      assert is_nil(draft.provider_payment_id)
      assert [%{id: id}] = Payments.list_drafts(scope)
      assert id == draft.id
      assert Payments.list_sent_orders(scope) == []
      assert Payments.open_orders() == []
    end

    test "create_draft/2 ignores a bank connection from the form", %{
      scope: scope,
      account: account
    } do
      foreign = bank_connection_fixture(Finance.Accounts.Scope.for_user(user_fixture()))

      assert {:ok, draft} =
               Payments.create_draft(
                 scope,
                 attrs(account, %{"bank_connection_id" => to_string(foreign.id)})
               )

      assert is_nil(draft.bank_connection_id)
    end

    test "update_draft/3 and delete_draft/2 only touch drafts", %{scope: scope, account: account} do
      {:ok, draft} = Payments.create_draft(scope, attrs(account))

      assert {:ok, updated} =
               Payments.update_draft(scope, draft, attrs(account, %{"amount" => "12.34"}))

      assert Decimal.equal?(updated.amount, Decimal.new("12.34"))

      {:ok, [sent]} = Payments.send_orders(scope, [draft.id])
      assert {:error, :not_a_draft} = Payments.update_draft(scope, sent, attrs(account))
      assert {:error, :not_a_draft} = Payments.delete_draft(scope, sent)
    end

    test "send_orders/2 sends several drafts as one batch", %{scope: scope, account: account} do
      test_pid = self()

      Stub.put_start_payment(fn request ->
        send(test_pid, {:request, request})
        {:ok, %{payment_id: "batch-1", url: "https://bank.example/pay?batch", status: "RCVD"}}
      end)

      {:ok, a} = Payments.create_draft(scope, attrs(account))

      {:ok, b} =
        Payments.create_draft(
          scope,
          attrs(account, %{"creditor_name" => "Stadtwerke", "amount" => "60"})
        )

      assert {:ok, [sent_a, sent_b]} = Payments.send_orders(scope, [a.id, to_string(b.id)])

      assert_received {:request, %{transactions: transactions}}
      assert Enum.map(transactions, & &1.name) == ["Vermieter GmbH", "Stadtwerke"]

      assert sent_a.batch_id && sent_a.batch_id == sent_b.batch_id
      assert sent_a.provider_payment_id == "batch-1"
      assert sent_a.provider == "stub"
      assert sent_a.sent_at
      assert Payments.list_drafts(scope) == []
      # One provider payment is polled once.
      assert length(Payments.open_orders()) == 1
    end

    test "refresh/1 writes the batch status to every order", %{scope: scope, account: account} do
      {:ok, a} = Payments.create_draft(scope, attrs(account))
      {:ok, b} = Payments.create_draft(scope, attrs(account))
      {:ok, [lead, _]} = Payments.send_orders(scope, [a.id, b.id])

      assert {:ok, %{status: "ACSC"}} = Payments.refresh(lead)
      assert Enum.all?(Repo.all(PaymentOrder), &(&1.status == "ACSC"))
    end

    test "send_orders/2 refuses mixed payment types", %{scope: scope, account: account} do
      {:ok, a} = Payments.create_draft(scope, attrs(account))
      {:ok, b} = Payments.create_draft(scope, attrs(account, %{"payment_type" => "INST_SEPA"}))

      assert {:error, :mixed_payment_types} = Payments.send_orders(scope, [a.id, b.id])
      assert length(Payments.list_drafts(scope)) == 2
    end

    test "send_orders/2 refuses another user's draft", %{scope: scope, account: account} do
      {:ok, draft} = Payments.create_draft(scope, attrs(account))
      other = Finance.Accounts.Scope.for_user(user_fixture())

      assert {:error, :not_a_draft} = Payments.send_orders(other, [draft.id])
      assert {:error, :nothing_selected} = Payments.send_orders(scope, [])
    end

    test "sending remembers the recipient", %{scope: scope, account: account} do
      {:ok, _} = Payments.create_transfer(scope, attrs(account))

      assert [%{name: "Vermieter GmbH", iban: "DE02120300000000202051"}] =
               Finance.Recipients.list(scope)
    end
  end

  describe "internal transfers" do
    test "create_draft/2 takes payee name and IBAN from the target account", %{
      scope: scope,
      account: account
    } do
      target = internal_account!(scope)

      assert {:ok, draft} = Payments.create_draft(scope, internal_attrs(account, target))

      assert draft.payment_type == "INTERNAL"
      assert draft.target_account_id == target.id
      assert draft.target_account.id == target.id
      assert draft.creditor_name == "Jonas Hinrichs"
      assert draft.creditor_iban == target.iban
      assert PaymentOrder.internal?(draft)
    end

    test "create_transfer/2 sends the internal transfer as a regular SEPA payment", %{
      scope: scope,
      account: account
    } do
      target = internal_account!(scope)
      test_pid = self()

      Stub.put_start_payment(fn request ->
        send(test_pid, {:request, request})
        {:ok, %{payment_id: "internal-1", url: "https://bank.example/pay", status: "RCVD"}}
      end)

      assert {:ok, order} = Payments.create_transfer(scope, internal_attrs(account, target))

      assert order.payment_type == "INTERNAL"
      assert order.creditor_iban == target.iban

      assert_received {:request, %{payment_type: "SEPA", transactions: [transaction]}}
      assert transaction.iban == target.iban
      assert transaction.name == "Jonas Hinrichs"
    end

    test "an instant internal transfer keeps the target and the instant type", %{
      scope: scope,
      account: account
    } do
      target = internal_account!(scope)

      assert {:ok, draft} =
               Payments.create_draft(
                 scope,
                 internal_attrs(account, target, %{"payment_type" => "INST_INTERNAL"})
               )

      assert draft.payment_type == "INST_INTERNAL"
      assert draft.target_account_id == target.id
      assert draft.creditor_iban == target.iban
      assert PaymentOrder.internal?(draft)
      assert PaymentOrder.instant?(draft)
    end

    test "create_transfer/2 sends an instant internal transfer as INST_SEPA", %{
      scope: scope,
      account: account
    } do
      target = internal_account!(scope)
      test_pid = self()

      Stub.put_start_payment(fn request ->
        send(test_pid, {:request, request})

        {:ok,
         %{payment_id: "internal-instant-1", url: "https://bank.example/pay", status: "RCVD"}}
      end)

      assert {:ok, order} =
               Payments.create_transfer(
                 scope,
                 internal_attrs(account, target, %{"payment_type" => "INST_INTERNAL"})
               )

      assert order.payment_type == "INST_INTERNAL"
      assert_received {:request, %{payment_type: "INST_SEPA"}}
    end

    test "sending an internal transfer does not add the target to the recipients", %{
      scope: scope,
      account: account
    } do
      target = internal_account!(scope)
      {:ok, _} = Payments.create_transfer(scope, internal_attrs(account, target))

      assert Finance.Recipients.list(scope) == []
    end

    test "refuses a transfer to the source account", %{scope: scope, account: account} do
      target = %{account | owner: "Jonas Hinrichs"}

      assert {:error, :same_account} =
               Payments.create_draft(scope, internal_attrs(account, target))
    end

    test "refuses a target without an account holder", %{scope: scope, account: account} do
      target = internal_account!(scope, %{"owner" => nil})

      assert {:error, :target_missing_owner} =
               Payments.create_draft(scope, internal_attrs(account, target))
    end

    test "refuses a target without an IBAN", %{scope: scope, account: account} do
      target = internal_account!(scope, %{"iban" => nil})

      assert {:error, :target_missing_iban} =
               Payments.create_draft(scope, internal_attrs(account, target))
    end

    test "refuses another user's account as target", %{scope: scope, account: account} do
      other = Finance.Accounts.Scope.for_user(user_fixture())
      target = internal_account!(other)

      assert {:error, :target_account_not_found} =
               Payments.create_draft(scope, internal_attrs(account, target))
    end

    test "requires a target account", %{scope: scope, account: account} do
      attrs = Map.delete(internal_attrs(account, account), "target_account_id")

      assert {:error, :missing_target_account} = Payments.create_draft(scope, attrs)
    end

    test "switching a draft back to a regular transfer clears the target", %{
      scope: scope,
      account: account
    } do
      target = internal_account!(scope)
      {:ok, draft} = Payments.create_draft(scope, internal_attrs(account, target))

      assert {:ok, updated} = Payments.update_draft(scope, draft, attrs(account))
      assert updated.payment_type == "SEPA"
      assert is_nil(updated.target_account_id)
    end
  end

  describe "list_internal_accounts/1" do
    test "returns every open own account with an IBAN", %{scope: scope, account: account} do
      target = internal_account!(scope)
      without_iban = internal_account!(scope, %{"iban" => nil})
      closed = internal_account!(scope, %{"iban" => "DE75512108001245126199", "closed" => true})

      ids = scope |> Payments.list_internal_accounts() |> Enum.map(& &1.id)

      assert account.id in ids
      assert target.id in ids
      refute without_iban.id in ids
      refute closed.id in ids
    end
  end
end
