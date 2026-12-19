defmodule FinanceWeb.RuleLiveTest do
  use FinanceWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  setup :register_and_log_in_user

  alias Finance.Transactions

  defp group(scope, name \\ "Shopping") do
    {:ok, group} = Transactions.find_or_create_group(scope.user.id, name)
    group
  end

  test "shows empty state", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/rules")
    assert has_element?(view, "td", "Noch keine Regeln.")
  end

  test "creates a rule with an expression via the form", %{conn: conn, scope: scope} do
    g = group(scope)
    {:ok, view, _html} = live(conn, ~p"/rules")

    view |> element("button", "+ Regel") |> render_click()
    assert has_element?(view, "#rule-expression")

    view
    |> element("#rule-form")
    |> render_submit(%{
      "rule" => %{
        "name" => "Amazon",
        "group_id" => to_string(g.id),
        "tags" => "online",
        "expression" => "name:AMAZON OR *AMZN*"
      }
    })

    assert [rule] = Transactions.list_rules(scope)
    assert rule.name == "Amazon"
    assert rule.group_id == g.id
    assert rule.tags == ["online"]
    assert rule.expression == "name:AMAZON OR *AMZN*"

    assert has_element?(view, "#rule-row-#{rule.id}", "name:AMAZON OR *AMZN*")
  end

  test "shows a syntax error and keeps the form open", %{conn: conn, scope: scope} do
    g = group(scope)
    {:ok, view, _html} = live(conn, ~p"/rules")

    view |> element("button", "+ Regel") |> render_click()

    view
    |> element("#rule-form")
    |> render_change(%{"rule" => %{"name" => "Kaputt", "expression" => "(rewe"}})

    assert has_element?(view, "#rule-expression-error")
    refute has_element?(view, "#rule-preview")

    view
    |> element("#rule-form")
    |> render_submit(%{
      "rule" => %{"name" => "Kaputt", "group_id" => to_string(g.id), "expression" => "(rewe"}
    })

    assert Transactions.list_rules(scope) == []
    assert has_element?(view, "#rule-form")
  end

  test "rejects a rule without an expression", %{conn: conn, scope: scope} do
    g = group(scope)
    {:ok, view, _html} = live(conn, ~p"/rules")

    view |> element("button", "+ Regel") |> render_click()

    view
    |> element("#rule-form")
    |> render_submit(%{"rule" => %{"name" => "Leer", "group_id" => to_string(g.id)}})

    assert Transactions.list_rules(scope) == []
    assert has_element?(view, "#rule-form")
  end

  test "previews the bookings an expression matches", %{conn: conn, scope: scope} do
    hit = Finance.TransactionsFixtures.transaction_fixture(scope, %{payee: "AMAZON EU"})
    miss = Finance.TransactionsFixtures.transaction_fixture(scope, %{payee: "REWE"})

    {:ok, view, _html} = live(conn, ~p"/rules")
    view |> element("button", "+ Regel") |> render_click()

    view
    |> element("#rule-form")
    |> render_change(%{"rule" => %{"name" => "Amazon", "expression" => "name:amazon"}})

    assert has_element?(view, "#rule-preview-count", "1")
    assert has_element?(view, "#rule-preview-#{hit.id}")
    refute has_element?(view, "#rule-preview-#{miss.id}")
  end

  test "toggles active state", %{conn: conn, scope: scope} do
    g = group(scope)

    {:ok, %{rule: rule}} =
      Transactions.create_rule(scope, %{
        "name" => "Amazon",
        "group_id" => g.id,
        "expression" => "payee:*amazon*"
      })

    {:ok, view, _html} = live(conn, ~p"/rules")
    assert has_element?(view, "#rule-row-#{rule.id} button", "Aktiv")

    view |> element("#rule-row-#{rule.id} button", "Aktiv") |> render_click()

    assert has_element?(view, "#rule-row-#{rule.id} button", "Inaktiv")
    refute Transactions.get_rule!(scope, rule.id).active
  end

  test "applies all rules to open bookings via the button", %{conn: conn, scope: scope} do
    g = group(scope)

    {:ok, _} =
      Transactions.create_rule(scope, %{
        "name" => "Amazon",
        "group_id" => g.id,
        "expression" => "payee:*amazon*"
      })

    # Booking created AFTER the rule, so it stays open (rules only auto-apply on
    # rule save) — the button is what categorizes it.
    tx = Finance.TransactionsFixtures.transaction_fixture(scope, %{payee: "AMAZON", purpose: "z"})
    assert is_nil(Transactions.get_transaction!(scope, tx.id).group_id)

    {:ok, view, _html} = live(conn, ~p"/rules")

    view |> element("#apply-all-rules-button") |> render_click()

    assert Transactions.get_transaction!(scope, tx.id).group_id == g.id
  end

  test "applies rules to all bookings via the button", %{
    conn: conn,
    scope: scope
  } do
    g = group(scope)
    {:ok, other} = Transactions.find_or_create_group(scope.user.id, "Sonstiges")

    {:ok, _} =
      Transactions.create_rule(scope, %{
        "name" => "Amazon",
        "group_id" => g.id,
        "expression" => "payee:*amazon*"
      })

    # Auto-categorized booking matching the rule → the "all" button overwrites it.
    tx = Finance.TransactionsFixtures.transaction_fixture(scope, %{payee: "AMAZON", purpose: "z"})
    {:ok, _} = Transactions.assign_group(tx, other, "auto")

    {:ok, view, _html} = live(conn, ~p"/rules")

    view |> element("#apply-everything-rules-button") |> render_click()

    assert Transactions.get_transaction!(scope, tx.id).group_id == g.id
  end

  test "deletes a rule", %{conn: conn, scope: scope} do
    g = group(scope)

    {:ok, %{rule: rule}} =
      Transactions.create_rule(scope, %{
        "name" => "Amazon",
        "group_id" => g.id,
        "expression" => "payee:*amazon*"
      })

    {:ok, view, _html} = live(conn, ~p"/rules")

    view |> element("#rule-row-#{rule.id} button", "Löschen") |> render_click()

    refute has_element?(view, "#rule-row-#{rule.id}")
    assert Transactions.list_rules(scope) == []
  end

  describe "search" do
    setup %{scope: scope} do
      {:ok, %{rule: edeka}} =
        Transactions.create_rule(scope, %{
          "name" => "EDEKA",
          "group_id" => group(scope, "Lebensmittel").id,
          "expression" => "payee:*EDEKA*"
        })

      {:ok, %{rule: toom}} =
        Transactions.create_rule(scope, %{
          "name" => "Haushalt",
          "group_id" => group(scope, "Haushaltsmittel").id,
          "tags" => "baumarkt",
          "expression" => "name:\"toom bm\""
        })

      %{edeka: edeka, toom: toom}
    end

    for {field, term} <- [
          name: "haushalt",
          expression: "TOOM",
          category: "haushaltsm",
          tag: "baum"
        ] do
      test "filters rules by #{field}", %{conn: conn, edeka: edeka, toom: toom} do
        {:ok, view, _html} = live(conn, ~p"/rules")

        view |> element("#rule-search-form") |> render_change(%{"q" => unquote(term)})

        assert has_element?(view, "#rule-row-#{toom.id}")
        refute has_element?(view, "#rule-row-#{edeka.id}")
      end
    end

    test "shows a hint when nothing matches and everything again when cleared", %{
      conn: conn,
      edeka: edeka,
      toom: toom
    } do
      {:ok, view, _html} = live(conn, ~p"/rules")

      view |> element("#rule-search-form") |> render_change(%{"q" => "rewe"})
      assert has_element?(view, "#rule-search-empty")
      refute has_element?(view, "#rule-row-#{edeka.id}")

      view |> element("#rule-search-form") |> render_change(%{"q" => ""})
      refute has_element?(view, "#rule-search-empty")
      assert has_element?(view, "#rule-row-#{edeka.id}")
      assert has_element?(view, "#rule-row-#{toom.id}")
    end

    test "moving a filtered rule keeps the full order", %{
      conn: conn,
      scope: scope,
      edeka: edeka,
      toom: toom
    } do
      {:ok, view, _html} = live(conn, ~p"/rules")
      view |> element("#rule-search-form") |> render_change(%{"q" => "toom"})

      # The only visible row is the second rule overall, so "up" stays enabled.
      view |> element("#rule-row-#{toom.id} button[phx-value-dir=up]") |> render_click()

      assert Enum.map(Transactions.list_rules(scope), & &1.id) == [toom.id, edeka.id]
      refute has_element?(view, "#rule-row-#{edeka.id}")
    end
  end

  describe "prefilled from a booking" do
    test "opens a new rule with the booking's term and previews it", %{
      conn: conn,
      scope: scope
    } do
      g = group(scope, "Haushalt")
      hit = Finance.TransactionsFixtures.transaction_fixture(scope, %{payee: "toom BM"})

      {:ok, view, _html} =
        live(conn, ~p"/rules?#{%{new: ~s(name:"toom BM"), name: "toom BM", group_id: g.id}}")

      assert has_element?(view, "#rule-form-wrapper", "Neue Regel")
      assert has_element?(view, "#rule-expression", ~s(name:"toom BM"))
      assert has_element?(view, "#rule-preview-#{hit.id}")

      view |> element("#rule-form") |> render_submit()

      assert [rule] = Transactions.list_rules(scope)
      assert rule.name == "toom BM"
      assert rule.group_id == g.id
      assert rule.expression == ~s(name:"toom BM")
    end

    test "appends the booking's term to an existing rule", %{conn: conn, scope: scope} do
      g = group(scope, "Haushalt")

      {:ok, %{rule: rule}} =
        Transactions.create_rule(scope, %{
          "name" => "Haushalt",
          "group_id" => g.id,
          "expression" => "name:OBI"
        })

      {:ok, view, _html} =
        live(conn, ~p"/rules?#{%{extend: rule.id, term: ~s(name:"toom BM")}}")

      assert has_element?(view, "#rule-form-wrapper", "Regel bearbeiten")
      assert has_element?(view, "#rule-expression", ~s(name:OBI OR name:"toom BM"))

      view |> element("#rule-form") |> render_submit()

      assert Transactions.get_rule!(scope, rule.id).expression == ~s(name:OBI OR name:"toom BM")
    end
  end
end
