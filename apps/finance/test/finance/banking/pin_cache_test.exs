defmodule Finance.Banking.PinCacheTest do
  use ExUnit.Case, async: false

  alias Finance.Banking.PinCache

  setup do
    key = {:pin_cache_test, System.unique_integer([:positive])}
    on_exit(fn -> PinCache.delete(key) end)
    %{key: key}
  end

  test "returns a cached PIN until it is deleted", %{key: key} do
    assert PinCache.fetch(key) == nil

    PinCache.put(key, "4711")
    assert PinCache.fetch(key) == "4711"
    assert PinCache.cached?(key)

    PinCache.delete(key)
    refute PinCache.cached?(key)
  end

  test "an expired PIN is gone", %{key: key} do
    PinCache.put(key, "4711", 0)
    assert PinCache.fetch(key) == nil
  end

  test "the PIN does not appear in the process state", %{key: key} do
    PinCache.put(key, "4711")
    refute inspect(:sys.get_state(PinCache)) =~ "4711"
  end
end
