defmodule Finance.Notifier.MultiTest do
  # Not async: these tests mutate globally configured application env.
  use ExUnit.Case, async: false

  alias Finance.Notifier.Multi

  setup do
    on_exit(fn -> Application.delete_env(:finance, :notifiers) end)
  end

  test "delivers to every configured notifier" do
    Application.put_env(:finance, :notifiers, [__MODULE__.First, __MODULE__.Second])

    assert Multi.send_message("hallo") == :ok

    assert_received {:sent, __MODULE__.First, "hallo"}
    assert_received {:sent, __MODULE__.Second, "hallo"}
  end

  test "a raising notifier does not silence the others" do
    Application.put_env(:finance, :notifiers, [__MODULE__.Boom, __MODULE__.First])

    assert Multi.send_message("hallo") == :ok
    assert_received {:sent, __MODULE__.First, "hallo"}
  end

  defmodule First do
    @moduledoc false
    @behaviour Finance.Notifier

    @impl true
    def send_message(text) do
      send(self(), {:sent, __MODULE__, text})
      :ok
    end
  end

  defmodule Second do
    @moduledoc false
    @behaviour Finance.Notifier

    @impl true
    def send_message(text) do
      send(self(), {:sent, __MODULE__, text})
      :ok
    end
  end

  defmodule Boom do
    @moduledoc false
    @behaviour Finance.Notifier

    @impl true
    def send_message(_text), do: raise("boom")
  end
end
