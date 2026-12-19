defmodule FinanceWeb.LogLive do
  @moduledoc """
  Interna: shows the end of the application log file.

  The log contains entries of every user, so the page is limited to
  maintenance admins (see the router).
  """
  use FinanceWeb, :live_view

  # Only the end of the file is loaded; the file itself rotates at 10 MB.
  @tail_bytes 512 * 1024

  @impl true
  def mount(_params, _session, socket) do
    {:ok, load_log(socket)}
  end

  @impl true
  def handle_event("reload", _params, socket) do
    {:noreply, load_log(socket)}
  end

  defp load_log(socket) do
    path = Application.get_env(:finance, :log_file)

    socket
    |> assign(:log_path, path)
    |> assign(:log, read_tail(path))
  end

  defp read_tail(nil), do: {:error, "Es ist keine Log-Datei konfiguriert."}

  defp read_tail(path) do
    with {:ok, %File.Stat{size: size}} <- File.stat(path),
         {:ok, io} <- File.open(path, [:read, :binary]) do
      offset = max(size - @tail_bytes, 0)

      data =
        case :file.pread(io, offset, @tail_bytes) do
          {:ok, data} -> data
          :eof -> ""
        end

      File.close(io)
      {:ok, drop_partial_line(data, offset > 0), offset > 0}
    else
      {:error, reason} ->
        {:error, "Log-Datei kann nicht gelesen werden: #{:file.format_error(reason)}"}
    end
  end

  # When reading from the middle of the file the first line is cut off.
  defp drop_partial_line(data, false), do: data

  defp drop_partial_line(data, true) do
    case String.split(data, "\n", parts: 2) do
      [_partial, rest] -> rest
      [_only] -> data
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_view={__MODULE__} wide>
      <.header>
        Interna · Log
        <:subtitle>
          <code :if={@log_path} class="text-xs break-all">{@log_path}</code>
        </:subtitle>
        <:actions>
          <.ui_button id="log-reload" variant="secondary" size="sm" phx-click="reload">
            <.icon name="hero-arrow-path" class="size-4" /> Neu laden
          </.ui_button>
        </:actions>
      </.header>

      <%= case @log do %>
        <% {:ok, text, truncated?} -> %>
          <p :if={truncated?} id="log-truncated" class="text-xs text-muted">
            Angezeigt werden die letzten 512 KB der Datei.
          </p>
          <pre
            id="log-content"
            phx-hook="ScrollToBottom"
            class={[
              "h-[70vh] overflow-auto rounded-xl border border-faint p-4",
              "bg-[var(--bg-soft)] font-mono text-xs leading-relaxed text-strong",
              "whitespace-pre-wrap break-all"
            ]}
          >{if text == "", do: "Die Log-Datei ist leer.", else: text}</pre>
        <% {:error, message} -> %>
          <p id="log-error" class="rounded-xl border border-faint p-4 text-sm text-muted">
            {message}
          </p>
      <% end %>
    </Layouts.app>
    """
  end
end
