defmodule FinanceWeb.UserLive.Registration do
  use FinanceWeb, :live_view

  alias Finance.Accounts
  alias Finance.Accounts.User

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <div class="mx-auto max-w-sm">
        <div class="text-center">
          <.header>
            Konto erstellen
            <:subtitle>
              Bereits registriert?
              <.link navigate={~p"/users/log-in"} class="font-semibold text-brand hover:underline">
                Anmelden
              </.link>
            </:subtitle>
          </.header>
        </div>

        <.form
          for={@form}
          id="registration_form"
          action={~p"/users/log-in"}
          phx-submit="save"
          phx-change="validate"
          phx-trigger-action={@trigger_submit}
        >
          <.input
            field={@form[:email]}
            type="email"
            label="E-Mail"
            autocomplete="username"
            spellcheck="false"
            required
            phx-mounted={JS.focus()}
          />

          <.input
            field={@form[:password]}
            type="password"
            label="Passwort"
            autocomplete="new-password"
            required
          />

          <.button
            phx-disable-with="Konto wird erstellt …"
            class="w-full inline-flex cursor-pointer items-center justify-center gap-1.5 rounded-full bg-[var(--accent)] px-4 py-2 text-[13px] font-medium text-[var(--accent-fg)] transition hover:bg-[var(--accent-hover)] active:scale-[0.98]"
          >
            Konto erstellen
          </.button>
        </.form>
      </div>
    </Layouts.app>
    """
  end

  @impl true
  def mount(_params, _session, %{assigns: %{current_scope: %{user: user}}} = socket)
      when not is_nil(user) do
    {:ok, redirect(socket, to: FinanceWeb.UserAuth.signed_in_path(socket))}
  end

  def mount(_params, _session, socket) do
    if Accounts.registration_open?() do
      mount_form(socket)
    else
      {:ok, registration_closed(socket)}
    end
  end

  defp mount_form(socket) do
    changeset = Accounts.change_user_registration(%User{})

    {:ok,
     socket
     |> assign(trigger_submit: false)
     |> assign_form(changeset), temporary_assigns: [form: nil]}
  end

  @impl true
  def handle_event("save", %{"user" => user_params}, socket) do
    if Accounts.registration_open?() do
      save(socket, user_params)
    else
      {:noreply, registration_closed(socket)}
    end
  end

  def handle_event("validate", %{"user" => user_params}, socket) do
    changeset = Accounts.change_user_registration(%User{}, user_params)
    {:noreply, assign_form(socket, Map.put(changeset, :action, :validate))}
  end

  defp save(socket, user_params) do
    case Accounts.register_user_with_password(user_params) do
      {:ok, _user} ->
        # The account is active immediately. Trigger a normal form POST to the
        # session controller so the just-set email/password log the user in.
        changeset = Accounts.change_user_registration(%User{}, user_params)

        {:noreply,
         socket
         |> assign(trigger_submit: true)
         |> assign_form(changeset)}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign_form(socket, Map.put(changeset, :action, :insert))}
    end
  end

  defp registration_closed(socket) do
    socket
    |> put_flash(:error, "Die Registrierung ist geschlossen.")
    |> redirect(to: ~p"/users/log-in")
  end

  defp assign_form(socket, %Ecto.Changeset{} = changeset) do
    form = to_form(changeset, as: "user")
    assign(socket, form: form)
  end
end
