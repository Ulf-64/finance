defmodule Finance.Banking.FintsDirectory do
  @moduledoc """
  German FinTS bank directory read from a bank info database
  (`banks.data`).

  Only banks with a FinTS PIN/TAN server are kept. The file is parsed once per
  path and cached in `:persistent_term`. Without the file the directory is
  empty and the wizard falls back to manual input.

  The path comes from `config :finance, :fints_bankinfo` (`FINTS_BANKINFO`);
  without it the copy shipped in `priv/bankinfo/banks.data` (taken from
  AqBanking 6.9.2) is used.
  """

  @doc """
  Banks with a FinTS PIN/TAN server, one entry per name and server, sorted by
  name. Each entry is `%{name:, blz:, city:, server:}`.
  """
  def banks, do: load().banks

  @doc "Resolves an 8-digit bank code to its FinTS entry, or `nil`."
  def find_by_blz(blz) when is_binary(blz), do: Map.get(load().by_blz, blz)
  def find_by_blz(_blz), do: nil

  defp load do
    case path() do
      nil ->
        %{banks: [], by_blz: %{}}

      path ->
        key = {__MODULE__, path}

        case :persistent_term.get(key, nil) do
          nil ->
            directory = parse(File.read!(path))
            :persistent_term.put(key, directory)
            directory

          directory ->
            directory
        end
    end
  end

  defp path do
    path =
      case Application.get_env(:finance, :fints_bankinfo) do
        path when is_binary(path) -> path
        _other -> Application.app_dir(:finance, "priv/bankinfo/banks.data")
      end

    if File.regular?(path), do: path
  end

  @doc false
  def parse(data) do
    entries =
      data
      |> String.split(~r/\n\s*\n/)
      |> Enum.flat_map(&parse_block/1)

    by_blz =
      Enum.reduce(entries, %{}, fn entry, acc -> Map.put_new(acc, entry.blz, entry) end)

    banks =
      entries
      |> Enum.uniq_by(&{&1.name, &1.server})
      |> Enum.sort_by(&String.downcase(&1.name))

    %{banks: banks, by_blz: by_blz}
  end

  # Each block holds one bank; its FinTS servers are `element { ... }` entries
  # inside `services { ... }`. All values are URL-encoded.
  defp parse_block(block) do
    [head | elements] = String.split(block, "element {")
    bank = fields(head)

    with blz when is_binary(blz) <- bank["bankId"],
         name when is_binary(name) <- bank["bankName"],
         server when is_binary(server) <- pintan_server(elements) do
      [%{name: name, blz: blz, city: bank["city"], server: server}]
    else
      _missing -> []
    end
  end

  defp pintan_server(elements) do
    Enum.find_value(elements, fn element ->
      case fields(element) do
        %{"type" => "HBCI", "mode" => "PINTAN", "address" => address} -> address
        _other -> nil
      end
    end)
  end

  # `key="value"` lines of a block; empty values are dropped.
  defp fields(text) do
    ~r/^\s*(\w+)="([^"]*)"/m
    |> Regex.scan(text, capture: :all_but_first)
    |> Enum.reject(fn [_key, value] -> value == "" end)
    |> Map.new(fn [key, value] -> {key, URI.decode(value)} end)
  end
end
