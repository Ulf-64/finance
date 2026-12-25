defmodule Finance.Repo.Migrations.RenameStrikeConnection do
  use Ecto.Migration

  # The Strike connection is now named "Strike.me". LedgerImport looks the
  # connection up by provider and name, so existing rows are renamed to keep
  # the next sync from creating a second connection with duplicate accounts.
  def up do
    execute("""
    UPDATE accounts
    SET bank = 'Strike.me',
        name = replace(name, 'Strike Wallet ', 'Strike.me Wallet ')
    WHERE bank_connection_id IN
      (SELECT id FROM bank_connections WHERE provider = 'strike' AND aspsp_name = 'Strike')
    """)

    execute("""
    UPDATE bank_connections SET aspsp_name = 'Strike.me'
    WHERE provider = 'strike' AND aspsp_name = 'Strike'
    """)
  end

  def down do
    execute("""
    UPDATE accounts
    SET bank = 'Strike',
        name = replace(name, 'Strike.me Wallet ', 'Strike Wallet ')
    WHERE bank_connection_id IN
      (SELECT id FROM bank_connections WHERE provider = 'strike' AND aspsp_name = 'Strike.me')
    """)

    execute("""
    UPDATE bank_connections SET aspsp_name = 'Strike'
    WHERE provider = 'strike' AND aspsp_name = 'Strike.me'
    """)
  end
end
