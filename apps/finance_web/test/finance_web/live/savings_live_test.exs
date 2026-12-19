defmodule FinanceWeb.SavingsLiveTest do
  use FinanceWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  setup :register_and_log_in_user

  alias Finance.Savings

  describe "Index" do
    test "renders header and empty state", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/savings")
      assert html =~ "Sparziele"
      assert html =~ "Noch keine Sparziele angelegt"
    end

    test "lists existing goals with progress", %{conn: conn, scope: scope} do
      {:ok, _} =
        Savings.create_goal(scope, %{
          name: "Notgroschen",
          target_amount: "5000.00",
          current_amount: "1250.00"
        })

      {:ok, _view, html} = live(conn, ~p"/savings")

      assert html =~ "Notgroschen"
      assert html =~ "1.250,00 €"
      assert html =~ "5.000,00 €"
      # 1250 / 5000 = 25 %
      assert html =~ "25 %"
    end

    test "creates a new goal", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/savings")

      view |> element("button", "+ Sparziel") |> render_click()

      view
      |> form("#savings-form form", %{
        "savings_goal" => %{
          "name" => "Urlaubskasse",
          "target_amount" => "1500"
        }
      })
      |> render_submit()

      assert render(view) =~ "Urlaubskasse"
    end

    test "edits an existing goal", %{conn: conn, scope: scope} do
      {:ok, goal} = Savings.create_goal(scope, %{name: "Alt", target_amount: "100"})

      {:ok, view, _html} = live(conn, ~p"/savings")

      view |> element("#savings-goal-#{goal.id} button", "Bearbeiten") |> render_click()

      view
      |> form("#savings-form form", %{
        "savings_goal" => %{"name" => "Neu", "target_amount" => "200"}
      })
      |> render_submit()

      assert render(view) =~ "Neu"
      assert render(view) =~ "200,00"
    end

    test "deletes a goal", %{conn: conn, scope: scope} do
      {:ok, goal} = Savings.create_goal(scope, %{name: "Weg", target_amount: "100"})

      {:ok, view, _html} = live(conn, ~p"/savings")
      assert render(view) =~ "Weg"

      view |> element("#savings-goal-#{goal.id} button", "Löschen") |> render_click()
      refute render(view) =~ "Weg"
    end

    test "shows validation errors inline", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/savings")

      view |> element("button", "+ Sparziel") |> render_click()

      view
      |> form("#savings-form form", %{
        "savings_goal" => %{"name" => "", "target_amount" => "-1"}
      })
      |> render_submit()

      assert render(view) =~ "can&#39;t be blank"
    end

    test "validate event surfaces errors without saving", %{conn: conn, scope: scope} do
      {:ok, view, _html} = live(conn, ~p"/savings")

      view |> element("button", "+ Sparziel") |> render_click()

      view
      |> form("#savings-form form", %{
        "savings_goal" => %{"name" => "", "target_amount" => "100"}
      })
      |> render_change()

      assert render(view) =~ "can&#39;t be blank"
      assert Savings.list_goals(scope) == []
    end

    test "rejects target_amount of zero or below", %{conn: conn, scope: scope} do
      {:ok, view, _html} = live(conn, ~p"/savings")

      view |> element("button", "+ Sparziel") |> render_click()

      view
      |> form("#savings-form form", %{
        "savings_goal" => %{"name" => "Bad", "target_amount" => "0"}
      })
      |> render_submit()

      assert render(view) =~ "must be greater than 0"
      assert Savings.list_goals(scope) == []
    end

    test "rejects negative current_amount", %{conn: conn, scope: scope} do
      {:ok, view, _html} = live(conn, ~p"/savings")

      view |> element("button", "+ Sparziel") |> render_click()

      view
      |> form("#savings-form form", %{
        "savings_goal" => %{
          "name" => "Negativ",
          "target_amount" => "100",
          "current_amount" => "-1"
        }
      })
      |> render_submit()

      assert render(view) =~ "must be greater than or equal to 0"
      assert Savings.list_goals(scope) == []
    end

    test "persists optional target_date and description", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/savings")

      view |> element("button", "+ Sparziel") |> render_click()

      view
      |> form("#savings-form form", %{
        "savings_goal" => %{
          "name" => "Mallorca 2027",
          "target_amount" => "2000",
          "target_date" => "2027-06-01",
          "description" => "Familienurlaub"
        }
      })
      |> render_submit()

      html = render(view)
      assert html =~ "Mallorca 2027"
      assert html =~ "Familienurlaub"
      assert html =~ "01.06.2027"
    end

    test "rejects duplicate goal name", %{conn: conn, scope: scope} do
      {:ok, _} = Savings.create_goal(scope, %{name: "Notgroschen", target_amount: "5000"})

      {:ok, view, _html} = live(conn, ~p"/savings")

      view |> element("button", "+ Sparziel") |> render_click()

      view
      |> form("#savings-form form", %{
        "savings_goal" => %{"name" => "Notgroschen", "target_amount" => "1000"}
      })
      |> render_submit()

      assert render(view) =~ "has already been taken"
      assert length(Savings.list_goals(scope)) == 1
    end
  end
end
