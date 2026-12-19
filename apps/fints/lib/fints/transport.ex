defmodule FinTS.Transport do
  @moduledoc """
  HTTP transport for FinTS messages.

  The PIN/TAN endpoint expects the raw FinTS message Base64-encoded in the
  request body and answers with a Base64-encoded message. The transport never
  logs the body: it contains the masked PIN in `HNSHA`.
  """

  @type result :: {:ok, binary()} | {:error, term()}

  @callback post(url :: String.t(), body :: binary(), opts :: keyword()) :: result()

  @doc "Returns the configured transport (a stub in tests)."
  @spec impl() :: module() | function()
  def impl, do: Application.get_env(:fints, :transport, FinTS.Transport.Req)

  @doc "Sends one encoded FinTS message and returns the decoded response."
  @spec post(module() | function(), String.t(), binary(), keyword()) :: result()
  def post(transport, url, body, opts \\ [])

  def post(transport, url, body, opts) when is_function(transport, 3) do
    transport.(url, body, opts)
  end

  def post(transport, url, body, opts) when is_atom(transport) do
    transport.post(url, body, opts)
  end
end

defmodule FinTS.Transport.Req do
  @moduledoc "FinTS transport on top of Req."

  @behaviour FinTS.Transport

  @default_timeout 30_000

  # Intermediates some banks fail to send along with their certificate.
  # Browsers fetch a missing intermediate themselves (AIA), Erlang's :ssl does
  # not and aborts with "Unknown CA". Adding them to the trust store lets the
  # chain validate anyway; hostname and expiry checks still apply.
  #
  #   * GlobalSign GCC R46 OV TLS CA 2025 (issued by GlobalSign Root R46,
  #     valid until 2029-06-23) — fints.comdirect.de serves only its leaf
  #     certificate since the renewal on 2026-11-25.
  @intermediates_dir Path.expand("../../priv/certs", __DIR__)
  @intermediate_files Path.wildcard(Path.join(@intermediates_dir, "*.pem"))
  for file <- @intermediate_files, do: @external_resource(file)

  @intermediates (for file <- @intermediate_files,
                      {:Certificate, der, :not_encrypted} <-
                        file |> File.read!() |> :public_key.pem_decode() do
                    der
                  end)

  @doc false
  # The system CAs plus the bundled intermediates; public for the test.
  def cacerts do
    system = for {:cert, der, _otp} <- :public_key.cacerts_get(), do: der
    system ++ @intermediates
  end

  @impl true
  def post(url, body, opts) do
    timeout = Keyword.get(opts, :timeout, @default_timeout)

    # PIN/TAN messages carry the PIN in clear text inside HNSHA; the only
    # protection is TLS. Refuse anything but HTTPS before sending a byte, and
    # do not follow redirects so the message cannot be bounced elsewhere.
    with :ok <- ensure_https(url) do
      case Req.post(url,
             body: Base.encode64(body),
             headers: [{"content-type", "text/plain"}],
             receive_timeout: timeout,
             redirect: false,
             connect_options: [transport_opts: [cacerts: cacerts()]]
           ) do
        {:ok, %Req.Response{status: status, body: response}} when status in 200..299 ->
          decode_response(response)

        {:ok, %Req.Response{status: status}} ->
          {:error, {:http_status, status}}

        {:error, reason} ->
          {:error, {:transport, reason}}
      end
    end
  end

  defp ensure_https(url) when is_binary(url) do
    case URI.parse(url) do
      %URI{scheme: "https", host: host} when is_binary(host) and host != "" -> :ok
      _other -> {:error, :insecure_endpoint}
    end
  end

  defp ensure_https(_url), do: {:error, :insecure_endpoint}

  defp decode_response(response) when is_binary(response) do
    encoded =
      response
      |> String.replace(~r/\s+/, "")

    case Base.decode64(encoded) do
      {:ok, decoded} -> {:ok, decoded}
      :error -> {:error, :invalid_base64}
    end
  end

  defp decode_response(response) do
    {:error, {:unexpected_response, response}}
  end
end
