defmodule FinanceWeb.ErrorTrackerFilterTest do
  use ExUnit.Case, async: true

  alias FinanceWeb.ErrorTrackerFilter

  test "masks credentials in request and LiveView params" do
    context = %{
      "request.params" => %{"user" => %{"email" => "a@b.de", "password" => "secret"}},
      "live_view.event_params" => %{"pin" => "1234", "amount" => "10"},
      "live_view.view" => "FinanceWeb.SomeLive"
    }

    sanitized = ErrorTrackerFilter.sanitize(context)

    assert sanitized["request.params"]["user"]["password"] == "[FILTERED]"
    assert sanitized["request.params"]["user"]["email"] == "a@b.de"
    assert sanitized["live_view.event_params"]["pin"] == "[FILTERED]"
    assert sanitized["live_view.event_params"]["amount"] == "10"
    assert sanitized["live_view.view"] == "FinanceWeb.SomeLive"
  end

  test "leaves contexts without params untouched" do
    assert ErrorTrackerFilter.sanitize(%{"request.params" => nil}) == %{"request.params" => nil}
  end
end
