defmodule Finance.Depots.TradeRepublicSocket do
  @moduledoc """
  Minimal WebSocket client for Trade Republic's subscription API.

  Trade Republic does not expose portfolio, cash or timeline data over REST;
  the web app subscribes to `wss://api.traderepublic.com` and receives one
  response per subscription. This module implements just enough of that
  protocol for a read-only pull:

    1. upgrade to WebSocket with the session cookies from the web login,
    2. send `connect 31 {...}` and wait for the `connected` greeting,
    3. send `sub <id> <json>` for a batch of subscriptions and collect the
       `A` (answer) frames, applying `D` (delta) frames in order.

  Only used by `Finance.Depots.TradeRepublicClient`.
  """

  alias Mint.WebSocket

  require Logger

  @connect_timeout 15_000
  @subscribe_timeout 20_000

  defstruct [:conn, :websocket, :ref]

  @type t :: %__MODULE__{
          conn: Mint.HTTP.t(),
          websocket: WebSocket.t(),
          ref: reference()
        }

  @doc """
  Opens a connection and performs the Trade Republic handshake.

  Returns an error tuple instead of raising; callers map it into the same
  `{:trade_republic, stage, reason}` shape as the REST calls.
  """
  def connect(url, cookies \\ %{}, opts \\ []) do
    timeout = Keyword.get(opts, :timeout, @connect_timeout)
    uri = URI.parse(url)
    transport = if uri.scheme == "wss", do: :https, else: :http
    scheme = if uri.scheme == "wss", do: :wss, else: :ws

    with {:ok, conn} <-
           Mint.HTTP.connect(transport, uri.host, uri.port || default_port(transport),
             protocols: [:http1],
             timeout: timeout
           ),
         {:ok, conn, ref} <-
           WebSocket.upgrade(
             scheme,
             conn,
             uri.path || "/",
             upgrade_headers(cookies, opts)
           ),
         {:ok, conn, status, headers, data} <- receive_upgrade(conn, ref, timeout),
         {:ok, conn, websocket} <- WebSocket.new(conn, ref, status, headers) do
      socket = %__MODULE__{conn: conn, websocket: websocket, ref: ref}

      with {:ok, socket} <- decode_leftover(socket, data),
           {:ok, socket} <- handshake(socket, timeout) do
        {:ok, socket}
      else
        {:error, _} = error ->
          Mint.HTTP.close(socket.conn)
          error
      end
    else
      {:error, _conn, reason} -> {:error, {:trade_republic, :websocket_upgrade, reason}}
      {:error, reason} -> {:error, {:trade_republic, :websocket_connect, reason}}
    end
  end

  @doc """
  Subscribes once to every given payload and returns one decoded response per
  payload, in the same order. Errors and timeouts abort the batch.

  Always returns the updated socket, also on errors, because it carries the
  decoder buffer of partially received frames; callers must pass it on to
  the next call. Subscription ids are unique per VM, since the server
  silently ignores a `sub` whose id is still active.
  """
  def subscribe(socket, subscriptions, timeout \\ @subscribe_timeout) do
    subscriptions
    |> Enum.reduce_while({:ok, socket, []}, fn subscription, {:ok, socket, requested} ->
      id = Integer.to_string(System.unique_integer([:positive, :monotonic]))
      frame = "sub #{id} #{Jason.encode!(subscription)}"

      case send_text(socket, frame) do
        {:ok, socket} ->
          {:cont, {:ok, socket, [{id, subscription} | requested]}}

        {:error, reason} ->
          {:halt, {:error, reason, socket}}
      end
    end)
    |> case do
      {:ok, socket, requested} ->
        requested = Enum.reverse(requested)
        socket |> collect(requested, timeout) |> unsubscribe(requested)

      {:error, _reason, _socket} = error ->
        error
    end
  end

  # One answer is all a read-only pull needs; without `unsub` topics like
  # `ticker` keep streaming deltas for the rest of the session.
  defp unsubscribe({status, value, socket}, requested) do
    socket =
      Enum.reduce(requested, socket, fn {id, _subscription}, socket ->
        case send_text(socket, "unsub #{id}") do
          {:ok, socket} -> socket
          {:error, _} -> socket
        end
      end)

    {status, value, socket}
  end

  @doc "Closes the socket, ignoring errors."
  def close(%__MODULE__{conn: conn}) do
    Mint.HTTP.close(conn)
    :ok
  end

  ## Handshake

  defp handshake(socket, timeout) do
    message = %{
      "locale" => "de",
      "platformId" => "webtrading",
      "platformVersion" => "chrome - 94.0.4606",
      "clientId" => "app.traderepublic.com",
      "clientVersion" => "5582"
    }

    with {:ok, socket} <- send_text(socket, "connect 31 #{Jason.encode!(message)}") do
      await_connected(socket, timeout)
    end
  end

  defp await_connected(socket, timeout) do
    case next_frames(socket, timeout) do
      {:ok, socket, frames} ->
        cond do
          Enum.any?(frames, &(&1 == {:text, "connected"})) ->
            {:ok, socket}

          Enum.any?(frames, &match?({:close, _, _}, &1)) ->
            {:error, {:trade_republic, :websocket_closed_during_handshake}}

          true ->
            await_connected(socket, timeout)
        end

      {:error, _} = error ->
        error
    end
  end

  ## Responses

  defp collect(socket, requested, timeout) do
    do_collect(socket, requested, %{}, %{}, timeout)
  end

  defp do_collect(socket, requested, payloads, last_responses, timeout) do
    if Enum.all?(requested, fn {id, _subscription} -> Map.has_key?(payloads, id) end) do
      {:ok, Enum.map(requested, fn {id, _subscription} -> payloads[id] end), socket}
    else
      case next_frames(socket, timeout) do
        {:ok, socket, frames} ->
          case handle_frames(frames, socket, payloads, last_responses) do
            {:ok, socket, payloads, last_responses} ->
              do_collect(socket, requested, payloads, last_responses, timeout)

            {:error, reason} ->
              {:error, reason, socket}
          end

        {:error, {:trade_republic, :websocket_timeout}} ->
          pending = pending_types(requested, payloads)
          Logger.warning("Trade Republic: no answer within #{timeout} ms for #{inspect(pending)}")
          {:error, {:trade_republic, :subscription_timeout, pending}, socket}

        {:error, reason} ->
          {:error, reason, socket}
      end
    end
  end

  defp pending_types(requested, payloads) do
    requested
    |> Enum.reject(fn {id, _subscription} -> Map.has_key?(payloads, id) end)
    |> Enum.map(fn {_id, subscription} -> subscription["type"] end)
  end

  defp handle_frames(frames, socket, payloads, last_responses) do
    Enum.reduce_while(frames, {:ok, socket, payloads, last_responses}, fn
      {:text, text}, {:ok, socket, payloads, last_responses} ->
        case parse_frame(text) do
          {:answer, id, raw} ->
            Logger.info("Trade Republic: websocket answer #{id}")

            {:cont,
             {:ok, socket, Map.put(payloads, id, decode_json(raw)),
              Map.put(last_responses, id, raw)}}

          {:delta, id, delta} ->
            Logger.info("Trade Republic: websocket delta #{id}")
            previous = Map.get(last_responses, id, "")
            raw = apply_delta(previous, delta)

            {:cont,
             {:ok, socket, Map.put(payloads, id, decode_json(raw)),
              Map.put(last_responses, id, raw)}}

          {:closed, id} ->
            Logger.info("Trade Republic: websocket closed subscription #{id}")

            if Map.has_key?(payloads, id) do
              {:cont, {:ok, socket, payloads, last_responses}}
            else
              {:halt, {:error, {:trade_republic, :subscription_closed, id}}}
            end

          {:error, id, payload} ->
            Logger.warning("Trade Republic: websocket error #{id}: #{inspect(payload)}")
            {:halt, {:error, {:trade_republic, :subscription, id, payload}}}

          :unknown ->
            Logger.info(
              "Trade Republic: websocket frame not understood: #{inspect(String.slice(text, 0, 200))}"
            )

            {:cont, {:ok, socket, payloads, last_responses}}
        end

      {:ping, data}, {:ok, socket, payloads, last_responses} ->
        case send_frame(socket, {:pong, data}) do
          {:ok, socket} -> {:cont, {:ok, socket, payloads, last_responses}}
          {:error, _} = error -> {:halt, error}
        end

      {:close, code, reason}, _acc ->
        Logger.warning(
          "Trade Republic: websocket closed by server (#{inspect(code)} #{inspect(reason)})"
        )

        {:halt, {:error, {:trade_republic, :websocket_closed, code, reason}}}

      _frame, acc ->
        {:cont, acc}
    end)
  end

  defp parse_frame(text) do
    with [id, code | rest] <- String.split(text, " ", parts: 3) do
      payload = rest |> Enum.join(" ") |> String.trim_leading()

      case code do
        "A" -> {:answer, id, payload}
        "D" -> {:delta, id, payload}
        "E" -> {:error, id, decode_json(payload)}
        "C" -> {:closed, id}
        _ -> :unknown
      end
    else
      _ -> :unknown
    end
  end

  defp decode_json(""), do: %{}

  defp decode_json(payload) do
    case Jason.decode(payload) do
      {:ok, decoded} -> decoded
      {:error, _} -> %{"raw" => payload}
    end
  end

  # Delta format (tab separated): "+text" appends, "-n"/"=n" skip n characters
  # of the previous answer. Mirrors what the Trade Republic web client does.
  defp apply_delta(previous, delta) do
    delta
    |> String.split("\t")
    |> Enum.reduce({"", 0}, fn part, {acc, index} ->
      case part do
        "+" <> value ->
          {acc <> URI.decode_www_form(value), index}

        "=" <> count ->
          size = to_count(count)
          {acc <> String.slice(previous, index, size), index + size}

        "-" <> count ->
          {acc, index + to_count(count)}

        _ ->
          {acc, index}
      end
    end)
    |> elem(0)
  end

  defp to_count(value) do
    case Integer.parse(value) do
      {count, _} -> count
      :error -> 0
    end
  end

  ## Framing

  defp send_text(socket, text), do: send_frame(socket, {:text, text})

  defp send_frame(socket, frame) do
    case WebSocket.encode(socket.websocket, frame) do
      {:ok, websocket, data} ->
        case WebSocket.stream_request_body(socket.conn, socket.ref, data) do
          {:ok, conn} ->
            {:ok, %{socket | websocket: websocket, conn: conn}}

          {:error, _conn, reason} ->
            {:error, {:trade_republic, :websocket_send, reason}}
        end

      {:error, _websocket, reason} ->
        {:error, {:trade_republic, :websocket_encode, reason}}
    end
  end

  defp next_frames(socket, timeout) do
    receive do
      {:ssl, _socket, _data} = message ->
        decode_stream(socket, message)

      {:tcp, _socket, _data} = message ->
        decode_stream(socket, message)

      {:ssl_closed, _socket} ->
        log_closed()
        {:error, {:trade_republic, :websocket_closed}}

      {:tcp_closed, _socket} ->
        log_closed()
        {:error, {:trade_republic, :websocket_closed}}

      {:ssl_error, _socket, reason} ->
        {:error, {:trade_republic, :websocket, reason}}

      {:tcp_error, _socket, reason} ->
        {:error, {:trade_republic, :websocket, reason}}
    after
      timeout -> {:error, {:trade_republic, :websocket_timeout}}
    end
  end

  defp log_closed do
    Logger.warning("Trade Republic: websocket connection closed by server")
  end

  defp decode_stream(socket, message) do
    case WebSocket.stream(socket.conn, message) do
      {:ok, conn, responses} ->
        socket = %{socket | conn: conn}

        responses
        |> Enum.reduce_while({:ok, socket, []}, fn
          {:data, _ref, data}, {:ok, socket, frames} ->
            case WebSocket.decode(socket.websocket, data) do
              {:ok, websocket, new_frames} ->
                {:cont, {:ok, %{socket | websocket: websocket}, frames ++ new_frames}}

              {:error, _websocket, reason} ->
                {:halt, {:error, {:trade_republic, :websocket_decode, reason}}}
            end

          _response, acc ->
            {:cont, acc}
        end)

      {:error, _conn, reason, _responses} ->
        {:error, {:trade_republic, :websocket, reason}}

      :unknown ->
        {:error, {:trade_republic, :websocket, :unknown}}
    end
  end

  ## Upgrade

  defp receive_upgrade(conn, ref, timeout) do
    do_receive_upgrade(conn, ref, timeout, nil, [], [])
  end

  defp do_receive_upgrade(conn, ref, timeout, status, headers, data) do
    receive do
      message ->
        case WebSocket.stream(conn, message) do
          {:ok, conn, responses} ->
            case collect_upgrade(responses, ref, status, headers, data) do
              {:done, status, headers, data} ->
                {:ok, conn, status, headers, data}

              {:cont, status, headers, data} ->
                do_receive_upgrade(conn, ref, timeout, status, headers, data)
            end

          {:error, _conn, reason, _responses} ->
            {:error, reason}

          :unknown ->
            do_receive_upgrade(conn, ref, timeout, status, headers, data)
        end
    after
      timeout -> {:error, :timeout}
    end
  end

  defp collect_upgrade(responses, ref, status, headers, data) do
    Enum.reduce_while(responses, {:cont, status, headers, data}, fn
      {:status, ^ref, value}, {:cont, _status, headers, data} ->
        {:cont, {:cont, value, headers, data}}

      {:headers, ^ref, value}, {:cont, status, _headers, data} ->
        {:cont, {:cont, status, value, data}}

      {:data, ^ref, value}, {:cont, status, headers, acc} ->
        {:cont, {:cont, status, headers, acc ++ [value]}}

      {:done, ^ref}, {:cont, status, headers, data} ->
        {:halt, {:done, status, headers, data}}

      _other, acc ->
        {:cont, acc}
    end)
  end

  defp decode_leftover(socket, []), do: {:ok, socket}

  defp decode_leftover(socket, chunks) do
    case WebSocket.decode(socket.websocket, Enum.join(chunks)) do
      {:ok, websocket, _frames} -> {:ok, %{socket | websocket: websocket}}
      {:error, _websocket, reason} -> {:error, {:trade_republic, :websocket_decode, reason}}
    end
  end

  defp upgrade_headers(cookies, opts) do
    cookie_headers(cookies) ++ Keyword.get(opts, :headers, [])
  end

  defp cookie_headers(cookies) when map_size(cookies) == 0, do: []

  defp cookie_headers(cookies) do
    value =
      cookies
      |> Enum.map(fn {name, value} -> "#{name}=#{value}" end)
      |> Enum.join("; ")

    [{"cookie", value}]
  end

  defp default_port(:https), do: 443
  defp default_port(:http), do: 80
end
