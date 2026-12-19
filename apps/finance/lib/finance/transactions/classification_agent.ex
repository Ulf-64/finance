defmodule Finance.Transactions.ClassificationAgent do
  @moduledoc """
  Jido agent that runs `Finance.Transactions.Actions.ClassifyPending`
  in the background when triggered via the `classify_pending` signal.
  """

  use Jido.Agent,
    name: "classification",
    schema: [],
    signal_routes: [
      {"classify_pending", Finance.Transactions.Actions.ClassifyPending}
    ]

  @id "classification"

  def id, do: @id
end
