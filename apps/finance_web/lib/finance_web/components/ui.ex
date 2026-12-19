defmodule FinanceWeb.UI do
  @moduledoc """
  Hand-rolled Tailwind UI primitives for the marketing shell, landing page,
  and any future surface that wants the brand design system.

  Lives alongside `FinanceWeb.CoreComponents` (which is daisyUI-based and
  drives the in-app screens). New marketing/brand UI should compose from
  here; existing in-app screens keep using `CoreComponents`.
  """
  use Phoenix.Component

  attr :variant, :string, default: "primary", values: ~w(primary secondary ghost)
  attr :size, :string, default: "md", values: ~w(sm md lg)
  attr :class, :string, default: nil
  attr :rest, :global, include: ~w(href navigate patch method download disabled type)
  slot :inner_block, required: true

  def ui_button(%{rest: rest} = assigns) do
    base =
      "inline-flex items-center justify-center gap-2 font-medium rounded-full " <>
        "transition-all duration-150 ease-out " <>
        "focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-offset-2 " <>
        "focus-visible:ring-[var(--accent-ring)] focus-visible:ring-offset-[var(--bg-base)] " <>
        "disabled:opacity-50 disabled:cursor-not-allowed"

    variant =
      case assigns.variant do
        "primary" ->
          "bg-[var(--accent)] text-[var(--accent-fg)] hover:bg-[var(--accent-hover)] active:scale-[0.98]"

        "secondary" ->
          "bg-[var(--bg-soft)] text-[var(--text-strong)] hover:bg-[var(--border-strong)] active:scale-[0.98]"

        "ghost" ->
          "text-[var(--text-default)] hover:text-[var(--text-strong)] hover:bg-[var(--bg-soft)]"
      end

    size =
      case assigns.size do
        "sm" -> "h-9 px-3.5 text-sm"
        "md" -> "h-11 px-5 text-sm"
        "lg" -> "h-12 px-6 text-base"
      end

    assigns = assign(assigns, :final_class, [base, variant, size, assigns.class])

    if rest[:href] || rest[:navigate] || rest[:patch] do
      ~H"""
      <.link class={@final_class} {@rest}>
        {render_slot(@inner_block)}
      </.link>
      """
    else
      ~H"""
      <button class={@final_class} {@rest}>
        {render_slot(@inner_block)}
      </button>
      """
    end
  end

  attr :class, :string, default: nil
  attr :as, :string, default: "div"
  attr :rest, :global
  slot :inner_block, required: true

  def ui_card(assigns) do
    ~H"""
    <div
      class={[
        "surface-card p-6 sm:p-8 transition duration-150 hover:-translate-y-0.5",
        @class
      ]}
      {@rest}
    >
      {render_slot(@inner_block)}
    </div>
    """
  end

  attr :class, :string, default: nil
  attr :tone, :string, default: "accent", values: ~w(accent neutral)
  slot :inner_block, required: true

  def ui_badge(assigns) do
    tone =
      case assigns.tone do
        "accent" ->
          "bg-[var(--accent-soft)] text-[var(--accent)] ring-1 ring-inset ring-[var(--accent)]/20"

        "neutral" ->
          "bg-[var(--bg-soft)] text-[var(--text-muted)] ring-1 ring-inset ring-[var(--border-faint)]"
      end

    assigns = assign(assigns, :tone_class, tone)

    ~H"""
    <span class={[
      "inline-flex items-center gap-1.5 rounded-full px-2.5 py-1 text-xs font-medium",
      @tone_class,
      @class
    ]}>
      {render_slot(@inner_block)}
    </span>
    """
  end

  slot :inner_block, required: true
  attr :class, :string, default: nil

  def ui_eyebrow(assigns) do
    ~H"""
    <p class={[
      "text-xs font-semibold uppercase tracking-[0.18em] text-[var(--accent)]",
      @class
    ]}>
      {render_slot(@inner_block)}
    </p>
    """
  end

  attr :class, :string, default: nil
  attr :id, :string, default: nil
  slot :inner_block, required: true

  def ui_section(assigns) do
    ~H"""
    <section id={@id} class={["py-20 sm:py-24 lg:py-32", @class]}>
      <div class="mx-auto max-w-6xl px-6 lg:px-8">
        {render_slot(@inner_block)}
      </div>
    </section>
    """
  end

  attr :value, :string, required: true
  attr :label, :string, required: true

  def ui_stat(assigns) do
    ~H"""
    <div class="flex flex-col gap-1">
      <dt class="text-sm text-[var(--text-muted)]">{@label}</dt>
      <dd class="text-3xl font-bold tracking-tight text-strong sm:text-4xl">{@value}</dd>
    </div>
    """
  end
end
