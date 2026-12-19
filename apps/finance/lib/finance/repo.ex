defmodule Finance.Repo do
  use Ecto.Repo,
    otp_app: :finance,
    adapter: Ecto.Adapters.SQLite3

  @impl true
  def init(_type, config) do
    case Keyword.get(config, :key_file) do
      nil ->
        {:ok, config}

      path ->
        unless Finance.Database.cipher_available?() do
          raise """
          DATABASE_KEY_FILE is set, but this exqlite build was compiled without
          SQLCipher. Rebuild exqlite against SQLCipher before enabling database
          encryption (see docs/database.md).
          """
        end

        key = Finance.Database.read_or_create_key!(path)

        {:ok, Keyword.put(config, :key, Finance.Database.key_pragma_value(key))}
    end
  end
end
