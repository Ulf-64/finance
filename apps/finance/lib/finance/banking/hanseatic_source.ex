defmodule Finance.Banking.HanseaticSource do
  @moduledoc """
  Swappable source for the Hanseatic Bank web login.

  Production uses `Finance.Banking.HanseaticClient`; tests swap in a
  deterministic stub so no network call and no real credentials are needed.
  """

  @doc "Returns the configured Hanseatic source module."
  def impl, do: Application.get_env(:finance, :hanseatic_source, Finance.Banking.HanseaticClient)
end
