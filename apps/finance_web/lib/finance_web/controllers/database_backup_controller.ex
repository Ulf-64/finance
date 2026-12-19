defmodule FinanceWeb.DatabaseBackupController do
  use FinanceWeb, :controller

  alias Finance.Database

  def download(conn, %{"name" => name}) do
    case Database.backup_path(name) do
      {:ok, path} ->
        send_download(conn, {:file, path}, filename: name)

      :error ->
        conn
        |> put_status(:not_found)
        |> text("Sicherung nicht gefunden.")
    end
  end
end
