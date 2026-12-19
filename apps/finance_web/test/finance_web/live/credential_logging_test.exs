defmodule FinanceWeb.CredentialLoggingTest do
  # Changes the global log level, so it must not run concurrently.
  use FinanceWeb.ConnCase, async: false

  import ExUnit.CaptureLog
  import Phoenix.LiveViewTest

  setup :register_and_log_in_user

  setup do
    previous = Logger.level()
    Logger.configure(level: :debug)
    on_exit(fn -> Logger.configure(level: previous) end)
  end

  # LiveView logs every event with its parameters at debug level; broker
  # credentials must show up masked, never in clear text.
  test "trade republic phone number, PIN and code are filtered", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/depots")
    view |> element("#trade-republic-sync-button") |> render_click()

    log =
      capture_log([level: :debug], fn ->
        view
        |> element("#trade-republic-form")
        |> render_submit(%{"phone" => "+491709876543", "pin" => "4711"})

        view
        |> element("#trade-republic-approval-form")
        |> render_submit(%{"code" => "135790"})
      end)

    assert log =~ "[FILTERED]"
    refute log =~ "+491709876543"
    refute log =~ "4711"
    refute log =~ "135790"
  end

  test "comdirect Zugangsnummer, PIN and TAN are filtered", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/depots")
    view |> element("#comdirect-sync-button") |> render_click()

    log =
      capture_log([level: :debug], fn ->
        view
        |> element("#comdirect-form")
        |> render_submit(%{"zugangsnummer" => "87654321", "pin" => "8642"})

        view |> element("#comdirect-tan-form") |> render_submit(%{"tan" => "975310"})
      end)

    assert log =~ "[FILTERED]"
    refute log =~ "87654321"
    refute log =~ "8642"
    refute log =~ "975310"
  end
end
