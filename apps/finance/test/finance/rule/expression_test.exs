defmodule Finance.Rule.ExpressionTest do
  use ExUnit.Case, async: true

  alias Finance.Account
  alias Finance.Rule.Expression
  alias Finance.Transaction

  defp tx(attrs), do: struct(%Transaction{account: nil}, attrs)

  defp hits?(source, attrs) do
    {:ok, ast} = Expression.parse(source)
    Expression.matches?(ast, tx(attrs))
  end

  describe "plain words" do
    test "match whole words in payee, payer or purpose, case-insensitive" do
      assert hits?("rewe", payee: "REWE Markt GmbH")
      assert hits?("Rewe", payer: "rewe")
      assert hits?("miete", purpose: "Miete Mai 2026")
      refute hits?("rewe", payee: "Rewemarkt")
      refute hits?("rewe", notes: "rewe")
    end

    test "umlauts are folded to ae/oe/ue on both sides" do
      assert hits?("Bäcker", payee: "BAECKER KRAUS")
      assert hits?("baecker", payee: "Bäcker Kraus")
      assert hits?("Strasse", purpose: "Lange Straße 1")
    end

    test "* matches word parts, ? a single character" do
      assert hits?("Blumen*", payee: "Blumenerde Meier")
      assert hits?("*praxis", payee: "Zahnarztpraxis Dr. X")
      assert hits?("*AMZN*", purpose: "AMZN Mktp DE")
      assert hits?("M?ier", payee: "Maier")
      refute hits?("M?ier", payee: "Mier")
      refute hits?("Blumen*", payee: "Topfblumen")
    end

    test "words with punctuation are matched against whitespace-separated words" do
      assert hits?("EC-Karte", purpose: "EC-Karte 12.05.")
      refute hits?("EC-Karte", purpose: "EC Karte")
      assert hits?("*VANG.FTSE*", purpose: "01VANG.FTSE A.-WO.U.ETF")
      assert hits?("SPK.*", payee: "SPK.MUELHEIM")
    end

    test "quoted phrases match consecutive words" do
      assert hits?(~s("Bahn AG"), payee: "DB Fernverkehr Bahn AG")
      refute hits?(~s("Bahn AG"), payee: "AG der Bahn")
      assert hits?(~s("*Zap Solutions*"), payee: "Zap Solutions Europe Sp. z.o.o")
      assert hits?(~s("Abschluss Zinsen"), purpose: "Abschluss  Zinsen Kto 1")
    end

    test "quoted strings support escaped quotes" do
      assert hits?(~S("Café \"Zur Post\""), payee: ~s(Café "Zur Post"))
    end

    test "nil fields never match" do
      refute hits?("rewe", payee: nil, payer: nil, purpose: nil)
    end
  end

  describe "field keys" do
    test "name: searches payee and payer" do
      assert hits?("name:Telekom", payee: "Telekom Deutschland")
      assert hits?("name:Telekom", payer: "Telekom Deutschland")
      refute hits?("name:Telekom", purpose: "Telekom")
    end

    test "payee: and payer: search a single field" do
      assert hits?("payee:Hinrichs", payee: "Jonas Hinrichs", payer: "x")
      refute hits?("payee:Hinrichs", payee: "x", payer: "Jonas Hinrichs")
      assert hits?("payer:Hinrichs", payee: "x", payer: "Jonas Hinrichs")
    end

    test "purpose:, comment:, booking_text:, reference:, mandate:" do
      assert hits?("purpose:Miete", purpose: "Miete Mai")
      assert hits?("comment:urlaub", notes: "Urlaub Italien")
      assert hits?("booking_text:Lastschrift", transaction_type: "SEPA-Lastschrift")
      refute hits?("booking_text:Lastschrift", transaction_type: "Überweisung")
      assert hits?("reference:E2E-4711", end_to_end_reference: "E2E-4711")
      assert hits?("mandate:M-12345", mandate_reference: "M-12345")
    end

    test "account-like keys compare the whole value, ignoring spaces" do
      assert hits?("remote_account:DE89370400440532013000", iban: "DE89 3704 0044 0532 0130 00")
      assert hits?("remote_account:DE89*", iban: "DE89370400440532013000")
      refute hits?("remote_account:DE89", iban: "DE89370400440532013000")
      assert hits?("creditor_id:DE98ZZZ09999999999", creditor_id: "DE98ZZZ09999999999")
      assert hits?("currency:usd", currency: "USD")
    end

    test "local_account: uses the IBAN of the booking's own account" do
      account = %Account{iban: "DE16200411110123456703"}
      {:ok, ast} = Expression.parse("local_account:DE16200411110123456703")
      assert Expression.matches?(ast, tx(account: account))
      refute Expression.matches?(ast, tx(account: %Account{iban: "DE00"}))
      refute Expression.matches?(ast, tx(account: nil))
    end

    test "local_account: also matches the own account's name" do
      account = %Account{iban: "DE16200411110123456703", name: "Tagesgeld DKB"}

      for source <- [
            "local_account:*Tagesgeld*",
            "local_account:tagesgelddkb",
            ~s(local_account:"Tagesgeld DKB")
          ] do
        {:ok, ast} = Expression.parse(source)
        assert Expression.matches?(ast, tx(account: account)), source
      end

      {:ok, ast} = Expression.parse("local_account:Tagesgeld")
      refute Expression.matches?(ast, tx(account: account))
      refute Expression.matches?(ast, tx(account: %Account{iban: "DE00", name: "Girokonto"}))
    end

    test "a quoted value after a key" do
      assert hits?(~s(name:"Bahn AG"), payee: "Bahn AG")
      refute hits?(~s(name:"Bahn AG"), purpose: "Bahn AG")
    end

    test "an unknown key is treated as a plain word" do
      assert hits?("Kto:123", purpose: "Kto:123")
    end
  end

  describe "regular expressions" do
    test "bare regex searches payee, payer and purpose, case-insensitive" do
      assert hits?("/GA NR[0-9]{8}/", purpose: "Zahlung GA NR12345678")
      assert hits?("/ga nr[0-9]{8}/", purpose: "GA NR12345678")
      refute hits?("/GA NR[0-9]{8}/", purpose: "GA NR1234")
    end

    test "regex after a key is limited to that field" do
      assert hits?("payee:/^STAR/", payee: "STAR Tankstelle")
      refute hits?("payee:/^STAR/", payee: "Kino Star")
    end

    test "escaped slashes inside a regex" do
      assert hits?(~S(/08\/15/), purpose: "Rechnung 08/15")
    end

    test "an escaped backslash right before the closing slash" do
      assert hits?("/a\\\\/", purpose: "a\\")
    end
  end

  describe "amount" do
    test "all comparison operators" do
      assert hits?("amount>0", amount: Decimal.new("1"))
      refute hits?("amount>0", amount: Decimal.new("0"))
      assert hits?("amount>=0", amount: Decimal.new("0"))
      assert hits?("amount<-50", amount: Decimal.new("-60"))
      assert hits?("amount<=-50", amount: Decimal.new("-50"))
      assert hits?("amount=10", amount: Decimal.new("10.00"))
      assert hits?("amount==10", amount: Decimal.new("10"))
      assert hits?("amount!=10", amount: Decimal.new("11"))
    end

    test "decimal comma, dot and spaces around the operator" do
      assert hits?("amount>0,00", amount: Decimal.new("0.01"))
      assert hits?("amount < -49.99", amount: Decimal.new("-50"))
    end

    test "nil amount never matches" do
      refute hits?("amount<0", amount: nil)
    end
  end

  describe "boolean operators" do
    test "implicit AND between terms" do
      assert hits?("rewe miete", payee: "REWE", purpose: "Miete")
      refute hits?("rewe miete", payee: "REWE", purpose: "Einkauf")
    end

    test "AND, OR, NOT and brackets" do
      assert hits?(~s("Lohn" OR "Gehalt"), purpose: "Gehalt Mai")
      assert hits?(~s|"EC-Karte" AND (NOT "Barauszahlung")|, purpose: "EC-Karte Edeka")
      refute hits?(~s|"EC-Karte" AND (NOT "Barauszahlung")|, purpose: "EC-Karte Barauszahlung")
    end

    test "AND binds tighter than OR" do
      # a OR (b AND c)
      assert hits?("aaa OR bbb AND ccc", purpose: "aaa")
      refute hits?("aaa OR bbb AND ccc", purpose: "bbb")
      assert hits?("(aaa OR bbb) AND ccc", purpose: "bbb ccc")
      refute hits?("(aaa OR bbb) AND ccc", purpose: "bbb")
    end

    test "NOT binds tightest" do
      assert hits?("NOT aaa bbb", purpose: "bbb")
      refute hits?("NOT aaa bbb", purpose: "aaa bbb")
    end

    test "the documented MoneyMoney example" do
      source =
        ~s(name:"Bahn AG" AND remote_account:"DE40900900424711951501" AND NOT purpose:"Abrechnung")

      base = [payee: "Bahn AG", iban: "DE40900900424711951501"]
      assert hits?(source, base ++ [purpose: "Ticket"])
      refute hits?(source, base ++ [purpose: "Abrechnung 05"])
    end

    test "lowercase and/or/not are plain words" do
      assert hits?("rewe and", payee: "rewe and co")
      refute hits?("rewe or", payee: "rewe")
    end
  end

  describe "parse errors" do
    test "report a readable message" do
      assert {:error, _} = Expression.parse("")
      assert {:error, _} = Expression.parse("   ")
      assert {:error, _} = Expression.parse("(rewe")
      assert {:error, _} = Expression.parse("rewe)")
      assert {:error, _} = Expression.parse(~s("rewe))
      assert {:error, _} = Expression.parse("/rewe")
      assert {:error, _} = Expression.parse("/[/")
      assert {:error, _} = Expression.parse("rewe AND")
      assert {:error, _} = Expression.parse("OR rewe")
      assert {:error, _} = Expression.parse("NOT")
      assert {:error, _} = Expression.parse("amount>abc")
      assert {:error, _} = Expression.parse("name:")
      assert {:error, _} = Expression.parse(~s(""))
    end

    test "messages are German strings" do
      assert {:error, msg} = Expression.parse("(rewe")
      assert is_binary(msg)
    end
  end
end
