defmodule FinanceWeb.UserLive.Login do
  use FinanceWeb, :live_view

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <div class="mx-auto max-w-sm space-y-4">
        <div class="text-center">
          <.header>
            <p>Anmelden</p>
            <:subtitle>
              <%= cond do %>
                <% @current_scope -> %>
                  Du musst dich erneut anmelden, um sicherheitsrelevante Aktionen durchzuführen.
                <% @demo_mode? -> %>
                  Die Zugangsdaten der Demo sind schon eingetragen.
                <% true -> %>
                  Noch kein Konto? <.link
                    navigate={~p"/users/register"}
                    class="font-semibold text-brand hover:underline"
                    phx-no-format
                  >Registrieren</.link>.
              <% end %>
            </:subtitle>
          </.header>
        </div>

        <div
          :if={@demo_mode? && !@current_scope}
          id="demo-login"
          class="rounded-xl bg-[var(--accent-soft)] px-4 py-3 text-[13px] text-strong"
        >
          <p class="font-semibold">Demo-Zugang</p>
          <p class="mt-1 font-mono text-[12px]">
            {Finance.Demo.default_email()}<br />{Finance.Demo.default_password()}
          </p>
        </div>

        <.form
          :let={f}
          for={@form}
          id="login_form_password"
          action={~p"/users/log-in"}
          phx-submit="submit_password"
          phx-trigger-action={@trigger_submit}
        >
          <.input
            readonly={!!@current_scope}
            field={f[:email]}
            type="email"
            label="E-Mail"
            autocomplete="username"
            spellcheck="false"
            required
          />
          <.input
            field={@form[:password]}
            value={if(@demo_mode? && !@current_scope, do: Finance.Demo.default_password())}
            type="password"
            label="Passwort"
            autocomplete="current-password"
            spellcheck="false"
          />
          <.button
            class="w-full inline-flex cursor-pointer items-center justify-center gap-1.5 rounded-full bg-[var(--accent)] px-4 py-2 text-[13px] font-medium text-[var(--accent-fg)] transition hover:bg-[var(--accent-hover)] active:scale-[0.98]"
            name={@form[:remember_me].name}
            value="true"
          >
            Anmelden und angemeldet bleiben <span aria-hidden="true">→</span>
          </.button>
          <.button class="mt-2 w-full inline-flex cursor-pointer items-center justify-center rounded-full bg-[var(--bg-soft)] px-4 py-2 text-[13px] font-medium text-strong transition hover:bg-[var(--border-strong)] active:scale-[0.98]">
            Nur dieses Mal anmelden
          </.button>
        </.form>
      </div>
    </Layouts.app>
    """
  end

  @impl true
  def mount(_params, _session, socket) do
    email =
      Phoenix.Flash.get(socket.assigns.flash, :email) ||
        get_in(socket.assigns, [:current_scope, Access.key(:user), Access.key(:email)]) ||
        if(socket.assigns.demo_mode?, do: Finance.Demo.default_email())

    form = to_form(%{"email" => email}, as: "user")

    {:ok, assign(socket, form: form, trigger_submit: false)}
  end

  @impl true
  def handle_event("submit_password", _params, socket) do
    {:noreply, assign(socket, :trigger_submit, true)}
  end
end
