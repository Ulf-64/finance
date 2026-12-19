defmodule Finance.SettingsTest do
  use Finance.DataCase, async: false

  alias Finance.Settings
  alias Finance.UserSetting

  test "returns the defaults without a saved row", %{scope: scope} do
    settings = Settings.get_settings(scope)

    assert settings.id == nil
    assert settings.auto_refresh_accounts
    assert settings.lock_on_inactivity
    assert settings.lock_after_minutes == 15
    assert settings.lock_on_hidden
    assert settings.save_in_outbox
    refute settings.send_with_double_click
  end

  test "creates the row on the first save", %{scope: scope} do
    assert {:ok, settings} =
             Settings.update_settings(scope, %{"auto_refresh_accounts" => "false"})

    assert settings.id
    refute settings.auto_refresh_accounts
    refute Settings.get_settings(scope).auto_refresh_accounts
  end

  test "updates an existing row", %{scope: scope} do
    {:ok, _} = Settings.update_settings(scope, %{"lock_after_minutes" => "30"})

    assert {:ok, settings} =
             Settings.update_settings(scope, %{"lock_after_minutes" => "45"})

    assert settings.lock_after_minutes == 45
    assert Repo.aggregate(UserSetting, :count) == 1
  end

  test "rejects a non-positive timeout", %{scope: scope} do
    assert {:error, changeset} =
             Settings.update_settings(scope, %{"lock_after_minutes" => "0"})

    refute changeset.valid?
    assert %{lock_after_minutes: ["must be greater than 0"]} = errors_on(changeset)
  end
end
