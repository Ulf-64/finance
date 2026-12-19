defmodule FinTS.DisabledTransport do
  @moduledoc """
  Default FinTS transport in tests. It never opens a connection, so a test
  that forgets to stub the transport cannot reach a real bank.
  """

  @behaviour FinTS.Transport

  @impl true
  def post(_url, _body, _opts), do: {:error, :network_disabled_in_tests}
end
