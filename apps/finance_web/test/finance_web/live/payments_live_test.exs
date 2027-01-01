defmodule FinanceWeb.PaymentsLiveTest do
  use FinanceWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Finance.BankingFixtures

  alias Finance.Accounts
  alias Finance.Payments
  alias Finance.Payments.PaymentOrder
  alias Finance.PaymentTemplates
  alias Finance.Repo
  alias Finance.Settings

  setup :register_and_log_in_user

  defp payable_account!(scope) do
    connection = bank_connection_fixture(scope)

    {:ok, account} =
      Accounts.create_account(scope, %{
        "name" => "Girokonto",
        "iban" => "DE89370400440532013000",
        "balance" => "1000"
      })

    account
    |> Ecto.Changeset.change(%{bank_connection_id: connection.id})
    |> Repo.update!()
  end

  defp fints_account!(scope) do
    connection =
      bank_connection_fixture(scope, %{
        provider: "fints",
        aspsp_name: "DKB FinTS",
        metadata: %{"profile" => "dkb"}
      })

    {:ok, account} =
      Accounts.create_account(scope, %{
        "name" => "FinTS Girokonto",
        "iban" => "DE89370400440532013000",
        "balance" => "1000"
      })

    account
    |> Ecto.Changeset.change(%{bank_connection_id: connection.id})
    |> Repo.update!()
  end

  defp form_attrs(account) do
    %{
      "account_id" => to_string(account.id),
      "creditor_name" => "Vermieter GmbH",
      "creditor_iban" => "DE02120300000000202051",
      "amount" => "850.00",
      "remittance" => "Miete Januar",
      "payment_type" => "SEPA"
    }
  end

  defp target_account!(scope, overrides \\ %{}) do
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

  defp internal_form_attrs(account, target) do
    %{
      "account_id" => to_string(account.id),
      "target_account_id" => to_string(target.id),
      "amount" => "100.00",
      "remittance" => "Notgroschen",
      "payment_type" => "INTERNAL"
    }
  end

  defp create_template(scope) do
    PaymentTemplates.create(scope, %{
      "name" => "Miete",
      "creditor_name" => "Vermieter GmbH",
      "creditor_iban" => "DE02120300000000202051",
      "amount" => "850.00",
      "remittance" => "Miete Januar"
    })
  end

  test "explains the missing bank connection", %{conn: conn} do
    {:ok, view, html} = live(conn, ~p"/payments")

    assert html =~ "Noch keine Zahlungen"
    assert has_element?(view, "#payments-no-account")
    refute has_element?(view, "#payments-form")
  end

  test "sends the customer to the bank after submit", %{conn: conn, scope: scope} do
    account = payable_account!(scope)

    {:ok, view, _html} = live(conn, ~p"/payments")
    view |> element("#new-payment") |> render_click()

    assert {:error, {:redirect, %{to: url}}} =
             view
             |> element("#payment-order-form")
             |> render_submit(%{"payment_order" => form_attrs(account), "intent" => "send"})

    assert url =~ "https://bank.example/pay"

    [order] = Repo.all(PaymentOrder)
    assert order.authorization_url == url
    assert order.status == "RCVD"
  end

  test "keeps the outbox as the default action", %{conn: conn, scope: scope} do
    payable_account!(scope)

    {:ok, view, _html} = live(conn, ~p"/payments")
    view |> element("#new-payment") |> render_click()

    html = render(view)
    assert :binary.match(html, "save-draft") < :binary.match(html, "send-now")
  end

  test "makes sending the default action when the outbox is off", %{
    conn: conn,
    scope: scope
  } do
    payable_account!(scope)
    {:ok, _} = Settings.update_settings(scope, %{"save_in_outbox" => "false"})

    {:ok, view, _html} = live(conn, ~p"/payments")
    view |> element("#new-payment") |> render_click()

    html = render(view)
    assert :binary.match(html, "send-now") < :binary.match(html, "save-draft")
  end

  test "shows a template confirmation before sending", %{conn: conn, scope: scope} do
    payable_account!(scope)
    {:ok, template} = create_template(scope)

    {:ok, view, html} = live(conn, ~p"/payments?template=#{template.id}&confirm=1")

    assert html =~ "Überweisung bestätigen"
    assert has_element?(view, "#payment-confirm", "Vermieter GmbH")
    assert has_element?(view, "#payment-confirm", "850,00 €")
    refute has_element?(view, "#payment-order-form")

    view |> element("#confirm-edit") |> render_click()
    assert has_element?(view, "#payment-order-form")
    refute has_element?(view, "#payment-confirm")
  end

  test "sends a confirmed template without editing", %{conn: conn, scope: scope} do
    payable_account!(scope)
    {:ok, template} = create_template(scope)

    {:ok, view, _html} = live(conn, ~p"/payments?template=#{template.id}&confirm=1")

    assert {:error, {:redirect, %{to: url}}} =
             view |> element("#confirm-send") |> render_click()

    assert url =~ "https://bank.example/pay"
    [order] = Repo.all(PaymentOrder)
    assert order.status == "RCVD"
    assert Decimal.equal?(order.amount, Decimal.new("850.00"))
  end

  test "shows and answers a VoP challenge", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/payments")

    send(
      view.pid,
      {:vop_challenge, self(),
       %{
         "type" => "vop",
         "name" => "Max Mustermann",
         "iban" => "DE02120300000000202051",
         "text" => "Der Name weicht ab."
       }}
    )

    assert has_element?(view, "#vop-dialog")
    assert render(view) =~ "Namensabgleich"
    assert render(view) =~ "Max Mustermann"

    view |> element("#vop-form") |> render_submit(%{"decision" => "accept"})

    assert_receive {:vop_response, :accept}
    refute has_element?(view, "#vop-dialog")
  end

  test "offers the PIN prompt to password managers", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/payments")

    send(
      view.pid,
      {:tan_challenge, self(), %{"type" => "password", "username" => "kunde42"}}
    )

    assert has_element?(view, ~s(#tan-username[autocomplete="username"][value="kunde42"]))
    assert has_element?(view, ~s(#tan-secret[autocomplete="current-password"]))
  end

  test "can cancel a VoP challenge", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/payments")

    send(view.pid, {:vop_challenge, self(), %{"type" => "vop", "name" => "Max"}})

    assert has_element?(view, "#vop-dialog")
    view |> element("#vop-dialog button", "Abbrechen") |> render_click()

    assert_receive {:vop_response, :reject}
    refute has_element?(view, "#vop-dialog")
  end

  test "rejects a FinTS batch in the outbox", %{conn: conn, scope: scope} do
    account = fints_account!(scope)
    {:ok, first} = Payments.create_draft(scope, form_attrs(account))
    {:ok, second} = Payments.create_draft(scope, form_attrs(account))

    {:ok, view, _html} = live(conn, ~p"/payments")

    html =
      view
      |> element("#outbox-form")
      |> render_submit(%{"ids" => [to_string(first.id), to_string(second.id)]})

    assert html =~ "FinTS sendet Überweisungen einzeln"
    assert length(Payments.list_drafts(scope)) == 2
  end

  test "shows validation errors without contacting the bank", %{conn: conn, scope: scope} do
    account = payable_account!(scope)

    {:ok, view, _html} = live(conn, ~p"/payments")
    view |> element("#new-payment") |> render_click()

    html =
      view
      |> element("#payment-order-form")
      |> render_submit(%{
        "payment_order" => form_attrs(account) |> Map.put("creditor_iban", "DE12"),
        "intent" => "send"
      })

    assert html =~ "gültige IBAN"
    assert Repo.aggregate(PaymentOrder, :count) == 0
  end

  describe "smart paste" do
    @invoice """
    Empfänger: E. Breuninger GmbH & Co.
    Bank: DZ-Bank Frankfurt
    IBAN: DE03 5006 0400 0000 1320 00
    BIC: GENODEFFXXX
    Verwendungszweck: DE248133510
    """

    test "fills the transfer from pasted bank details and keeps other fields", %{
      conn: conn,
      scope: scope
    } do
      account = payable_account!(scope)

      {:ok, view, _html} = live(conn, ~p"/payments")
      view |> element("#new-payment") |> render_click()

      view
      |> element("#payment-order-form")
      |> render_change(%{"payment_order" => %{"account_id" => account.id, "amount" => "42.00"}})

      view |> element("#smart-paste") |> render_hook("smart-paste", %{"text" => @invoice})

      assert has_element?(
               view,
               "#payment-order-form input[name='payment_order[creditor_name]'][value='E. Breuninger GmbH & Co.']"
             )

      assert has_element?(
               view,
               "#payment-order-form input[name='payment_order[creditor_iban]'][value='DE03500604000000132000']"
             )

      assert has_element?(
               view,
               "#payment-order-form input[name='payment_order[creditor_bic]'][value='GENODEFFXXX']"
             )

      assert has_element?(
               view,
               "#payment-order-form input[name='payment_order[remittance]'][value='DE248133510']"
             )

      assert has_element?(
               view,
               "#payment-order-form input[name='payment_order[amount]'][value='42.00']"
             )

      assert has_element?(view, "#payment-order-form option[value='#{account.id}'][selected]")

      # A second paste without BIC must not keep the BIC of the first IBAN.
      view
      |> element("#smart-paste")
      |> render_hook("smart-paste", %{"text" => "IBAN DE02 1203 0000 0000 2020 51"})

      assert has_element?(
               view,
               "#payment-order-form input[name='payment_order[creditor_iban]'][value='DE02120300000000202051']"
             )

      refute has_element?(
               view,
               "#payment-order-form input[name='payment_order[creditor_bic]'][value='GENODEFFXXX']"
             )

      assert has_element?(
               view,
               "#payment-order-form input[name='payment_order[remittance]'][value='DE248133510']"
             )
    end

    test "reports text without a valid IBAN and leaves the form alone", %{
      conn: conn,
      scope: scope
    } do
      payable_account!(scope)

      {:ok, view, _html} = live(conn, ~p"/payments")
      view |> element("#new-payment") |> render_click()

      html = view |> element("#smart-paste") |> render_hook("smart-paste", %{"text" => "Hallo"})

      assert html =~ "keine gültige IBAN"

      refute has_element?(
               view,
               "#payment-order-form input[name='payment_order[creditor_iban]'][value]:not([value=''])"
             )
    end

    test "is not offered for internal transfers", %{conn: conn, scope: scope} do
      payable_account!(scope)
      target_account!(scope)

      {:ok, view, _html} = live(conn, ~p"/payments")
      view |> element("#new-internal-transfer") |> render_click()

      assert has_element?(view, "#payment-order-form")
      refute has_element?(view, "#smart-paste")
    end
  end

  test "lists orders with their status", %{conn: conn, scope: scope} do
    account = payable_account!(scope)
    {:ok, order} = Payments.create_transfer(scope, form_attrs(account))

    {:ok, view, _html} = live(conn, ~p"/payments")

    assert has_element?(view, "#payment-order-#{order.id}", "Eingereicht")
    assert has_element?(view, "#payment-order-#{order.id}", "850,00 €")
  end

  test "loads further sent orders on demand", %{conn: conn, scope: scope} do
    account = payable_account!(scope)
    sent_at = ~U[2026-12-01 10:00:00Z]

    orders =
      for i <- 1..27 do
        {:ok, order} = Payments.create_transfer(scope, form_attrs(account))

        order
        |> Ecto.Changeset.change(sent_at: DateTime.add(sent_at, i, :minute))
        |> Repo.update!()
      end

    [oldest, second_oldest | _] = orders
    newest = List.last(orders)

    {:ok, view, _html} = live(conn, ~p"/payments")

    assert has_element?(view, "#payment-order-#{newest.id}")
    refute has_element?(view, "#payment-order-#{oldest.id}")

    # Reloading after an action keeps the loaded rows, but not more.
    view
    |> element("#payment-order-#{newest.id} button", "Status aktualisieren")
    |> render_click()

    refute has_element?(view, "#payment-order-#{second_oldest.id}")

    view |> element("#load-more-sent") |> render_click()

    assert has_element?(view, "#payment-order-#{oldest.id}")
    assert has_element?(view, "#payment-order-#{second_oldest.id}")
    assert has_element?(view, "#payment-order-#{newest.id}")
    refute has_element?(view, "#load-more-sent")
  end

  test "refreshes a status on demand", %{conn: conn, scope: scope} do
    account = payable_account!(scope)
    {:ok, order} = Payments.create_transfer(scope, form_attrs(account))

    {:ok, view, _html} = live(conn, ~p"/payments")

    html =
      view
      |> element("#payment-order-#{order.id} button", "Status aktualisieren")
      |> render_click()

    assert html =~ "Ausgeführt"
    refute has_element?(view, "#payment-order-#{order.id} button", "Status aktualisieren")
  end

  test "shows a rejected payment with its reason", %{conn: conn, scope: scope} do
    account = payable_account!(scope)
    {:ok, order} = Payments.create_transfer(scope, form_attrs(account))

    order
    |> Ecto.Changeset.change(%{
      status: "RJCT",
      final_status: true,
      status_reason: "Konto nicht gedeckt"
    })
    |> Repo.update!()

    {:ok, view, _html} = live(conn, ~p"/payments")

    assert has_element?(view, "#payment-order-#{order.id}", "Abgelehnt")
    assert has_element?(view, "#payment-order-#{order.id}", "Konto nicht gedeckt")
  end

  describe "scheduled FinTS transfers" do
    defp scheduled_order!(scope, account, date) do
      {:ok, draft} =
        Payments.create_draft(
          scope,
          Map.put(form_attrs(account), "requested_execution_date", date)
        )

      draft
      |> PaymentOrder.provider_changeset(%{
        provider: "fints",
        bank_connection_id: account.bank_connection_id,
        provider_payment_id: "ORDER-1",
        status: "accepted",
        final_status: false,
        sent_at: DateTime.utc_now() |> DateTime.truncate(:second)
      })
      |> Repo.update!()
    end

    test "offers to delete a transfer the bank still holds", %{conn: conn, scope: scope} do
      account = fints_account!(scope)
      future = scheduled_order!(scope, account, Date.add(Date.utc_today(), 10))
      due = scheduled_order!(scope, account, Date.utc_today())

      {:ok, view, _html} = live(conn, ~p"/payments")

      assert has_element?(view, "#delete-scheduled-#{future.id}")
      assert has_element?(view, "#edit-scheduled-#{future.id}")
      refute has_element?(view, "#delete-scheduled-#{due.id}")
      refute has_element?(view, "#edit-scheduled-#{due.id}")
    end

    test "opens the change form with the current values and validates it", %{
      conn: conn,
      scope: scope
    } do
      account = fints_account!(scope)
      order = scheduled_order!(scope, account, Date.add(Date.utc_today(), 10))

      {:ok, view, _html} = live(conn, ~p"/payments")
      view |> element("#edit-scheduled-#{order.id}") |> render_click()

      assert has_element?(view, "#scheduled-change-form")

      assert has_element?(
               view,
               ~s(#scheduled-change-form input[name="change[amount]"][value^="850"])
             )

      assert has_element?(
               view,
               ~s(#scheduled-change-form input[name="change[remittance]"][value="Miete Januar"])
             )

      view
      |> form("#scheduled-change-form",
        change: %{
          amount: "10",
          requested_execution_date: Date.to_iso8601(Date.utc_today()),
          remittance: "Neu"
        }
      )
      |> render_submit()

      # Invalid input keeps the form open and never reaches the bank.
      assert has_element?(view, "#scheduled-change-form")
      assert render(view) =~ "muss nach heute liegen"
      assert Repo.get!(PaymentOrder, order.id).remittance == "Miete Januar"

      view |> element("#scheduled-change-cancel") |> render_click()
      refute has_element?(view, "#scheduled-change-form")
    end

    test "reports a failed change and keeps the order", %{conn: conn, scope: scope} do
      account = fints_account!(scope)
      order = scheduled_order!(scope, account, Date.add(Date.utc_today(), 10))

      {:ok, view, _html} = live(conn, ~p"/payments")
      view |> element("#edit-scheduled-#{order.id}") |> render_click()

      view
      |> form("#scheduled-change-form",
        change: %{
          amount: "900",
          requested_execution_date: Date.to_iso8601(Date.add(Date.utc_today(), 20)),
          remittance: "Neu"
        }
      )
      |> render_submit()

      refute has_element?(view, "#scheduled-change-form")
      # Without a stored FinTS state the task fails before reaching a bank.
      assert eventually(fn -> has_element?(view, "#flash-error") end)
      assert Repo.get!(PaymentOrder, order.id).remittance == "Miete Januar"
    end

    test "reports a failed deletion and keeps the order", %{conn: conn, scope: scope} do
      account = fints_account!(scope)
      order = scheduled_order!(scope, account, Date.add(Date.utc_today(), 10))

      {:ok, view, _html} = live(conn, ~p"/payments")
      view |> element("#delete-scheduled-#{order.id}") |> render_click()

      # Without a stored FinTS state the task fails before reaching a bank.
      assert eventually(fn -> has_element?(view, "#flash-error") end)
      assert Repo.get!(PaymentOrder, order.id).status == "accepted"
      assert has_element?(view, "#delete-scheduled-#{order.id}")
    end
  end

  defp eventually(fun, attempts \\ 50) do
    cond do
      fun.() -> true
      attempts == 0 -> false
      true -> Process.sleep(20) && eventually(fun, attempts - 1)
    end
  end

  describe "outbox" do
    test "saves a draft without contacting the bank", %{conn: conn, scope: scope} do
      account = payable_account!(scope)

      {:ok, view, _html} = live(conn, ~p"/payments")
      view |> element("#new-payment") |> render_click()

      view
      |> element("#payment-order-form")
      |> render_submit(%{"payment_order" => form_attrs(account), "intent" => "draft"})

      [draft] = Payments.list_drafts(scope)
      assert has_element?(view, "#draft-#{draft.id}")
      refute has_element?(view, "#payment-order-form")
    end

    test "edits a draft", %{conn: conn, scope: scope} do
      account = payable_account!(scope)
      {:ok, draft} = Payments.create_draft(scope, form_attrs(account))

      {:ok, view, _html} = live(conn, ~p"/payments")
      view |> element("#draft-#{draft.id} button[phx-click=edit-draft]") |> render_click()

      view
      |> element("#payment-order-form")
      |> render_submit(%{
        "payment_order" => Map.put(form_attrs(account), "creditor_name", "Neue Miete GmbH"),
        "intent" => "draft"
      })

      assert has_element?(view, "#draft-#{draft.id}", "Neue Miete GmbH")
    end

    test "sends the selected drafts as one batch", %{conn: conn, scope: scope} do
      account = payable_account!(scope)
      {:ok, a} = Payments.create_draft(scope, form_attrs(account))
      {:ok, b} = Payments.create_draft(scope, form_attrs(account))

      {:ok, view, _html} = live(conn, ~p"/payments")

      assert {:error, {:redirect, %{to: url}}} =
               view
               |> element("#outbox-form")
               |> render_submit(%{"ids" => [to_string(a.id), to_string(b.id)]})

      assert url =~ "https://bank.example/pay"
      assert Payments.list_drafts(scope) == []
      assert [%{batch_id: batch}, %{batch_id: batch}] = Repo.all(PaymentOrder)
      assert batch
    end

    test "deletes a draft", %{conn: conn, scope: scope} do
      account = payable_account!(scope)
      {:ok, draft} = Payments.create_draft(scope, form_attrs(account))

      {:ok, view, _html} = live(conn, ~p"/payments")
      view |> element("#draft-#{draft.id} button[phx-click=delete-draft]") |> render_click()

      refute has_element?(view, "#draft-#{draft.id}")
      assert Payments.list_drafts(scope) == []
    end

    test "fills IBAN from a saved recipient", %{conn: conn, scope: scope} do
      account = payable_account!(scope)

      {:ok, _} =
        Finance.Recipients.create(scope, %{
          "name" => "Stadtwerke",
          "iban" => "DE02120300000000202051"
        })

      {:ok, view, _html} = live(conn, ~p"/payments")
      view |> element("#new-payment") |> render_click()

      view
      |> element("#payment-order-form")
      |> render_change(%{
        "payment_order" =>
          form_attrs(account)
          |> Map.merge(%{"creditor_name" => "Stadtwerke", "creditor_iban" => ""})
      })

      assert has_element?(view, "#recipient-suggestions option[value=Stadtwerke]")
      assert has_element?(view, "#payment_order_creditor_iban[value=DE02120300000000202051]")
    end

    test "saves an internal transfer with the target account as payee", %{
      conn: conn,
      scope: scope
    } do
      account = payable_account!(scope)
      target = target_account!(scope)

      {:ok, view, _html} = live(conn, ~p"/payments")
      view |> element("#new-internal-transfer") |> render_click()

      assert has_element?(view, "#payment_order_target_account_id")
      refute has_element?(view, "#payment_order_creditor_iban")

      view
      |> element("#payment-order-form")
      |> render_submit(%{
        "payment_order" => internal_form_attrs(account, target),
        "intent" => "draft"
      })

      [draft] = Payments.list_drafts(scope)
      assert draft.payment_type == "INTERNAL"
      assert draft.target_account_id == target.id
      assert draft.creditor_name == "Jonas Hinrichs"
      assert has_element?(view, "#draft-#{draft.id}", "Umbuchung auf Tagesgeld")
      assert has_element?(view, "#draft-#{draft.id}", "Umbuchung")
    end

    test "saves an instant internal transfer", %{conn: conn, scope: scope} do
      account = payable_account!(scope)
      target = target_account!(scope)

      {:ok, view, _html} = live(conn, ~p"/payments")
      view |> element("#new-internal-transfer") |> render_click()

      assert has_element?(view, "#payment_order_payment_type option[value=INST_INTERNAL]")

      view
      |> element("#payment-order-form")
      |> render_submit(%{
        "payment_order" =>
          internal_form_attrs(account, target)
          |> Map.put("payment_type", "INST_INTERNAL"),
        "intent" => "draft"
      })

      [draft] = Payments.list_drafts(scope)
      assert draft.payment_type == "INST_INTERNAL"
      assert draft.target_account_id == target.id
      assert PaymentOrder.internal?(draft)
      assert has_element?(view, "#draft-#{draft.id}", "Instant-Umbuchung")
    end

    test "sends an internal transfer to the bank", %{conn: conn, scope: scope} do
      account = payable_account!(scope)
      target = target_account!(scope)

      {:ok, view, _html} = live(conn, ~p"/payments")
      view |> element("#new-internal-transfer") |> render_click()

      assert {:error, {:redirect, %{to: url}}} =
               view
               |> element("#payment-order-form")
               |> render_submit(%{
                 "payment_order" => internal_form_attrs(account, target),
                 "intent" => "send"
               })

      assert url =~ "https://bank.example/pay"
      [order] = Repo.all(PaymentOrder)
      assert order.payment_type == "INTERNAL"
      assert order.creditor_iban == target.iban
    end

    test "explains a missing account holder on the target", %{conn: conn, scope: scope} do
      account = payable_account!(scope)
      target = target_account!(scope, %{"owner" => nil})

      {:ok, view, _html} = live(conn, ~p"/payments")
      view |> element("#new-internal-transfer") |> render_click()

      html =
        view
        |> element("#payment-order-form")
        |> render_submit(%{
          "payment_order" => internal_form_attrs(account, target),
          "intent" => "draft"
        })

      assert html =~ "fehlt der Inhabername"
      assert Payments.list_drafts(scope) == []
    end

    test "editing an internal draft reopens the target selection", %{conn: conn, scope: scope} do
      account = payable_account!(scope)
      target = target_account!(scope)
      {:ok, draft} = Payments.create_draft(scope, internal_form_attrs(account, target))

      {:ok, view, _html} = live(conn, ~p"/payments")
      view |> element("#draft-#{draft.id} button[phx-click=edit-draft]") |> render_click()

      assert has_element?(view, "#payment_order_target_account_id")
      refute has_element?(view, "#payment_order_creditor_name")
    end

    test "prefills the form from a template", %{conn: conn, scope: scope} do
      payable_account!(scope)

      {:ok, template} =
        Finance.PaymentTemplates.create(scope, %{
          "name" => "Miete",
          "creditor_name" => "Vermieter GmbH",
          "creditor_iban" => "DE02120300000000202051",
          "amount" => "850"
        })

      {:ok, view, _html} = live(conn, ~p"/payments?template=#{template.id}")

      assert has_element?(view, "#payment_order_creditor_name[value='Vermieter GmbH']")
      assert has_element?(view, "#payment_order_creditor_iban[value=DE02120300000000202051]")
    end
  end
end
