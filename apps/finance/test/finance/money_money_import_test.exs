defmodule Finance.MoneyMoneyImportTest do
  use Finance.DataCase, async: false

  import Ecto.Query

  alias Finance.Account
  alias Finance.Depot
  alias Finance.Holding
  alias Finance.MoneyMoney
  alias Finance.Repo
  alias Finance.Transaction
  alias Finance.TransactionGroup

  setup do
    user = Finance.AccountsFixtures.user_fixture()
    %{user: user}
  end

  defp import_plist(binary, user), do: MoneyMoney.import(binary, user_id: user.id)

  describe "transaction export" do
    @tag :tmp_dir
    test "imports the fields the CSV export drops", %{user: user} do
      plist = """
      <?xml version="1.0" encoding="UTF-8"?>
      <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
      <plist version="1.0">
      <dict>
        <key>transactions</key>
        <array>
          <dict>
            <key>id</key><integer>8534</integer>
            <key>bookingDate</key><date>2026-01-05T00:00:00Z</date>
            <key>valueDate</key><date>2026-01-06T00:00:00Z</date>
            <key>amount</key><real>-42.5</real>
            <key>currency</key><string>EUR</string>
            <key>name</key><string>REWE Markt GmbH</string>
            <key>purpose</key><string>Wocheneinkauf</string>
            <key>accountNumber</key><string>DE89370400440532013000</string>
            <key>bookingText</key><string>Kartenzahlung</string>
            <key>comment</key><string>Notiz aus MoneyMoney</string>
            <key>category</key><string>Lebensmittel</string>
            <key>endToEndReference</key><string>E2E-1</string>
            <key>mandateReference</key><string>M-1</string>
            <key>creditorId</key><string>DE98ZZZ09999999999</string>
            <key>purposeCode</key><string>SALA</string>
            <key>booked</key><true/>
            <key>checkmark</key><true/>
          </dict>
          <dict>
            <key>id</key><integer>8535</integer>
            <key>bookingDate</key><date>2026-01-07T00:00:00Z</date>
            <key>amount</key><real>2500.0</real>
            <key>currency</key><string>EUR</string>
            <key>name</key><string>Arbeitgeber AG</string>
            <key>purpose</key><string>Gehalt Januar</string>
            <key>category</key><string>Privatkonten\\Gehalt</string>
            <key>booked</key><false/>
          </dict>
        </array>
      </dict>
      </plist>
      """

      assert %{imported: 2, skipped: 0, errors: [], format: :moneymoney} =
               import_plist(plist, user)

      expense = Repo.get_by!(Transaction, user_id: user.id, external_id: "moneymoney:8534")
      assert expense.booking_date == ~D[2026-01-05]
      assert expense.value_date == ~D[2026-01-06]
      assert expense.amount == Decimal.new("-42.5")
      assert expense.payee == "REWE Markt GmbH"
      assert is_nil(expense.payer)
      assert expense.status == "BOOK"
      assert expense.notes == "Notiz aus MoneyMoney"
      assert expense.transaction_type == "Kartenzahlung"
      assert expense.end_to_end_reference == "E2E-1"
      assert expense.mandate_reference == "M-1"
      assert expense.creditor_id == "DE98ZZZ09999999999"
      assert expense.purpose_code == "SALA"
      assert expense.category_source == "import"
      assert expense.checked
      assert expense.raw["id"] == 8534

      salary = Repo.get_by!(Transaction, user_id: user.id, external_id: "moneymoney:8535")
      assert salary.payer == "Arbeitgeber AG"
      assert salary.status == "PDNG"
      # No checkmark key in the export → unchecked.
      refute salary.checked

      # A nested MoneyMoney category lands in a category group.
      gehalt = Repo.get_by!(TransactionGroup, user_id: user.id, name: "Gehalt")
      assert salary.group_id == gehalt.id

      assert Repo.get!(Finance.CategoryGroup, gehalt.category_group_id).name ==
               "Privatkonten"

      assert expense.group_id ==
               Repo.get_by!(TransactionGroup, user_id: user.id, name: "Lebensmittel").id
    end

    test "a repeated import skips the rows it already wrote", %{user: user} do
      plist = """
      <?xml version="1.0" encoding="UTF-8"?>
      <plist version="1.0">
      <dict>
        <key>transactions</key>
        <array>
          <dict>
            <key>id</key><integer>1</integer>
            <key>bookingDate</key><date>2026-02-01T00:00:00Z</date>
            <key>amount</key><real>-10</real>
            <key>name</key><string>Bäcker</string>
          </dict>
        </array>
      </dict>
      </plist>
      """

      assert %{imported: 1} = import_plist(plist, user)
      assert %{imported: 0, skipped: 1} = import_plist(plist, user)
      assert Repo.aggregate(from(t in Transaction, where: t.user_id == ^user.id), :count) == 1
    end
  end

  describe "account export" do
    test "creates accounts with balance and date, skips groups and portfolio accounts", %{
      user: user
    } do
      plist = """
      <?xml version="1.0" encoding="UTF-8"?>
      <plist version="1.0">
      <array>
        <dict>
          <key>uuid</key><string>acc-1</string>
          <key>name</key><string>Girokonto</string>
          <key>accountNumber</key><string>1234567890</string>
          <key>iban</key><string>DE89370400440532013000</string>
          <key>bic</key><string>COBADEFFXXX</string>
          <key>currency</key><string>EUR</string>
          <key>bankCode</key><string>37040044</string>
          <key>type</key><string>Girokonto</string>
          <key>balance</key><array><array><real>-1200.5</real><string>EUR</string></array></array>
          <key>balanceDate</key><date>2026-01-31T00:00:00Z</date>
          <key>group</key><false/>
          <key>portfolio</key><false/>
        </dict>
        <dict>
          <key>uuid</key><string>group-1</string>
          <key>name</key><string>Alle Konten</string>
          <key>group</key><true/>
          <key>portfolio</key><false/>
          <key>balance</key><array/>
        </dict>
        <dict>
          <key>uuid</key><string>depot-1</string>
          <key>name</key><string>Depot</string>
          <key>group</key><false/>
          <key>portfolio</key><true/>
          <key>balance</key><array/>
        </dict>
      </array>
      </plist>
      """

      assert %{imported: 1, errors: [], format: :moneymoney_accounts} = import_plist(plist, user)

      account = Repo.get_by!(Account, user_id: user.id, iban: "DE89370400440532013000")
      assert account.name == "Girokonto"
      assert account.bank == "COBADEFFXXX"
      assert account.balance == Decimal.new("-1200.5")
      assert account.balance_date == ~D[2026-01-31]
      assert account.currency == "EUR"

      assert Repo.aggregate(from(a in Account, where: a.user_id == ^user.id), :count) == 1
    end

    test "rebuilds the group tree from the indentation", %{user: user} do
      plist = """
      <?xml version="1.0" encoding="UTF-8"?>
      <plist version="1.0">
      <array>
        <dict>
          <key>name</key><string>Privat</string>
          <key>indentation</key><integer>0</integer>
          <key>group</key><true/>
          <key>portfolio</key><false/>
          <key>balance</key><array/>
        </dict>
        <dict>
          <key>name</key><string>Banken</string>
          <key>indentation</key><integer>1</integer>
          <key>group</key><true/>
          <key>portfolio</key><false/>
          <key>balance</key><array/>
        </dict>
        <dict>
          <key>uuid</key><string>acc-1</string>
          <key>name</key><string>Girokonto</string>
          <key>iban</key><string>DE89370400440532013000</string>
          <key>indentation</key><integer>2</integer>
          <key>group</key><false/>
          <key>portfolio</key><false/>
        </dict>
        <dict>
          <key>uuid</key><string>acc-2</string>
          <key>name</key><string>Bargeld</string>
          <key>indentation</key><integer>1</integer>
          <key>group</key><false/>
          <key>portfolio</key><false/>
        </dict>
        <dict>
          <key>name</key><string>Nur Depots</string>
          <key>indentation</key><integer>0</integer>
          <key>group</key><true/>
          <key>portfolio</key><false/>
          <key>balance</key><array/>
        </dict>
        <dict>
          <key>uuid</key><string>depot-1</string>
          <key>name</key><string>Depot</string>
          <key>indentation</key><integer>1</integer>
          <key>group</key><false/>
          <key>portfolio</key><true/>
        </dict>
        <dict>
          <key>uuid</key><string>acc-3</string>
          <key>name</key><string>Kreditkarte</string>
          <key>indentation</key><integer>0</integer>
          <key>group</key><false/>
          <key>portfolio</key><false/>
        </dict>
      </array>
      </plist>
      """

      assert %{imported: 3, errors: []} = import_plist(plist, user)

      giro = Repo.get_by!(Account, user_id: user.id, name: "Girokonto")
      banken = Repo.get!(Finance.AccountGroup, giro.account_group_id)
      assert banken.name == "Banken"
      assert Repo.get!(Finance.AccountGroup, banken.parent_id).name == "Privat"

      bargeld = Repo.get_by!(Account, user_id: user.id, name: "Bargeld")
      assert bargeld.account_group_id == banken.parent_id

      assert is_nil(Repo.get_by!(Account, user_id: user.id, name: "Kreditkarte").account_group_id)

      # A group holding only portfolio accounts is not created.
      refute Repo.get_by(Finance.AccountGroup, user_id: user.id, name: "Nur Depots")
    end
  end

  describe "portfolio export" do
    test "creates the depot and its holdings", %{user: user} do
      plist = """
      <?xml version="1.0" encoding="UTF-8"?>
      <plist version="1.0">
      <dict>
        <key>securities</key>
        <array>
          <dict>
            <key>uuid</key><string>sec-1</string>
            <key>name</key><string>iShares Core MSCI World</string>
            <key>isin</key><string>IE00B4L5Y983</string>
            <key>symbol</key><string>IWDA</string>
            <key>quantity</key><real>10</real>
            <key>accountUuid</key><string>depot-1</string>
            <key>accountName</key><string>Depot bei comdirect</string>
            <key>marketPrice</key><real>85.2</real>
            <key>currency</key><string>EUR</string>
            <key>purchasePrice</key><real>70.1</real>
            <key>assetClass</key><string>ETFs</string>
          </dict>
        </array>
      </dict>
      </plist>
      """

      assert %{imported: 1, errors: [], format: :moneymoney_portfolio} = import_plist(plist, user)

      depot = Repo.get_by!(Depot, user_id: user.id, name: "Depot bei comdirect")
      holding = Repo.get_by!(Holding, depot_id: depot.id)
      assert holding.name == "iShares Core MSCI World"
      assert holding.isin == "IE00B4L5Y983"
      assert holding.type == "ETF"
      assert holding.quantity == Decimal.new("10")
      assert holding.current_price == Decimal.new("85.2")
      assert holding.purchase_price == Decimal.new("70.1")
    end
  end

  describe "category export" do
    test "carries monthly budgets over as the group limit", %{user: user} do
      plist = """
      <?xml version="1.0" encoding="UTF-8"?>
      <plist version="1.0">
      <array>
        <dict>
          <key>uuid</key><string>cat-1</string>
          <key>name</key><string>Lebensmittel</string>
          <key>budget</key>
          <dict>
            <key>amount</key><real>450</real>
            <key>available</key><real>120</real>
            <key>period</key><string>monthly</string>
          </dict>
          <key>indentation</key><integer>1</integer>
          <key>group</key><false/>
        </dict>
        <dict>
          <key>uuid</key><string>cat-2</string>
          <key>name</key><string>Ohne Budget</string>
          <key>budget</key><dict/>
          <key>indentation</key><integer>1</integer>
          <key>group</key><false/>
        </dict>
      </array>
      </plist>
      """

      assert %{imported: 1, errors: []} = import_plist(plist, user)

      group = Repo.get_by!(TransactionGroup, user_id: user.id, name: "Lebensmittel")
      assert group.budget_amount == Decimal.new("450")
      assert group.budget_interval == "monthly"
      refute Repo.get_by(TransactionGroup, user_id: user.id, name: "Ohne Budget")
    end

    test "carries the budget period over", %{user: user} do
      plist = """
      <?xml version="1.0" encoding="UTF-8"?>
      <plist version="1.0">
      <array>
        <dict>
          <key>name</key><string>Versicherung</string>
          <key>budget</key>
          <dict>
            <key>amount</key><real>1200</real>
            <key>period</key><string>yearly</string>
          </dict>
          <key>indentation</key><integer>0</integer>
          <key>group</key><false/>
        </dict>
      </array>
      </plist>
      """

      assert %{imported: 1, errors: []} = import_plist(plist, user)

      group = Repo.get_by!(TransactionGroup, user_id: user.id, name: "Versicherung")
      assert group.budget_amount == Decimal.new("1200")
      assert group.budget_interval == "yearly"
    end

    test "rebuilds the group tree from the indentation", %{user: user} do
      plist = """
      <?xml version="1.0" encoding="UTF-8"?>
      <plist version="1.0">
      <array>
        <dict>
          <key>name</key><string>Privat</string>
          <key>indentation</key><integer>0</integer>
          <key>group</key><true/>
        </dict>
        <dict>
          <key>name</key><string>Auto</string>
          <key>indentation</key><integer>1</integer>
          <key>group</key><true/>
        </dict>
        <dict>
          <key>name</key><string>Tanken</string>
          <key>budget</key>
          <dict>
            <key>amount</key><real>120</real>
            <key>period</key><string>monthly</string>
          </dict>
          <key>indentation</key><integer>2</integer>
          <key>group</key><false/>
        </dict>
        <dict>
          <key>name</key><string>Kino</string>
          <key>budget</key>
          <dict>
            <key>amount</key><real>30</real>
            <key>period</key><string>monthly</string>
          </dict>
          <key>indentation</key><integer>1</integer>
          <key>group</key><false/>
        </dict>
      </array>
      </plist>
      """

      assert %{imported: 2, errors: []} = import_plist(plist, user)

      tanken = Repo.get_by!(TransactionGroup, user_id: user.id, name: "Tanken")
      auto = Repo.get!(Finance.CategoryGroup, tanken.category_group_id)
      assert auto.name == "Auto"
      assert Repo.get!(Finance.CategoryGroup, auto.parent_id).name == "Privat"

      kino = Repo.get_by!(TransactionGroup, user_id: user.id, name: "Kino")
      assert kino.category_group_id == auto.parent_id
    end
  end
end
