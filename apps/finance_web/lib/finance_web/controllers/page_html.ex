defmodule FinanceWeb.PageHTML do
  @moduledoc """
  This module contains pages rendered by PageController.

  See the `page_html` directory for all templates available.
  """
  use FinanceWeb, :html

  embed_templates "page_html/*"

  attr :id, :string, required: true
  attr :eyebrow, :string, required: true
  attr :title, :string, required: true
  attr :intro, :string, required: true
  slot :inner_block, required: true

  # One themed block of feature cards on the landing page.
  def feature_group(assigns) do
    ~H"""
    <div id={@id} class="scroll-mt-24 pt-20 first:pt-0">
      <div class="max-w-2xl">
        <.ui_eyebrow>{@eyebrow}</.ui_eyebrow>
        <h3 class="mt-3 text-balance text-2xl font-bold tracking-tight text-strong sm:text-3xl">
          {@title}
        </h3>
        <p class="mt-3 text-pretty text-muted">{@intro}</p>
      </div>
      <div class="mt-10 grid gap-6 sm:grid-cols-2 lg:grid-cols-3">
        {render_slot(@inner_block)}
      </div>
    </div>
    """
  end

  attr :icon, :string, required: true
  attr :title, :string, required: true
  slot :inner_block, required: true

  def feature_card(assigns) do
    ~H"""
    <.ui_card>
      <div class="grid h-11 w-11 place-items-center rounded-xl bg-[var(--accent-soft)] text-[var(--accent)]">
        <.icon name={@icon} class="size-5" />
      </div>
      <h4 class="mt-5 text-base font-semibold text-strong">{@title}</h4>
      <p class="mt-2 text-sm leading-6 text-muted">{render_slot(@inner_block)}</p>
    </.ui_card>
    """
  end
end
