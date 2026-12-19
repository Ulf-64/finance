defmodule FinTS.Dialog do
  @moduledoc """
  FinTS dialog for the anonymous parameter fetch and PIN/TAN sessions.

  `open/1` sends `HKIDN`/`HKVVB` and either `HKSYN` (new system id),
  `HKTAN` (existing system id) or nothing (anonymous). `request/3` sends
  business segments, optionally with `HKTAN` process 4, and `submit_tan/3`
  answers a challenge with process 2 (text TAN) or process S (decoupled).
  `close/1` ends the dialog with `HKEND`.

  TAN challenges are returned as `FinTS.Challenge` structs.
  """

  alias FinTS.{Challenge, Envelope, Params, Quirks, Segments, Transport}

  require Logger

  # The session carries the PIN; keep it out of logs, crash reports and
  # error messages built with inspect/1.
  @derive {Inspect, except: [:pin]}

  @default_product_version "0.1"

  defstruct [
    :endpoint,
    :bank,
    :customer_id,
    :system_id,
    :user_id,
    :pin,
    :product_name,
    :product_version,
    :transport,
    :timeout,
    :dialog_id,
    :message_number,
    :params,
    :last_response,
    # Segment type of the last `HKTAN` process 4; a decoupled status query
    # (process S) has to name it again.
    :tan_segment,
    synchronize: false,
    bpd_version: 0,
    upd_version: 0,
    security_function: "901",
    security_method_version: 2
  ]

  @type session :: %__MODULE__{
          endpoint: String.t(),
          bank: map(),
          customer_id: String.t(),
          system_id: String.t(),
          user_id: String.t() | nil,
          pin: String.t() | nil,
          product_name: String.t(),
          product_version: String.t(),
          transport: module() | function(),
          timeout: pos_integer(),
          dialog_id: String.t() | nil,
          message_number: pos_integer() | nil,
          params: Params.t() | nil,
          tan_segment: String.t() | nil,
          synchronize: boolean(),
          bpd_version: integer(),
          upd_version: integer(),
          security_function: String.t(),
          security_method_version: integer()
        }

  @type result ::
          {:ok, session()}
          | {:tan, Challenge.t(), session()}
          | {:error, term()}

  @doc """
  Opens a dialog and returns the session, a TAN challenge or an error.

  Options:

    * `:endpoint` – FinTS HTTPS URL (required)
    * `:bank` – `%{country: "280", bank_code: "20041111"}` (required)
    * `:pin` – PIN; without it the dialog is anonymous
    * `:user_id` – customer/login id, required with `:pin`
    * `:customer_id` – defaults to `:user_id` (or the anonymous id)
    * `:system_id` – defaults to `0`
    * `:synchronize` – send `HKSYN` to obtain a new system id
    * `:bpd_version`, `:upd_version` – versions from the stored state
    * `:product_name` – your registered FinTS product ID (required, see the
      README)
    * `:product_version` – your client version
    * `:security_function` – defaults to `901` (two-step TAN)
    * `:transport` – module or 3-arity function
    * `:timeout` – transport timeout in milliseconds
  """
  @spec open(keyword()) :: result()
  def open(opts) do
    session = session(opts)
    session = %{session | tan_segment: "HKIDN"}

    with {:ok, request} <- init_request(session),
         {:ok, response} <- post(session, request),
         {:ok, envelope} <- Envelope.decode(response),
         :ok <- ensure_success(envelope.segments) do
      params = Params.parse(envelope.segments, session.params || %Params{})

      session = %{
        session
        | dialog_id: envelope.dialog_id,
          message_number: envelope.message_number + 1,
          params: params,
          last_response: envelope.segments,
          system_id: extract_system_id(envelope.segments) || session.system_id
      }

      session = %{
        session
        | security_function: select_security_function(session, envelope.segments)
      }

      case challenge(envelope.segments, session) do
        nil -> {:ok, session}
        challenge -> {:tan, challenge, session}
      end
    end
  end

  @doc "Opens an anonymous dialog, fetches BPD/UPD and closes it again."
  @spec fetch_params(keyword()) ::
          {:ok, %{params: Params.t(), dialog_id: String.t()}}
          | {:tan, Challenge.t(), session()}
          | {:error, term()}
  def fetch_params(opts) do
    case open(opts) do
      {:ok, session} ->
        _ = close(session)
        {:ok, %{params: session.params, dialog_id: session.dialog_id}}

      other ->
        other
    end
  end

  @doc """
  Sends business segments in the open dialog.

  `opts[:tan]` is the segment type for `HKTAN` process 4 (for example
  `"HKSAL"`); `opts[:tan_value]` is put into `HNSHA` for a text TAN. Without
  `:tan` no `HKTAN` is added (used for `HKEND`).
  """
  @spec request(session(), [map()], keyword()) ::
          {:ok, [FinTS.segment()], session()}
          | {:tan, Challenge.t(), session()}
          | {:error, term()}
  def request(%__MODULE__{} = session, segments, opts \\ []) when is_list(segments) do
    {body, session} =
      case Keyword.get(opts, :tan) do
        nil ->
          {segments, session}

        segment_type ->
          {segments ++ [hktan(session, segment_type, "4")],
           %{session | tan_segment: segment_type}}
      end

    send_request(session, body, Keyword.get(opts, :tan_value), opts)
  end

  @doc """
  Answers a TAN challenge.

  Process `S` polls a decoupled challenge; process `2` sends a text TAN.
  A still-pending decoupled challenge returns another `{:tan, challenge,
  session}` so the caller can poll again.
  """
  @spec submit_tan(session(), Challenge.t(), String.t() | nil, keyword()) ::
          {:ok, [FinTS.segment()], session()}
          | {:tan, Challenge.t(), session()}
          | {:error, term()}
  def submit_tan(%__MODULE__{} = session, %Challenge{} = challenge, tan \\ nil, opts \\ []) do
    decoupled = challenge.decoupled == true

    case send_tan(session, challenge, tan, opts, decoupled) do
      {:tan, next_challenge, session} when decoupled ->
        poll_tan(session, next_challenge, opts, 1)

      result ->
        result
    end
  end

  defp send_tan(session, challenge, tan, opts, decoupled) do
    fields = %{
      tan_process: if(decoupled, do: "S", else: "2"),
      task_reference: challenge.task_reference
    }

    # Process S names the segment it queries the status for (DKB answers
    # `9160` without it); both processes say that no further TAN follows.
    fields =
      if decoupled do
        Map.merge(fields, %{segment_type: session.tan_segment, further_tan_follows: false})
      else
        Map.put(fields, :further_tan_follows, false)
      end

    hktan = %{
      type: "HKTAN",
      number: 99,
      version: tan_version(session),
      fields: fields
    }

    extra = Keyword.get(opts, :segments, [])
    send_request(session, extra ++ [hktan], tan, opts)
  end

  defp poll_tan(session, challenge, opts, count) do
    max_polls = Keyword.get(opts, :max_polls, 150)

    if count >= max_polls do
      {:tan, challenge, session}
    else
      Process.sleep(Keyword.get(opts, :poll_interval, 2_000))
      opts = Keyword.put(opts, :segments, [])

      case send_tan(session, challenge, nil, opts, true) do
        {:tan, next_challenge, session} -> poll_tan(session, next_challenge, opts, count + 1)
        result -> result
      end
    end
  end

  @doc """
  Sends business segments and answers TAN challenges through `on_challenge`.

  This is the request loop for business transactions: `request/3` with `tan:
  tan_type`, then `submit_tan/3` with the secret `on_challenge` returns. A
  rejected TAN is retried up to three times. Without a callback, and for a
  decoupled challenge that is still open after polling, the challenge is
  returned to the caller.

  `on_challenge` receives the `FinTS.Challenge` and returns `{:ok, tan}`, the TAN
  as a string, or `{:error, reason}`.
  """
  @spec request_with_tan(session(), list(), String.t(), (Challenge.t() -> term()) | nil) ::
          {:ok, list(), session()} | {:tan, Challenge.t(), session()} | {:error, term()}
  def request_with_tan(%__MODULE__{} = session, segments, tan_type, on_challenge) do
    do_request_with_tan(session, segments, tan_type, on_challenge, 0)
  end

  defp do_request_with_tan(session, segments, tan_type, on_challenge, attempts) do
    case request(session, segments, tan: tan_type) do
      {:ok, response, session} ->
        {:ok, response, session}

      {:tan, challenge, session} when is_function(on_challenge, 1) and attempts < 3 ->
        with {:ok, secret} <- challenge_secret(on_challenge, challenge),
             {:ok, response, session} <- submit_tan(session, challenge, secret) do
          {:ok, response, session}
        else
          {:tan, challenge, session} ->
            if challenge.decoupled do
              {:tan, challenge, session}
            else
              do_request_with_tan(session, segments, tan_type, on_challenge, attempts + 1)
            end

          error ->
            error
        end

      {:tan, challenge, session} ->
        {:tan, challenge, session}

      error ->
        error
    end
  end

  defp challenge_secret(on_challenge, challenge) do
    case on_challenge.(challenge) do
      {:ok, secret} when is_binary(secret) -> {:ok, secret}
      secret when is_binary(secret) -> {:ok, secret}
      {:error, reason} -> {:error, {:challenge_failed, reason}}
      other -> {:error, {:invalid_challenge_response, other}}
    end
  end

  @doc "Ends the dialog. Errors are returned but the session is no longer usable."
  @spec close(session()) :: {:ok, session()} | {:error, term()}
  def close(%__MODULE__{dialog_id: nil}), do: {:error, :no_dialog}

  def close(%__MODULE__{} = session) do
    with {:ok, hkend} <-
           Segments.encode(%{
             type: "HKEND",
             number: 99,
             version: 1,
             fields: %{dialog_id: session.dialog_id}
           }) do
      case send_request(session, [hkend], nil) do
        {:ok, _segments, session} -> {:ok, session}
        {:tan, _challenge, _session} -> {:error, :unexpected_tan}
        error -> error
      end
    end
  end

  ## Session

  defp session(opts) do
    endpoint = Keyword.fetch!(opts, :endpoint)
    bank = Keyword.fetch!(opts, :bank)
    pin = Keyword.get(opts, :pin)
    user_id = Keyword.get(opts, :user_id)
    authenticated? = is_binary(pin)

    if authenticated? and not is_binary(user_id) do
      raise ArgumentError, "a PIN requires :user_id"
    end

    customer_id =
      Keyword.get(opts, :customer_id) ||
        if(authenticated?, do: user_id, else: "9999999999")

    %__MODULE__{
      endpoint: endpoint,
      bank: bank,
      customer_id: customer_id,
      system_id: Keyword.get(opts, :system_id, "0"),
      user_id: user_id,
      pin: pin,
      product_name: Keyword.fetch!(opts, :product_name),
      product_version: Keyword.get(opts, :product_version, @default_product_version),
      transport: Keyword.get(opts, :transport, Transport.impl()),
      timeout: Keyword.get(opts, :timeout, 30_000),
      dialog_id: nil,
      message_number: nil,
      params: Keyword.get(opts, :params),
      synchronize: Keyword.get(opts, :synchronize, false),
      bpd_version: Keyword.get(opts, :bpd_version, 0),
      upd_version: Keyword.get(opts, :upd_version, 0),
      security_function: Keyword.get(opts, :security_function, "901"),
      security_method_version: Keyword.get(opts, :security_method_version, 2)
    }
  end

  defp init_request(session) do
    authenticated? = is_binary(session.pin)

    with {:ok, hkidn} <-
           Segments.encode(%{
             type: "HKIDN",
             number: 2,
             version: 2,
             fields: %{
               bank_identifier: bank_identifier(session.bank),
               customer_id: session.customer_id,
               system_id: session.system_id,
               system_id_status: if(authenticated?, do: "1", else: "0")
             }
           }),
         {:ok, hkvbb} <-
           Segments.encode(%{
             type: "HKVVB",
             number: 3,
             version: 3,
             fields: %{
               bpd_version: session.bpd_version,
               upd_version: session.upd_version,
               language: "1",
               product_name: session.product_name,
               product_version: session.product_version
             }
           }) do
      # PSD2: a PIN/TAN dialog init carries `HKTAN` process 4, the
      # synchronisation as well (DKB answers `9075` otherwise). Security
      # function 999 (one-step, TAN method not known yet) has no `HKTAN`; the
      # bank then lists the allowed methods in `3920`.
      init_tan =
        if authenticated? and session.security_function != "999",
          do: [hktan(session, "HKIDN", "4")],
          else: []

      body =
        [hkidn, hkvbb] ++
          if(session.synchronize, do: [hksyn()], else: []) ++ init_tan

      Envelope.encode(%Envelope{
        dialog_id: "0",
        message_number: 1,
        security: security(session, nil),
        segments: body
      })
    end
  end

  defp send_request(session, segments, tan_value, opts \\ []) do
    with {:ok, request} <-
           Envelope.encode(%Envelope{
             dialog_id: session.dialog_id,
             message_number: session.message_number,
             security: security(session, tan_value),
             segments: segments
           }),
         {:ok, response} <- post(session, request),
         {:ok, envelope} <- Envelope.decode(response),
         :ok <- maybe_ensure_success(envelope.segments, opts) do
      session = %{
        session
        | message_number: envelope.message_number + 1,
          system_id: extract_system_id(envelope.segments) || session.system_id,
          params: merge_params(session.params, envelope.segments),
          last_response: envelope.segments
      }

      session = %{
        session
        | security_function: select_security_function(session, envelope.segments)
      }

      case challenge(envelope.segments, session) do
        nil -> {:ok, envelope.segments, session}
        challenge -> {:tan, challenge, session}
      end
    end
  end

  defp post(session, request) do
    Transport.post(session.transport, session.endpoint, request, timeout: session.timeout)
  end

  defp security(%__MODULE__{pin: nil}, _tan), do: nil

  defp security(%__MODULE__{} = session, tan) do
    %{
      bank: session.bank,
      user_id: session.user_id,
      system_id: session.system_id,
      pin: session.pin,
      tan: tan,
      security_function: session.security_function,
      # One-step (999) is `PIN:1`, two-step TAN methods are `PIN:2`.
      security_method_version:
        if(session.security_function == "999", do: 1, else: session.security_method_version)
    }
  end

  defp merge_params(nil, segments), do: Params.parse(segments)
  defp merge_params(params, segments), do: Params.parse(segments, params)

  ## Segments

  defp hksyn do
    %{type: "HKSYN", number: 4, version: 3, fields: %{synchronization_mode: "0"}}
  end

  defp hktan(session, segment_type, process) do
    %{
      type: "HKTAN",
      number: 99,
      version: tan_version(session),
      fields: %{tan_process: process, segment_type: segment_type}
    }
  end

  # The `HKTAN` version follows the highest `HITANS` version of the BPD; v6
  # without BPD (first contact, older stored states).
  defp tan_version(%__MODULE__{params: %Params{tan_version: 7}}), do: 7
  defp tan_version(_session), do: 6

  defp bank_identifier(%{country: country, bank_code: bank_code}) do
    %{country_identifier: country, bank_code: bank_code}
  end

  defp bank_identifier(%{country_identifier: _country, bank_code: _bank_code} = bank), do: bank

  defp extract_system_id(segments) do
    Enum.find_value(segments, fn segment ->
      case Segments.decode_raw(segment) do
        {:ok, %{type: "HISYN", elements: [system_id | _rest]}} ->
          text(system_id)

        _other ->
          nil
      end
    end)
  end

  ## Responses

  defp ensure_success(segments) do
    case errors(segments) do
      [] ->
        :ok

      errors ->
        # HIRMG/HIRMS carry only bank codes and texts; their header names the
        # request segment number a message refers to.
        Logger.warning(
          "FinTS: bank rejected the request: " <>
            inspect(Enum.filter(segments, &(segment_type(&1) in ["HIRMG", "HIRMS"])))
        )

        {:error, {:bank, errors}}
    end
  end

  defp maybe_ensure_success(segments, opts) do
    if Keyword.get(opts, :allow_bank_errors, false) do
      :ok
    else
      ensure_success(segments)
    end
  end

  defp errors(segments) do
    for %{code: code} = response <- responses(segments),
        is_binary(code),
        String.starts_with?(code, "9") do
      response
    end
  end

  defp responses(segments) do
    for segment <- segments,
        segment_type(segment) in ["HIRMG", "HIRMS"],
        {:ok, %{elements: elements}} <- [Segments.decode_raw(segment)],
        element <- elements,
        response <- [parse_response(element)],
        response != nil do
      response
    end
  end

  # `3920` lists the TAN methods the bank actually allows for this customer.
  # The BPD advertises all methods the bank offers, not the ones that are
  # active for the user; trusting the BPD leads to `9955` on the first request
  # that needs a TAN.
  defp select_security_function(session, segments) do
    allowed = allowed_security_functions(segments)

    cond do
      allowed == [] -> session.security_function
      session.security_function in allowed -> session.security_function
      true -> preferred_security_function(session, allowed)
    end
  end

  defp allowed_security_functions(segments) do
    for %{code: "3920", parameters: parameters} <- responses(segments),
        code <- parameters,
        is_binary(code),
        code != "",
        do: code
  end

  # Prefers an app (decoupled) method, then any two-step method of the BPD.
  defp preferred_security_function(session, allowed) do
    methods =
      ((session.params && session.params.tan_methods) || [])
      |> Enum.filter(fn method ->
        (method[:code] || method["code"]) in allowed and
          (method[:tan_process] || method["tan_process"]) == "2"
      end)

    preferred =
      Enum.find(methods, &(&1[:decoupled] || &1["decoupled"])) || List.first(methods)

    if preferred, do: preferred[:code] || preferred["code"], else: hd(allowed)
  end

  defp parse_response(element) do
    case values(element) do
      [code | rest] when is_binary(code) and code != "" ->
        %{
          code: code,
          reference: Enum.at(rest, 0),
          text: response_text(Enum.at(rest, 1)),
          parameters: Enum.drop(rest, 2)
        }

      _other ->
        nil
    end
  end

  # FinTS text is ISO-8859-1 (e.g. "PIN ungültig"); convert it so the message
  # can be rendered and JSON-encoded. Valid UTF-8 is kept as is.
  defp response_text(text), do: text |> latin1_to_utf8() |> Quirks.clean_text()

  defp latin1_to_utf8(text) when is_binary(text) do
    if String.valid?(text), do: text, else: :unicode.characters_to_binary(text, :latin1, :utf8)
  end

  defp latin1_to_utf8(text), do: text

  defp challenge(segments, session) do
    if tan_required?(segments) do
      case Enum.find(segments, &(segment_type(&1) == "HITAN")) do
        nil -> nil
        hitan -> build_challenge(hitan, segments, session)
      end
    end
  end

  defp tan_required?(segments) do
    Enum.any?(responses(segments), &(&1.code in ["0030", "3955", "3956"]))
  end

  defp build_challenge(hitan, segments, session) do
    case Segments.decode_raw(hitan) do
      {:ok, %{elements: elements}} ->
        process = text(Enum.at(elements, 0))
        task_reference = text(Enum.at(elements, 2))
        challenge_text = latin1_to_utf8(text(Enum.at(elements, 3)))
        image = binary(Enum.at(elements, 4))
        decoupled = has_code?(segments, "3955")

        method = session.params && Params.tan_method(session.params, session.security_function)
        method_name = method && (method[:name] || method["name"])

        %Challenge{
          method: session.security_function,
          method_name: method_name,
          text: challenge_text,
          image: image,
          image_type: image && "image/png",
          decoupled: decoupled,
          task_reference: task_reference,
          process: process
        }

      _error ->
        nil
    end
  end

  defp has_code?(segments, code) do
    Enum.any?(responses(segments), &(&1.code == code))
  end

  defp values(element) when is_binary(element), do: [element]
  defp values(element) when is_list(element), do: element
  defp values(_element), do: []

  defp text(element) when is_binary(element) and element != "", do: element
  defp text(_element), do: nil

  defp binary({:binary, data}) when is_binary(data) and data != "", do: data
  defp binary(_element), do: nil

  defp segment_type([header | _fields]) when is_list(header), do: hd(header)
  defp segment_type(_segment), do: nil
end
