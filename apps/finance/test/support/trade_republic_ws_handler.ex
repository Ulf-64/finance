defmodule Finance.Depots.TradeRepublicWsHandler do
  @moduledoc """
  Cowboy WebSocket handler that mimics the Trade Republic subscription
  protocol for `Finance.Depots.TradeRepublicSocket` tests.

  Like the real server it silently ignores a `sub` that reuses an id which is
  still subscribed, and answers every new subscription with `<id> A <json>`
  echoing the requested type. The type `"silent"` is never answered, to
  exercise subscription timeouts.
  """

  @behaviour :cowboy_websocket

  @impl true
  def init(req, state), do: {:cowboy_websocket, req, state}

  @impl true
  def websocket_init(_state), do: {[], %{active: MapSet.new()}}

  @impl true
  def websocket_handle({:text, "connect " <> _}, state), do: {[{:text, "connected"}], state}

  def websocket_handle({:text, "unsub " <> id}, state),
    do: {[], %{state | active: MapSet.delete(state.active, id)}}

  def websocket_handle({:text, "sub " <> rest}, state) do
    [id, json] = String.split(rest, " ", parts: 2)

    %{"type" => type} = Jason.decode!(json)

    if MapSet.member?(state.active, id) or type == "silent" do
      {[], state}
    else
      answer = Jason.encode!(%{"type" => type})
      {[{:text, "#{id} A #{answer}"}], %{state | active: MapSet.put(state.active, id)}}
    end
  end

  def websocket_handle(_frame, state), do: {[], state}

  @impl true
  def websocket_info(_message, state), do: {[], state}
end
