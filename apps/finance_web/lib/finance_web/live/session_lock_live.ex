defmodule FinanceWeb.SessionLockLive do
  use FinanceWeb, :live_view

  @moduledoc """
  Lock screen for a locked session.

  The page never renders application data; it only asks for the password that
  `SessionLockController` verifies. The session key is set by the `SessionLock`
  browser hook after inactivity or a hidden tab.
  """

  @impl true
  def mount(_params, session, socket) do
    if session["session_locked"] do
      {:ok, socket}
    else
      {:ok, push_navigate(socket, to: session["session_locked_return_to"] || ~p"/dashboard")}
    end
  end

  # Notes of the background animation: horizontal position, start offset into
  # the loop, fall duration, size, tilt, sideways drift and the resting place
  # used when reduced motion is requested. Fixed values keep the render stable.
  @notes [
    {4, -2, 17, 0.9, -18, 6, 8},
    {13, -11, 22, 0.7, 24, -4, 62},
    {22, -6, 19, 1.05, 8, 9, 30},
    {31, -15, 24, 0.75, -30, -7, 84},
    {40, -3, 18, 0.85, 15, 5, 12},
    {49, -9, 21, 1.1, -10, -8, 50},
    {58, -13, 16, 0.8, 32, 6, 74},
    {67, -1, 23, 0.95, -22, -5, 22},
    {76, -7, 20, 0.7, 12, 8, 90},
    {85, -12, 18, 1.0, -26, -6, 40},
    {93, -5, 25, 0.8, 20, 4, 66},
    {9, -18, 26, 0.65, 35, 7, 46},
    {36, -20, 27, 0.6, -14, -9, 6},
    {63, -17, 28, 0.65, 28, 5, 56},
    {88, -22, 26, 0.6, -34, -4, 18}
  ]

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :notes, @notes)

    ~H"""
    <div class="bg-page relative flex min-h-screen items-center justify-center overflow-hidden p-4">
      <div id="money-rain" class="money-rain" aria-hidden="true">
        <svg class="hidden">
          <symbol id="banknote-100" viewBox="0 0 240 126">
            <rect width="240" height="126" rx="7" fill="#5f9e74" />
            <rect x="5" y="5" width="230" height="116" rx="4" fill="#8cc49a" />
            <path d="M150 121V62a28 28 0 0 1 56 0v59z" fill="#6aa97d" />
            <path d="M160 121V64a18 18 0 0 1 36 0v57z" fill="#b5dcbc" />
            <path d="M5 92q60-26 120 0t110 0v29H5z" fill="#74b085" opacity="0.7" />
            <circle
              cx="112"
              cy="58"
              r="24"
              fill="none"
              stroke="#3f7d55"
              stroke-width="2"
              stroke-dasharray="2 5"
            />
            <text
              x="112"
              y="68"
              text-anchor="middle"
              font-family="ui-sans-serif, system-ui, sans-serif"
              font-size="30"
              font-weight="700"
              fill="#2f6b45"
            >
              €
            </text>
            <text
              x="16"
              y="40"
              font-family="ui-sans-serif, system-ui, sans-serif"
              font-size="32"
              font-weight="800"
              fill="#2f6b45"
            >
              100
            </text>
            <text
              x="224"
              y="112"
              text-anchor="end"
              font-family="ui-sans-serif, system-ui, sans-serif"
              font-size="16"
              font-weight="800"
              fill="#2f6b45"
            >
              100
            </text>
            <text
              x="16"
              y="112"
              font-family="ui-sans-serif, system-ui, sans-serif"
              font-size="9"
              letter-spacing="2"
              fill="#2f6b45"
            >
              EURO
            </text>
          </symbol>
        </svg>
        <div
          :for={{x, delay, duration, scale, tilt, drift, rest} <- @notes}
          class="money-rain-note"
          style={"--x: #{x}%; --d: #{delay}s; --t: #{duration}s; --s: #{scale}; --r: #{tilt}deg; --drift: #{drift}vw; --rest: #{rest}%"}
        >
          <svg viewBox="0 0 240 126"><use href="#banknote-100" /></svg>
        </div>
      </div>

      <div class="relative z-10 w-full max-w-sm">
        <div class="text-center">
          <span class="mx-auto grid h-12 w-12 place-items-center rounded-2xl bg-[var(--accent)] text-[var(--accent-fg)]">
            <.icon name="hero-lock-closed" class="size-6" />
          </span>
          <h1 class="mt-4 text-xl font-semibold text-strong">Gesperrt</h1>
          <p class="mt-1 text-sm text-muted">
            Die Ansicht wurde automatisch gesperrt. Gib dein Passwort ein, um fortzufahren.
          </p>
        </div>

        <form
          id="session-unlock-form"
          method="post"
          action={~p"/users/session-unlock"}
          class="surface-card mt-6 space-y-3 p-6"
        >
          <input type="hidden" name="_csrf_token" value={Phoenix.Controller.get_csrf_token()} />

          <label for="session-unlock-password" class="block text-sm font-medium">Passwort</label>
          <input
            id="session-unlock-password"
            type="password"
            name="password"
            autocomplete="current-password"
            required
            phx-mounted={JS.focus(to: "#session-unlock-password")}
            class={input_class()}
          />

          <button
            type="submit"
            class="w-full inline-flex cursor-pointer items-center justify-center gap-1.5 rounded-full bg-[var(--accent)] px-4 py-2 text-[13px] font-medium text-[var(--accent-fg)] transition hover:bg-[var(--accent-hover)] active:scale-[0.98]"
          >
            Entsperren
          </button>
        </form>
      </div>
    </div>

    <Layouts.flash_group flash={@flash} />
    """
  end
end
