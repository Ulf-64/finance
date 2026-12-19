defmodule Finance.Jido do
  @moduledoc """
  Jido supervisor for this application.
  Spawned agents (e.g. `Finance.Transactions.ClassificationAgent`) live under here.
  """
  use Jido, otp_app: :finance
end
