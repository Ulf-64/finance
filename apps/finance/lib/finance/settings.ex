defmodule Finance.Settings do
  @moduledoc """
  Reads and writes the per-user settings from `Finance.UserSetting`.

  Reads never write: a user without a saved row gets a struct with the column
  defaults, so a plain page request cannot fail on settings bookkeeping.
  """

  alias Finance.Accounts.Scope
  alias Finance.Repo
  alias Finance.UserSetting

  @doc "The saved settings of the scope's user, or the defaults."
  @spec get_settings(Scope.t()) :: UserSetting.t()
  def get_settings(%Scope{user: %{id: user_id}}), do: get_settings_for_user_id(user_id)

  @doc "The saved settings of a user, or the defaults. `nil` yields the defaults."
  @spec get_settings_for_user(Finance.Accounts.User.t() | nil) :: UserSetting.t()
  def get_settings_for_user(%{id: user_id}), do: get_settings_for_user_id(user_id)
  def get_settings_for_user(nil), do: %UserSetting{}

  defp get_settings_for_user_id(user_id) do
    Repo.get_by(UserSetting, user_id: user_id) || default_settings(user_id)
  end

  # The environment variable stays the default for users who never saved the
  # settings page, so existing deployments keep their configured timeout.
  defp default_settings(user_id) do
    minutes = Application.get_env(:finance_web, :session_lock_timeout_minutes, 15)

    %UserSetting{user_id: user_id, lock_after_minutes: minutes}
  end

  @spec change_settings(UserSetting.t(), map()) :: Ecto.Changeset.t()
  def change_settings(%UserSetting{} = setting, attrs \\ %{}),
    do: UserSetting.changeset(setting, attrs)

  @spec update_settings(Scope.t(), map()) ::
          {:ok, UserSetting.t()} | {:error, Ecto.Changeset.t()}
  def update_settings(%Scope{} = scope, attrs) do
    case get_settings_for_user_id(scope.user.id) do
      %UserSetting{id: nil} = setting ->
        setting
        |> UserSetting.changeset(attrs)
        |> Repo.insert()

      setting ->
        setting
        |> UserSetting.changeset(attrs)
        |> Repo.update()
    end
  end
end
