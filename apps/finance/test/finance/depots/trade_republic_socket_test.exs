defmodule Finance.Depots.TradeRepublicSocketTest do
  use ExUnit.Case, async: true

  alias Finance.Depots.TradeRepublicSocket

  setup do
    ref = make_ref()
    dispatch = :cowboy_router.compile([{:_, [{"/", Finance.Depots.TradeRepublicWsHandler, []}]}])

    {:ok, _pid} =
      :cowboy.start_clear(ref, [port: 0], %{env: %{dispatch: dispatch}})

    on_exit(fn -> :cowboy.stop_listener(ref) end)

    %{url: "ws://localhost:#{:ranch.get_port(ref)}/"}
  end

  test "consecutive subscriptions on the same socket are all answered", %{url: url} do
    {:ok, socket} = TradeRepublicSocket.connect(url)

    # The server ignores a reused id, so every subscription needs its own.
    assert {:ok, [%{"type" => "cash"}], socket} =
             TradeRepublicSocket.subscribe(socket, [%{"type" => "cash"}], 2_000)

    assert {:ok, [%{"type" => "compactPortfolio"}], socket} =
             TradeRepublicSocket.subscribe(socket, [%{"type" => "compactPortfolio"}], 2_000)

    TradeRepublicSocket.close(socket)
  end

  test "a timed out subscription still returns a usable socket", %{url: url} do
    {:ok, socket} = TradeRepublicSocket.connect(url)

    assert {:ok, [_], socket} =
             TradeRepublicSocket.subscribe(socket, [%{"type" => "cash"}], 2_000)

    # The stub server answers nothing for an unknown type, like the real one.
    assert {:error, {:trade_republic, :subscription_timeout, ["silent"]}, socket} =
             TradeRepublicSocket.subscribe(socket, [%{"type" => "silent"}], 200)

    assert {:ok, [%{"type" => "compactPortfolio"}], socket} =
             TradeRepublicSocket.subscribe(socket, [%{"type" => "compactPortfolio"}], 2_000)

    TradeRepublicSocket.close(socket)
  end
end
