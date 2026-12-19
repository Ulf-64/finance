# Tests never reach a bank: requests without an explicit transport fail.
Application.put_env(:fints, :transport, FinTS.DisabledTransport)

ExUnit.start()
