defmodule Finance.AccountsTest do
  use Finance.DataCase, async: false

  alias Finance.Accounts
  alias Finance.TransactionsFixtures
  import Finance.BankingFixtures

  @valid_attrs %{
    name: "DKB Girokonto",
    iban: "DE89370400440532013000",
    bank: "DKB AG",
    balance: "1500.00"
  }

  describe "list_accounts/0" do
    test "returns [] when empty", %{scope: scope} do
      assert Accounts.list_accounts(scope) == []
    end

    test "annotates current_balance: balance + sum of all transactions when no balance_date",
         %{scope: scope} do
      {:ok, account} =
        Accounts.create_account(scope, %{@valid_attrs | balance: "1000.00"})

      TransactionsFixtures.transaction_fixture(scope, %{
        account_id: account.id,
        amount: "-100.00",
        purpose: "expense"
      })

      TransactionsFixtures.transaction_fixture(scope, %{
        account_id: account.id,
        amount: "250.50",
        purpose: "income"
      })

      [annotated] = Accounts.list_accounts(scope)
      # 1000 + (-100) + 250.50 = 1150.50
      assert Decimal.equal?(annotated.current_balance, Decimal.new("1150.50"))
    end

    test "balances keep currencies apart instead of adding them", %{scope: scope} do
      {:ok, account} =
        Accounts.create_account(
          scope,
          Map.merge(@valid_attrs, %{balance: "1000.00", currency: "EUR"})
        )

      TransactionsFixtures.transaction_fixture(scope, %{
        account_id: account.id,
        amount: "-100.00",
        currency: "EUR",
        purpose: "euro"
      })

      TransactionsFixtures.transaction_fixture(scope, %{
        account_id: account.id,
        amount: "-5.00",
        currency: "USD",
        purpose: "dollar"
      })

      [annotated] = Accounts.list_accounts(scope)

      assert annotated.balances == [
               {"EUR", Decimal.new("900.0")},
               {"USD", Decimal.new("-5.0")}
             ]

      assert Decimal.equal?(annotated.current_balance, Decimal.new("900.0"))
      assert annotated.transaction_count == 2
    end

    test "a foreign-currency account carries its own balance", %{scope: scope} do
      {:ok, account} =
        Accounts.create_account(
          scope,
          Map.merge(@valid_attrs, %{balance: "100.00", currency: "USD"})
        )

      TransactionsFixtures.transaction_fixture(scope, %{
        account_id: account.id,
        amount: "-10.00",
        currency: "USD",
        purpose: "dollar"
      })

      [annotated] = Accounts.list_accounts(scope)
      assert annotated.balances == [{"USD", Decimal.new("90.0")}]
      assert Decimal.equal?(annotated.current_balance, Decimal.new("90.0"))
    end

    test "split parents do not count in balance or transaction_count", %{scope: scope} do
      {:ok, account} =
        Accounts.create_account(scope, %{@valid_attrs | balance: "1000.00"})

      parent =
        TransactionsFixtures.transaction_fixture(scope, %{
          account_id: account.id,
          amount: "-100.00",
          purpose: "split"
        })

      {:ok, _} =
        Finance.Transactions.split_transaction(parent, %{"amount" => "30.00"})

      [annotated] = Accounts.list_accounts(scope)
      assert Decimal.equal?(annotated.current_balance, Decimal.new("900.00"))
      assert annotated.transaction_count == 2
    end

    test "current_balance only adds bookings dated after balance_date", %{scope: scope} do
      {:ok, account} =
        Accounts.create_account(
          scope,
          Map.merge(@valid_attrs, %{balance: "1000.00", balance_date: ~D[2026-05-15]})
        )

      # Before the cutoff — already reflected in the Saldo, must be ignored.
      TransactionsFixtures.transaction_fixture(scope, %{
        account_id: account.id,
        booking_date: ~D[2026-05-10],
        amount: "-100.00",
        purpose: "before"
      })

      # On the cutoff — counts as already reflected, must be ignored.
      TransactionsFixtures.transaction_fixture(scope, %{
        account_id: account.id,
        booking_date: ~D[2026-05-15],
        amount: "-30.00",
        purpose: "on-cutoff"
      })

      # After the cutoff — the only booking that moves the Saldo.
      TransactionsFixtures.transaction_fixture(scope, %{
        account_id: account.id,
        booking_date: ~D[2026-05-20],
        amount: "250.50",
        purpose: "after"
      })

      [annotated] = Accounts.list_accounts(scope)
      # 1000 + 250.50 = 1250.50 (the -100 and -30 are pre/on cutoff)
      assert Decimal.equal?(annotated.current_balance, Decimal.new("1250.50"))
      # transaction_count still reflects ALL attached bookings
      assert annotated.transaction_count == 3
    end

    test "current_balance equals balance when no transactions", %{scope: scope} do
      {:ok, _account} =
        Accounts.create_account(scope, %{@valid_attrs | balance: "500.00"})

      [annotated] = Accounts.list_accounts(scope)
      assert Decimal.equal?(annotated.current_balance, Decimal.new("500.00"))
    end

    test "orders by name and annotates transaction_count", %{scope: scope} do
      {:ok, a} =
        Accounts.create_account(scope, %{
          @valid_attrs
          | name: "Zweitkonto",
            iban: "DE16200411110123456703"
        })

      {:ok, b} = Accounts.create_account(scope, @valid_attrs)

      TransactionsFixtures.transaction_fixture(scope, %{account_id: a.id, purpose: "p1"})
      TransactionsFixtures.transaction_fixture(scope, %{account_id: a.id, purpose: "p2"})
      TransactionsFixtures.transaction_fixture(scope, %{account_id: b.id, purpose: "p3"})

      [first, second] = Accounts.list_accounts(scope)
      assert first.name == "DKB Girokonto"
      assert first.transaction_count == 1
      assert second.name == "Zweitkonto"
      assert second.transaction_count == 2
    end
  end

  describe "create_account/1" do
    test "creates with valid attrs", %{scope: scope} do
      assert {:ok, account} = Accounts.create_account(scope, @valid_attrs)
      assert account.name == "DKB Girokonto"
      assert account.iban == "DE89370400440532013000"
      assert Decimal.equal?(account.balance, Decimal.new("1500.00"))
    end

    test "normalizes IBAN: strips whitespace, uppercases", %{scope: scope} do
      assert {:ok, account} =
               Accounts.create_account(scope, %{
                 @valid_attrs
                 | iban: "de89 3704 0044 0532 0130 00"
               })

      assert account.iban == "DE89370400440532013000"
    end

    test "rejects missing name", %{scope: scope} do
      assert {:error, changeset} = Accounts.create_account(scope, %{@valid_attrs | name: nil})
      assert "can't be blank" in errors_on(changeset).name
    end

    test "rejects invalid IBAN format", %{scope: scope} do
      assert {:error, changeset} =
               Accounts.create_account(scope, %{@valid_attrs | iban: "not-an-iban"})

      assert Enum.any?(errors_on(changeset).iban, &String.contains?(&1, "IBAN"))
    end

    test "enforces IBAN uniqueness", %{scope: scope} do
      assert {:ok, _} = Accounts.create_account(scope, @valid_attrs)
      assert {:error, changeset} = Accounts.create_account(scope, @valid_attrs)
      assert "has already been taken" in errors_on(changeset).iban
    end

    test "balance defaults to 0 when not given", %{scope: scope} do
      attrs = Map.delete(@valid_attrs, :balance)
      assert {:ok, account} = Accounts.create_account(scope, attrs)
      assert Decimal.equal?(account.balance, Decimal.new(0))
    end

    test "creates a cash/offline account without an IBAN", %{scope: scope} do
      assert {:ok, account} =
               Accounts.create_account(scope, %{
                 name: "Bargeld",
                 type: "Bargeld"
               })

      assert is_nil(account.iban)
      assert account.type == "Bargeld"
    end

    test "persists owner, overdraft limit, closed flag, icon, sort and perspective",
         %{scope: scope} do
      attrs =
        Map.merge(@valid_attrs, %{
          type: "Kreditkarte",
          owner: "Max Mustermann",
          overdraft_limit: "500.00",
          closed: true,
          icon: "hero-credit-card",
          sort: 3,
          perspective: "Privat"
        })

      assert {:ok, account} = Accounts.create_account(scope, attrs)
      assert account.type == "Kreditkarte"
      assert account.owner == "Max Mustermann"
      assert Decimal.equal?(account.overdraft_limit, Decimal.new("500.00"))
      assert account.closed
      assert account.icon == "hero-credit-card"
      assert account.sort == 3
      assert account.perspective == "Privat"
    end
  end

  describe "list_accounts ordering" do
    test "orders by manual sort, then name", %{scope: scope} do
      {:ok, account} =
        Accounts.create_account(scope, %{
          @valid_attrs
          | name: "Zweites",
            iban: "DE16200411110123456703"
        })

      {:ok, _} = Accounts.update_account(account, %{sort: 2})
      {:ok, _} = Accounts.create_account(scope, %{name: "Bargeld", sort: 0})

      assert ["Bargeld", "Zweites"] = Enum.map(Accounts.list_accounts(scope), & &1.name)
    end
  end

  describe "update_account/2" do
    test "updates name and bank", %{scope: scope} do
      {:ok, account} = Accounts.create_account(scope, @valid_attrs)
      assert {:ok, updated} = Accounts.update_account(account, %{name: "Hauptkonto", bank: "ING"})
      assert updated.name == "Hauptkonto"
      assert updated.bank == "ING"
    end
  end

  describe "create_account/2 with existing transfers" do
    test "does not add bookings for transactions whose iban matches the new account",
         %{scope: scope} do
      {:ok, a} = Accounts.create_account(scope, %{name: "A", iban: "DE16200411110123456703"})

      TransactionsFixtures.transaction_fixture(scope, %{
        account_id: a.id,
        amount: "-400.00",
        iban: "DE80120300001234567066",
        purpose: "self-transfer"
      })

      {:ok, _b} = Accounts.create_account(scope, %{name: "B", iban: "DE80120300001234567066"})

      assert length(Finance.Repo.all(Finance.Transaction)) == 1
    end
  end

  describe "assign_unassigned_transactions/1" do
    test "assigns all transactions where account_id IS NULL to the given account",
         %{scope: scope} do
      {:ok, account} = Accounts.create_account(scope, @valid_attrs)

      # Mix of un-assigned (created without account_id) and already-assigned
      _t1 = TransactionsFixtures.transaction_fixture(scope, %{purpose: "orphan-1"})
      _t2 = TransactionsFixtures.transaction_fixture(scope, %{purpose: "orphan-2"})

      {:ok, other_account} =
        Accounts.create_account(scope, %{@valid_attrs | name: "X", iban: "DE16200411110123456703"})

      _t3 =
        TransactionsFixtures.transaction_fixture(scope, %{
          purpose: "owned",
          account_id: other_account.id
        })

      assert Accounts.count_unassigned_transactions(scope) == 2

      assert Accounts.assign_unassigned_transactions(scope, account) == 2
      assert Accounts.count_unassigned_transactions(scope) == 0

      # The previously-assigned transaction did NOT get re-assigned
      [updated_account, _x] = Accounts.list_accounts(scope) |> Enum.sort_by(& &1.name)
      assert updated_account.transaction_count == 2
    end

    test "returns 0 when there is nothing to assign", %{scope: scope} do
      {:ok, account} = Accounts.create_account(scope, @valid_attrs)
      assert Accounts.assign_unassigned_transactions(scope, account) == 0
    end
  end

  describe "delete_account/1" do
    test "deletes an account without attached transactions", %{scope: scope} do
      {:ok, account} = Accounts.create_account(scope, @valid_attrs)
      assert {:ok, _} = Accounts.delete_account(account)
      assert Accounts.list_accounts(scope) == []
    end

    test "removes the attached transactions with the account", %{scope: scope} do
      {:ok, account} = Accounts.create_account(scope, @valid_attrs)

      gone =
        TransactionsFixtures.transaction_fixture(scope, %{
          account_id: account.id,
          purpose: "gone"
        })

      kept = TransactionsFixtures.transaction_fixture(scope, %{purpose: "kept"})

      assert {:ok, _} = Accounts.delete_account(account)
      assert Accounts.list_accounts(scope) == []
      refute Repo.get(Finance.Transaction, gone.id)
      assert Repo.get(Finance.Transaction, kept.id)
    end

    test "removes the account's balance snapshots", %{scope: scope} do
      {:ok, account} = Accounts.create_account(scope, @valid_attrs)

      snapshot =
        Repo.insert!(%Finance.Banking.AccountBalance{
          account_id: account.id,
          balance: Decimal.new("1000.00"),
          captured_at: ~U[2026-01-01 00:00:00Z]
        })

      assert {:ok, _} = Accounts.delete_account(account)
      refute Repo.get(Finance.Banking.AccountBalance, snapshot.id)
    end

    test "removes the bank connection when the last account is gone", %{scope: scope} do
      connection =
        bank_connection_fixture(scope, %{provider: "hanseatic", aspsp_name: "Hanseatic Bank"})

      {:ok, account} = Accounts.create_account(scope, @valid_attrs)
      account = link_to_connection(account, connection)

      assert {:ok, _} = Accounts.delete_account(account)
      refute Repo.get(Finance.Banking.BankConnection, connection.id)
    end

    test "keeps the bank connection while another account still uses it", %{scope: scope} do
      connection = bank_connection_fixture(scope)

      {:ok, first} = Accounts.create_account(scope, @valid_attrs)

      {:ok, second} =
        Accounts.create_account(scope, %{
          name: "Zweitkonto",
          iban: "DE02120300000000202051"
        })

      link_to_connection(first, connection)
      link_to_connection(second, connection)

      assert {:ok, _} = Accounts.delete_account(first)
      assert Repo.get(Finance.Banking.BankConnection, connection.id)
    end

    test "broadcasts one bulk update for the removed transactions", %{scope: scope} do
      {:ok, account} = Accounts.create_account(scope, @valid_attrs)
      TransactionsFixtures.transaction_fixture(scope, %{account_id: account.id})
      TransactionsFixtures.transaction_fixture(scope, %{account_id: account.id})

      Finance.Transactions.subscribe(scope)
      assert {:ok, _} = Accounts.delete_account(account)
      assert_receive {:transactions_bulk_updated, 2}
    end

    test "does not broadcast when the account has no transactions", %{scope: scope} do
      {:ok, account} = Accounts.create_account(scope, @valid_attrs)

      Finance.Transactions.subscribe(scope)
      assert {:ok, _} = Accounts.delete_account(account)
      refute_receive {:transactions_bulk_updated, _}, 50
    end
  end

  import Finance.AccountsFixtures
  alias Finance.Accounts.{User, UserToken}

  describe "get_user_by_email/1" do
    test "does not return the user if the email does not exist" do
      refute Accounts.get_user_by_email("unknown@example.com")
    end

    test "returns the user if the email exists" do
      %{id: id} = user = user_fixture()
      assert %User{id: ^id} = Accounts.get_user_by_email(user.email)
    end
  end

  describe "get_user_by_email_and_password/2" do
    test "does not return the user if the email does not exist" do
      refute Accounts.get_user_by_email_and_password("unknown@example.com", "hello world!")
    end

    test "does not return the user if the password is not valid" do
      user = user_fixture() |> set_password()
      refute Accounts.get_user_by_email_and_password(user.email, "invalid")
    end

    test "returns the user if the email and password are valid" do
      %{id: id} = user = user_fixture() |> set_password()

      assert %User{id: ^id} =
               Accounts.get_user_by_email_and_password(user.email, valid_user_password())
    end
  end

  describe "get_user!/1" do
    test "raises if id is invalid" do
      assert_raise Ecto.NoResultsError, fn ->
        Accounts.get_user!(-1)
      end
    end

    test "returns the user with the given id" do
      %{id: id} = user = user_fixture()
      assert %User{id: ^id} = Accounts.get_user!(user.id)
    end
  end

  describe "register_user/1" do
    test "requires email to be set" do
      {:error, changeset} = Accounts.register_user(%{})

      assert %{email: ["can't be blank"]} = errors_on(changeset)
    end

    test "validates email when given" do
      {:error, changeset} = Accounts.register_user(%{email: "not valid"})

      assert %{email: ["must have the @ sign and no spaces"]} = errors_on(changeset)
    end

    test "validates maximum values for email for security" do
      too_long = String.duplicate("db", 100)
      {:error, changeset} = Accounts.register_user(%{email: too_long})
      assert "should be at most 160 character(s)" in errors_on(changeset).email
    end

    test "validates email uniqueness" do
      %{email: email} = user_fixture()
      {:error, changeset} = Accounts.register_user(%{email: email})
      assert "has already been taken" in errors_on(changeset).email

      # Now try with the uppercased email too, to check that email case is ignored.
      {:error, changeset} = Accounts.register_user(%{email: String.upcase(email)})
      assert "has already been taken" in errors_on(changeset).email
    end

    test "registers users without password" do
      email = unique_user_email()
      {:ok, user} = Accounts.register_user(valid_user_attributes(email: email))
      assert user.email == email
      assert is_nil(user.hashed_password)
      assert is_nil(user.confirmed_at)
      assert is_nil(user.password)
    end
  end

  describe "register_user_with_password/1" do
    test "requires email and password to be set" do
      {:error, changeset} = Accounts.register_user_with_password(%{})

      assert %{
               email: ["can't be blank"],
               password: ["can't be blank"]
             } = errors_on(changeset)
    end

    test "validates password length" do
      {:error, changeset} =
        Accounts.register_user_with_password(%{email: unique_user_email(), password: "short"})

      assert "should be at least 12 character(s)" in errors_on(changeset).password
    end

    test "creates a confirmed user with a usable password" do
      email = unique_user_email()

      {:ok, user} =
        Accounts.register_user_with_password(%{email: email, password: valid_user_password()})

      assert user.email == email
      assert user.confirmed_at
      assert is_nil(user.password)
      assert Accounts.get_user_by_email_and_password(email, valid_user_password())
    end
  end

  describe "sudo_mode?/2" do
    test "validates the authenticated_at time" do
      now = NaiveDateTime.utc_now()

      assert Accounts.sudo_mode?(%User{authenticated_at: NaiveDateTime.utc_now()})
      assert Accounts.sudo_mode?(%User{authenticated_at: NaiveDateTime.add(now, -19, :minute)})
      refute Accounts.sudo_mode?(%User{authenticated_at: NaiveDateTime.add(now, -21, :minute)})

      # minute override
      refute Accounts.sudo_mode?(
               %User{authenticated_at: NaiveDateTime.add(now, -11, :minute)},
               -10
             )

      # not authenticated
      refute Accounts.sudo_mode?(%User{})
    end
  end

  describe "change_user_email/3" do
    test "returns a user changeset" do
      assert %Ecto.Changeset{} = changeset = Accounts.change_user_email(%User{})
      assert changeset.required == [:email]
    end
  end

  describe "deliver_user_update_email_instructions/3" do
    setup do
      %{user: user_fixture()}
    end

    test "sends token through notification", %{user: user} do
      token =
        extract_user_token(fn url ->
          Accounts.deliver_user_update_email_instructions(user, "current@example.com", url)
        end)

      {:ok, token} = Base.url_decode64(token, padding: false)
      assert user_token = Repo.get_by(UserToken, token: :crypto.hash(:sha256, token))
      assert user_token.user_id == user.id
      assert user_token.sent_to == user.email
      assert user_token.context == "change:current@example.com"
    end
  end

  describe "update_user_email/2" do
    setup do
      user = unconfirmed_user_fixture()
      email = unique_user_email()

      token =
        extract_user_token(fn url ->
          Accounts.deliver_user_update_email_instructions(%{user | email: email}, user.email, url)
        end)

      %{user: user, token: token, email: email}
    end

    test "updates the email with a valid token", %{user: user, token: token, email: email} do
      assert {:ok, %{email: ^email}} = Accounts.update_user_email(user, token)
      changed_user = Repo.get!(User, user.id)
      assert changed_user.email != user.email
      assert changed_user.email == email
      refute Repo.get_by(UserToken, user_id: user.id)
    end

    test "does not update email with invalid token", %{user: user} do
      assert Accounts.update_user_email(user, "oops") ==
               {:error, :transaction_aborted}

      assert Repo.get!(User, user.id).email == user.email
      assert Repo.get_by(UserToken, user_id: user.id)
    end

    test "does not update email if user email changed", %{user: user, token: token} do
      assert Accounts.update_user_email(%{user | email: "current@example.com"}, token) ==
               {:error, :transaction_aborted}

      assert Repo.get!(User, user.id).email == user.email
      assert Repo.get_by(UserToken, user_id: user.id)
    end

    test "does not update email if token expired", %{user: user, token: token} do
      {1, nil} = Repo.update_all(UserToken, set: [inserted_at: ~N[2020-01-01 00:00:00]])

      assert Accounts.update_user_email(user, token) ==
               {:error, :transaction_aborted}

      assert Repo.get!(User, user.id).email == user.email
      assert Repo.get_by(UserToken, user_id: user.id)
    end
  end

  describe "change_user_password/3" do
    test "returns a user changeset" do
      assert %Ecto.Changeset{} = changeset = Accounts.change_user_password(%User{})
      assert changeset.required == [:password]
    end

    test "allows fields to be set" do
      changeset =
        Accounts.change_user_password(
          %User{},
          %{
            "password" => "new valid password"
          },
          hash_password: false
        )

      assert changeset.valid?
      assert get_change(changeset, :password) == "new valid password"
      assert is_nil(get_change(changeset, :hashed_password))
    end
  end

  describe "update_user_password/2" do
    setup do
      %{user: user_fixture()}
    end

    test "validates password", %{user: user} do
      {:error, changeset} =
        Accounts.update_user_password(user, %{
          password: "not valid",
          password_confirmation: "another"
        })

      assert %{
               password: ["should be at least 12 character(s)"],
               password_confirmation: ["does not match password"]
             } = errors_on(changeset)
    end

    test "validates maximum values for password for security", %{user: user} do
      too_long = String.duplicate("db", 100)

      {:error, changeset} =
        Accounts.update_user_password(user, %{password: too_long})

      assert "should be at most 72 character(s)" in errors_on(changeset).password
    end

    test "updates the password", %{user: user} do
      {:ok, {user, expired_tokens}} =
        Accounts.update_user_password(user, %{
          password: "new valid password"
        })

      assert expired_tokens == []
      assert is_nil(user.password)
      assert Accounts.get_user_by_email_and_password(user.email, "new valid password")
    end

    test "deletes all tokens for the given user", %{user: user} do
      _ = Accounts.generate_user_session_token(user)

      {:ok, {_, _}} =
        Accounts.update_user_password(user, %{
          password: "new valid password"
        })

      refute Repo.get_by(UserToken, user_id: user.id)
    end
  end

  describe "generate_user_session_token/1" do
    setup do
      %{user: user_fixture()}
    end

    test "generates a token", %{user: user} do
      token = Accounts.generate_user_session_token(user)
      assert user_token = Repo.get_by(UserToken, token: token)
      assert user_token.context == "session"
      assert user_token.authenticated_at != nil

      # Creating the same token for another user should fail
      assert_raise Ecto.ConstraintError, fn ->
        Repo.insert!(%UserToken{
          token: user_token.token,
          user_id: user_fixture().id,
          context: "session"
        })
      end
    end

    test "duplicates the authenticated_at of given user in new token", %{user: user} do
      user = %{user | authenticated_at: NaiveDateTime.add(NaiveDateTime.utc_now(:second), -3600)}
      token = Accounts.generate_user_session_token(user)
      assert user_token = Repo.get_by(UserToken, token: token)
      assert user_token.authenticated_at == user.authenticated_at
      assert NaiveDateTime.compare(user_token.inserted_at, user.authenticated_at) == :gt
    end
  end

  describe "get_user_by_session_token/1" do
    setup do
      user = user_fixture()
      token = Accounts.generate_user_session_token(user)
      %{user: user, token: token}
    end

    test "returns user by token", %{user: user, token: token} do
      assert {session_user, token_inserted_at} = Accounts.get_user_by_session_token(token)
      assert session_user.id == user.id
      assert session_user.authenticated_at != nil
      assert token_inserted_at != nil
    end

    test "does not return user for invalid token" do
      refute Accounts.get_user_by_session_token("oops")
    end

    test "does not return user for expired token", %{token: token} do
      dt = ~N[2020-01-01 00:00:00]
      {1, nil} = Repo.update_all(UserToken, set: [inserted_at: dt, authenticated_at: dt])
      refute Accounts.get_user_by_session_token(token)
    end
  end

  describe "delete_user_session_token/1" do
    test "deletes the token" do
      user = user_fixture()
      token = Accounts.generate_user_session_token(user)
      assert Accounts.delete_user_session_token(token) == :ok
      refute Accounts.get_user_by_session_token(token)
    end
  end

  describe "MCP tokens" do
    test "a created token resolves to its user and stores only the hash" do
      user = user_fixture()
      {token, user_token} = Accounts.create_mcp_token(user)

      assert Accounts.get_user_by_mcp_token(token).id == user.id
      assert user_token.context == "mcp"
      refute user_token.token == token
    end

    test "unknown and malformed tokens resolve to nil" do
      user = user_fixture()
      {token, _} = Accounts.create_mcp_token(user)

      refute Accounts.get_user_by_mcp_token(token <> "x")
      refute Accounts.get_user_by_mcp_token("not base64 !")
    end

    test "a session token is not accepted as MCP token" do
      user = user_fixture()

      session_token =
        user |> Accounts.generate_user_session_token() |> Base.url_encode64(padding: false)

      refute Accounts.get_user_by_mcp_token(session_token)
    end

    test "list and revoke only touch the user's own MCP tokens" do
      user = user_fixture()
      other = user_fixture()
      {token, user_token} = Accounts.create_mcp_token(user)
      {other_token, other_user_token} = Accounts.create_mcp_token(other)
      Accounts.generate_user_session_token(user)

      assert [%{id: id}] = Accounts.list_mcp_tokens(user)
      assert id == user_token.id

      Accounts.delete_mcp_token(user, other_user_token.id)
      assert Accounts.get_user_by_mcp_token(other_token)

      Accounts.delete_mcp_token(user, user_token.id)
      refute Accounts.get_user_by_mcp_token(token)
    end

    test "a token is read-only unless created with write access" do
      user = user_fixture()
      {read_token, _} = Accounts.create_mcp_token(user)
      {write_token, write_user_token} = Accounts.create_mcp_token(user, write: true)

      assert {:ok, %{id: id}, false} = Accounts.verify_mcp_token(read_token)
      assert id == user.id
      assert {:ok, %{id: ^id}, true} = Accounts.verify_mcp_token(write_token)
      assert Accounts.mcp_write_token?(write_user_token)
      assert length(Accounts.list_mcp_tokens(user)) == 2

      Accounts.delete_mcp_token(user, write_user_token.id)
      assert Accounts.verify_mcp_token(write_token) == :error
    end
  end

  describe "inspect/2 for the User module" do
    test "does not include password" do
      refute inspect(%User{password: "123456"}) =~ "password: \"123456\""
    end
  end

  # `create_account/2` casts only user-supplied fields, so the provider link is
  # set here the way the banking sync does it.
  defp link_to_connection(account, connection) do
    account
    |> Ecto.Changeset.change(bank_connection_id: connection.id)
    |> Repo.update!()
  end
end
