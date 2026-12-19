defmodule FinanceWeb.ErrorTrackerFilter do
  @moduledoc """
  Masks credentials in the context ErrorTracker stores with every error.

  Request and LiveView params can carry passwords, PINs and TANs. They are
  filtered with the same `:filter_parameters` list Phoenix uses for its logs.
  """
  @behaviour ErrorTracker.Filter

  @param_keys ~w(request.params live_view.params live_view.event_params)

  @impl true
  def sanitize(context) do
    Enum.reduce(@param_keys, context, fn key, acc ->
      case acc do
        %{^key => params} when is_map(params) ->
          Map.put(acc, key, Phoenix.Logger.filter_values(params))

        _ ->
          acc
      end
    end)
  end
end
