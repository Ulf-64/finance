defmodule FinTS.Transfers do
  @moduledoc """
  Sends one SEPA transfer with Verification of Payee.

  The first message contains `HKVPP` and the payment order (`HKCCS` for a
  normal transfer, `HKCSE` for a scheduled one with `requested_execution_date`,
  `HKIPZ` for instant, `HKCSA` to change a scheduled one given its
  `:order_id`). The bank answers with `HIVPP` and a
  TAN challenge; a name deviation is returned as a `"vop"` challenge. After
  the VoP decision the client sends `HKVPA` with the VoP id plus `HKTAN`.

  Banks such as DKB answer the first message with `3945` and no TAN
  challenge; the client then sends `HKVPA` with the payment order again and
  gets the TAN challenge for it.
  """

  alias FinTS.{Dialog, Params, Quirks, Segments, Sepa, VoP}

  @default_report "sepade.pain.002.001.10.xsd"

  @type result :: %{
          required(String.t()) => term()
        }

  @doc """
  Executes one transfer.

  Options:

    * `:on_challenge` – callback for the TAN challenge
    * `:on_vop` – callback for a name deviation; return `:accept` or `:reject`
    * `:bics` – bank code to BIC map (see `FinTS.Quirks.bic/2`)
  """
  @spec execute(Dialog.session(), map(), keyword()) ::
          {:ok, result(), Dialog.session()}
          | {:tan, FinTS.Challenge.t(), Dialog.session()}
          | {:vop, map(), Dialog.session()}
          | {:error, term()}
  def execute(%Dialog{} = session, params, opts \\ []) do
    with :ok <- validate(params) do
      do_execute(session, params, opts)
    end
  end

  defp do_execute(session, params, opts) do
    instant? = param(params, :instant) == true
    order_id = param(params, :order_id)
    type = order_type(instant?, param(params, :requested_execution_date), order_id)
    payment = payment(session, params, opts, instant?)

    pain = Sepa.pain_001(payment)
    version = Sepa.short_version(payment[:version], instant?)

    fields = %{
      account: payment_account(session, params, opts),
      sepa_descriptor:
        param(params, :sepa_descriptor) || "urn:iso:std:iso:20022:tech:xsd:" <> version,
      sepa_pain_message: pain
    }

    payment_segment = %{
      type: type,
      number: 99,
      version: 1,
      fields: if(order_id, do: Map.put(fields, :order_id, order_id), else: fields)
    }

    vop_segment = %{
      type: "HKVPP",
      number: 99,
      version: 1,
      fields: %{supported_reports: %{psrd: report_format(session)}}
    }

    body = [vop_segment, payment_segment]

    case Dialog.request(session, body,
           tan: type,
           allow_bank_errors: true
         ) do
      {:ok, segments, session} ->
        details = VoP.parse(segments)

        if release_required?(segments, details) do
          release(session, type, payment_segment, details, opts)
        else
          finish(session, segments, details, opts)
        end

      {:tan, challenge, session} ->
        continue(session, challenge, opts)

      error ->
        error
    end
  end

  # Some banks (DKB) answer the VoP check with 3945 and no TAN challenge: the
  # order is executed only when sent again together with HKVPA.
  defp release_required?(segments, details) do
    VoP.code?(segments, "3945") and is_map(details) and is_binary(details.vop_id)
  end

  defp release(session, type, payment_segment, details, opts) do
    case vop_decision(VoP.mismatch?(details), VoP.challenge(details), opts) do
      :ok ->
        hkvpa = %{type: "HKVPA", number: 99, version: 1, fields: %{vop_id: details.vop_id}}

        case Dialog.request(session, [hkvpa, payment_segment],
               tan: type,
               allow_bank_errors: true
             ) do
          {:ok, segments, session} -> finish(session, segments, details, opts)
          {:tan, challenge, session} -> continue(session, challenge, opts, details)
          error -> error
        end

      {:vop, challenge} ->
        {:vop, challenge, session}

      error ->
        error
    end
  end

  defp order_type(_instant, _date, order_id) when is_binary(order_id), do: "HKCSA"
  defp order_type(true, _date, nil), do: "HKIPZ"
  defp order_type(false, nil, nil), do: "HKCCS"
  defp order_type(false, _date, nil), do: "HKCSE"

  ## Continuation

  defp validate(params) do
    required = [:account_iban, :creditor_iban, :creditor_name, :amount, :remittance]

    case Enum.find(required, &(param(params, &1) in [nil, ""])) do
      nil -> validate_schedule(params)
      missing -> {:error, {:missing_param, missing}}
    end
  end

  # Instant transfers execute immediately; HKIPZ has no scheduled variant.
  # A changed scheduled transfer (HKCSA) keeps a real execution date.
  defp validate_schedule(params) do
    date = param(params, :requested_execution_date)

    cond do
      param(params, :instant) == true and (date || param(params, :order_id)) ->
        {:error, :instant_with_execution_date}

      param(params, :order_id) && is_nil(date) ->
        {:error, {:missing_param, :requested_execution_date}}

      true ->
        validate_amount(param(params, :amount))
    end
  end

  # pain.001 needs a positive amount with at most two decimals. Values with a
  # thousands separator ("1.234,56") or more decimals are rejected instead of
  # being turned into a different amount.
  defp validate_amount(amount) do
    text = amount |> to_string() |> String.replace(",", ".")

    with true <- Regex.match?(~r/^\d+(\.\d{1,2})?$/, text),
         {value, ""} <- Float.parse(text),
         true <- value > 0 do
      :ok
    else
      _invalid -> {:error, {:invalid_amount, amount}}
    end
  end

  defp continue(session, challenge, opts) do
    details = VoP.parse(session.last_response)
    vop_challenge = details && VoP.challenge(details)

    mismatch? =
      VoP.mismatch?(details) or VoP.required?(session.last_response)

    case vop_decision(mismatch?, vop_challenge, opts) do
      :ok ->
        with {:ok, segments, session} <- submit_tan(session, challenge, details, opts) do
          finish(session, segments, details, opts)
        end

      {:vop, challenge} ->
        {:vop, challenge, session}

      error ->
        error
    end
  end

  # After a release with HKVPA the VoP step is done: only the TAN is left.
  defp continue(session, challenge, opts, released_details) do
    with {:ok, segments, session} <- submit_tan(session, challenge, nil, opts) do
      finish(session, segments, released_details, opts)
    end
  end

  defp vop_decision(false, _challenge, _opts), do: :ok

  defp vop_decision(true, challenge, opts) do
    case on_vop(opts, challenge) do
      :accept -> :ok
      :reject -> {:error, {:vop_rejected, challenge}}
      :missing -> {:vop, challenge}
    end
  end

  defp submit_tan(session, challenge, details, opts) do
    case on_challenge(opts, challenge) do
      {:ok, tan} ->
        extra =
          if details && is_binary(details.vop_id) do
            [
              %{
                type: "HKVPA",
                number: 99,
                version: 1,
                fields: %{vop_id: details.vop_id}
              }
            ]
          else
            []
          end

        case Dialog.submit_tan(session, challenge, tan,
               segments: extra,
               allow_bank_errors: true
             ) do
          {:ok, segments, session} -> {:ok, segments, session}
          {:tan, next_challenge, next_session} -> {:tan, next_challenge, next_session}
          error -> error
        end

      :missing ->
        {:tan, challenge, session}
    end
  end

  ## Result

  defp finish(session, segments, details, _opts) do
    responses = VoP.responses(segments)
    errors = Enum.filter(responses, &String.starts_with?(&1.code, "9"))

    cond do
      VoP.required?(segments) ->
        challenge = details && VoP.challenge(details)

        {:vop,
         challenge ||
           %{"type" => "vop", "text" => "Namensabgleich erforderlich."}, session}

      errors != [] ->
        {:error, {:bank, errors}}

      true ->
        {:ok,
         %{
           "ok" => true,
           "status" => "accepted",
           "bank_reference" => order_id(segments),
           "status_reason" => nil,
           "vop" => details && details.result,
           "vop_name" => details && details.name,
           "responses" => responses
         }, session}
    end
  end

  # HICSE carries the bank's id of a scheduled transfer, which deleting or
  # changing it needs later. Banks may leave it out. HICSA returns the id of
  # a changed order, which may be a new one.
  defp order_id(segments) do
    Enum.find_value(segments, fn segment ->
      case Segments.decode_raw(segment) do
        {:ok, %{type: type, elements: [id | _rest]}}
        when type in ["HICSE", "HICSA"] and is_binary(id) and id != "" ->
          id

        _other ->
          nil
      end
    end)
  end

  ## Payment

  defp payment(session, params, opts, instant?) do
    account = account(session, param(params, :account_iban))
    bics = Keyword.get(opts, :bics)

    %{
      account_iban: param(params, :account_iban),
      account_bic:
        param(params, :account_bic) || (account && Quirks.bic(account.bank_code, bics)),
      account_name:
        param(params, :account_name) ||
          (account && account.owner_1) ||
          "Kontoinhaber",
      creditor_iban: param(params, :creditor_iban),
      creditor_bic: param(params, :creditor_bic),
      creditor_name: param(params, :creditor_name),
      amount: param(params, :amount),
      currency: param(params, :currency) || "EUR",
      remittance: param(params, :remittance),
      end_to_end_id: param(params, :end_to_end_id),
      requested_execution_date: param(params, :requested_execution_date),
      instant: instant?,
      version: param(params, :version) || supported_version(session, instant?),
      message_id: param(params, :message_id)
    }
  end

  defp supported_version(session, true) do
    session.params && Params.instant_format(session.params)
  end

  defp supported_version(session, false) do
    session.params && Params.sepa_format(session.params)
  end

  defp payment_account(session, params, opts) do
    account = account(session, param(params, :account_iban))
    bics = Keyword.get(opts, :bics)

    %{
      iban: param(params, :account_iban),
      bic: param(params, :account_bic) || (account && Quirks.bic(account.bank_code, bics)),
      account_number: account && account.account_number,
      subaccount_number: account && account.subaccount,
      bank_identifier: %{
        country_identifier: (account && account.bank_country) || "280",
        bank_code: account && account.bank_code
      }
    }
  end

  defp account(session, iban) do
    accounts =
      (session.params && session.params.accounts) ||
        []

    Enum.find(accounts, &(&1.iban == iban))
  end

  defp report_format(session) do
    vop = session.params && session.params.vop

    case vop do
      %{} -> get_map(vop, :report_formats) || @default_report
      _ -> @default_report
    end
  end

  ## Callbacks

  defp on_vop(opts, challenge) do
    case opts[:on_vop] do
      fun when is_function(fun, 1) ->
        case fun.(challenge) do
          :accept -> :accept
          :reject -> :reject
          {:ok, :accept} -> :accept
          {:ok, :reject} -> :reject
          _other -> :missing
        end

      _other ->
        :missing
    end
  end

  defp on_challenge(opts, challenge) do
    case opts[:on_challenge] do
      fun when is_function(fun, 1) ->
        case fun.(challenge) do
          {:ok, secret} when is_binary(secret) -> {:ok, secret}
          secret when is_binary(secret) -> {:ok, secret}
          {:error, _reason} -> :missing
          _other -> :missing
        end

      _other ->
        :missing
    end
  end

  ## Helpers

  defp param(params, key) do
    Map.get(params, key) || Map.get(params, Atom.to_string(key))
  end

  defp get_map(map, key), do: Map.get(map, key) || Map.get(map, Atom.to_string(key))
end
