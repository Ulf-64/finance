defmodule FinanceWeb.CategoryLiveTest do
  use FinanceWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  setup :register_and_log_in_user

  alias Finance.Accounts
  alias Finance.Transactions

  describe "Index" do
    test "renders header and groups list", %{conn: conn, scope: scope} do
      {:ok, _g} = Transactions.create_group(scope, %{name: "Lebensmittel"})
      {:ok, _g} = Transactions.create_group(scope, %{name: "Freizeit"})

      {:ok, _view, html} = live(conn, ~p"/categories")

      assert html =~ "Kategorien"
      assert html =~ "Lebensmittel"
      assert html =~ "Freizeit"
    end

    test "creates a new category", %{conn: conn, scope: scope} do
      {:ok, view, _html} = live(conn, ~p"/categories")

      view |> element("button", "+ Kategorie") |> render_click()

      view
      |> form("#category-form form", %{
        "transaction_group" => %{"name" => "Geschenke"}
      })
      |> render_submit()

      assert render(view) =~ "Geschenke"

      assert Transactions.list_groups(scope)
             |> Enum.any?(&(&1.name == "Geschenke"))
    end

    test "edits an existing category", %{conn: conn, scope: scope} do
      {:ok, group} = Transactions.create_group(scope, %{name: "Alt"})

      {:ok, view, _html} = live(conn, ~p"/categories")

      view |> element("#group-row-#{group.id} button", "Bearbeiten") |> render_click()

      view
      |> form("#category-form form", %{
        "transaction_group" => %{"name" => "Neu"}
      })
      |> render_submit()

      assert render(view) =~ "Neu"
      refute render(view) =~ "<td class=\"px-4 py-2 font-medium\">Alt</td>"
    end

    test "deletes a category", %{conn: conn, scope: scope} do
      {:ok, group} = Transactions.create_group(scope, %{name: "Weg"})

      {:ok, view, _html} = live(conn, ~p"/categories")
      assert render(view) =~ "Weg"

      view |> element("#group-row-#{group.id} button", "Löschen") |> render_click()

      refute render(view) =~ ">Weg<"
    end

    test "creates a category with a monthly budget", %{conn: conn, scope: scope} do
      {:ok, view, _html} = live(conn, ~p"/categories")

      view |> element("button", "+ Kategorie") |> render_click()

      view
      |> form("#category-form form", %{
        "transaction_group" => %{
          "name" => "Lebensmittel",
          "budget_amount" => "250.00"
        }
      })
      |> render_submit()

      html = render(view)
      assert html =~ "Lebensmittel"
      assert html =~ "250"

      group = Transactions.list_groups(scope) |> Enum.find(&(&1.name == "Lebensmittel"))
      assert Decimal.equal?(group.budget_amount, Decimal.new("250.00"))
    end

    test "creates a category with an interval, color, budget account and visibility flags",
         %{conn: conn, scope: scope} do
      {:ok, account} =
        Accounts.create_account(scope, %{name: "Gemeinsam", iban: "DE89370400440532013000"})

      {:ok, view, _html} = live(conn, ~p"/categories")
      view |> element("button", "+ Kategorie") |> render_click()

      view
      |> form("#category-form form", %{
        "transaction_group" => %{
          "name" => "Versicherung",
          "budget_amount" => "1200.00",
          "budget_interval" => "yearly",
          "apply_to_account_id" => to_string(account.id),
          "color" => "4f46e5",
          "show_in_reports" => "false",
          "show_in_diagrams" => "true",
          "transfer" => "true",
          "net_refunds" => "false"
        }
      })
      |> render_submit()

      group = Transactions.list_groups(scope) |> Enum.find(&(&1.name == "Versicherung"))
      assert group.budget_interval == "yearly"
      assert group.color == "#4f46e5"
      assert group.apply_to_account_id == account.id
      refute group.show_in_reports
      assert group.show_in_diagrams
      assert group.transfer
      refute group.net_refunds
      assert has_element?(view, "#category-transfer-#{group.id}")

      html = render(view)
      assert html =~ "jährlich"
      assert html =~ "#4f46e5"
    end

    test "rejects a negative budget_amount with a changeset error", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/categories")

      view |> element("button", "+ Kategorie") |> render_click()

      view
      |> form("#category-form form", %{
        "transaction_group" => %{
          "name" => "Negatives",
          "budget_amount" => "-5"
        }
      })
      |> render_submit()

      assert render(view) =~ "must be greater than or equal to 0"
    end

    test "save with blank name keeps the form open and surfaces a required error",
         %{conn: conn, scope: scope} do
      {:ok, view, _html} = live(conn, ~p"/categories")

      view |> element("button", "+ Kategorie") |> render_click()

      view
      |> form("#category-form form", %{
        "transaction_group" => %{"name" => ""}
      })
      |> render_submit()

      # Form is still open after the error branch fires
      assert has_element?(view, "#category-form")
      assert render(view) =~ "can&#39;t be blank"
      assert Transactions.list_groups(scope) == []
    end

    test "lists categories without a budget as em-dash", %{conn: conn, scope: scope} do
      {:ok, _g} = Transactions.create_group(scope, %{name: "OhneBudget"})

      {:ok, _view, html} = live(conn, ~p"/categories")

      # The placeholder em-dash should show in the Budget column
      assert html =~ "OhneBudget"
      assert html =~ "—"
    end

    test "delete confirm is standard for categories with no splits", %{conn: conn, scope: scope} do
      {:ok, _g} = Transactions.create_group(scope, %{name: "Plain"})

      {:ok, _view, html} = live(conn, ~p"/categories")

      # data-confirm attribute escapes quotes, so we assert against the
      # escape-free fragments of the message.
      assert html =~ "Kategorie „Plain"
      assert html =~ "verlieren ihre Kategorie"
      refute html =~ "in Aufteilung"
    end

    test "delete confirm warns about cascade when category is used in splits",
         %{conn: conn, scope: scope} do
      {:ok, food} = Transactions.create_group(scope, %{name: "Food"})
      {:ok, drug} = Transactions.create_group(scope, %{name: "Drug"})

      tx_attrs = %{
        booking_date: ~D[2026-01-15],
        amount: "-100.00",
        payee: "Supermarkt",
        purpose: "Einkauf",
        iban: "DE89370400440532013000"
      }

      {:ok, tx} = Transactions.create_transaction(scope, tx_attrs)

      {:ok, remainder} =
        Transactions.split_transaction(tx, %{"amount" => "70.00", "group_id" => food.id})

      {:ok, _} =
        Transactions.split_transaction(remainder, %{"amount" => "30.00", "group_id" => drug.id})

      {:ok, _view, html} = live(conn, ~p"/categories")

      # Food is referenced once → split-aware message
      assert html =~ "ist in 1 Teilbuchung einer Splitbuchung verwendet"
      assert html =~ "verlieren diese Teile ihre Kategorie"
    end
  end

  describe "Kategoriegruppen" do
    alias Finance.CategoryGroups

    test "creates a group and a nested group", %{conn: conn, scope: scope} do
      {:ok, view, _html} = live(conn, ~p"/categories")

      view |> element("#new-category-group") |> render_click()

      view
      |> form("#category-group-form form", %{"category_group" => %{"name" => "Privat"}})
      |> render_submit()

      [privat] = CategoryGroups.list(scope)
      assert has_element?(view, "#category-group-row-#{privat.id}", "Privat")

      view |> element("#new-category-group") |> render_click()

      view
      |> form("#category-group-form form", %{
        "category_group" => %{"name" => "Auto", "parent_id" => to_string(privat.id)}
      })
      |> render_submit()

      auto = Enum.find(CategoryGroups.list(scope), &(&1.name == "Auto"))
      assert auto.parent_id == privat.id
    end

    test "places a category into a group and shows it nested", %{conn: conn, scope: scope} do
      {:ok, privat} = CategoryGroups.create(scope, %{"name" => "Privat"})
      {:ok, view, _html} = live(conn, ~p"/categories")

      view |> element("button", "+ Kategorie") |> render_click()

      view
      |> form("#category-form form", %{
        "transaction_group" => %{
          "name" => "Kino",
          "category_group_id" => to_string(privat.id)
        }
      })
      |> render_submit()

      kino = Transactions.list_groups(scope) |> Enum.find(&(&1.name == "Kino"))
      assert kino.category_group_id == privat.id
      assert has_element?(view, "#group-row-#{kino.id}[data-depth='1']")
      assert has_element?(view, "#category-group-row-#{privat.id}[data-depth='0']")
    end

    test "shows the budget sum of a group", %{conn: conn, scope: scope} do
      {:ok, privat} = CategoryGroups.create(scope, %{"name" => "Privat"})

      for {name, limit} <- [{"Kino", "30"}, {"Essen", "70"}] do
        {:ok, _} =
          Transactions.create_group(scope, %{
            name: name,
            budget_amount: limit,
            category_group_id: privat.id
          })
      end

      {:ok, view, _html} = live(conn, ~p"/categories")
      assert has_element?(view, "#category-group-row-#{privat.id}", "100,00")
    end

    test "renames a group and deletes it, moving its content up", %{conn: conn, scope: scope} do
      {:ok, privat} = CategoryGroups.create(scope, %{"name" => "Privat"})

      {:ok, kino} =
        Transactions.create_group(scope, %{name: "Kino", category_group_id: privat.id})

      {:ok, view, _html} = live(conn, ~p"/categories")

      view |> element("#category-group-row-#{privat.id} button", "Bearbeiten") |> render_click()

      view
      |> form("#category-group-form form", %{"category_group" => %{"name" => "Freizeit"}})
      |> render_submit()

      assert has_element?(view, "#category-group-row-#{privat.id}", "Freizeit")

      view |> element("#category-group-row-#{privat.id} button", "Löschen") |> render_click()

      refute has_element?(view, "#category-group-row-#{privat.id}")
      assert has_element?(view, "#group-row-#{kino.id}[data-depth='0']")
    end
  end
end
