defmodule FinTS.WireTest do
  use ExUnit.Case, async: true

  alias FinTS.Wire

  @fixture Path.join(__DIR__, "../fixtures/dialog_init.fints")

  describe "round trips" do
    test "a recorded message is byte-identical after decoding and encoding" do
      message = File.read!(@fixture)

      assert {:ok, decoded} = Wire.decode(message)
      assert Wire.encode(decoded) == message
    end

    test "arbitrary segments survive an encode/decode round trip" do
      :rand.seed(:exsss, {101, 102, 103})

      for _ <- 1..300 do
        message = for _ <- 1..:rand.uniform(3), do: random_segment()

        encoded = Wire.encode(message)

        assert {:ok, decoded} = Wire.decode(encoded)
        assert decoded == message
      end
    end
  end

  describe "escaping" do
    test "escapes every separator character" do
      segment = [["HKXXX", "1", "1"], "a?b+c:d'e@f"]

      assert Wire.encode([segment]) == "HKXXX:1:1+a??b?+c?:d?'e?@f'"

      assert {:ok, [[["HKXXX", "1", "1"], "a?b+c:d'e@f"]]} =
               Wire.decode(Wire.encode([segment]))
    end

    test "keeps binary data unescaped and restores it byte for byte" do
      data = <<0, ?+, ?', ?:, ?@, ??, 255>>
      encoded = Wire.encode([[["HKXXX", "1", "1"], {:binary, data}]])

      assert encoded == "HKXXX:1:1+@7@" <> data <> "'"
      assert {:ok, [[["HKXXX", "1", "1"], {:binary, ^data}]]} = Wire.decode(encoded)
    end

    test "preserves empty elements and empty segments" do
      message = [[["HKXXX", "1", "1"], "", "a", "", ["a", ""]], []]

      assert {:ok, ^message} = message |> Wire.encode() |> Wire.decode()
    end
  end

  describe "decoding" do
    test "splits segments, groups and binary data" do
      message = File.read!(@fixture)

      assert {:ok, segments} = Wire.decode(message)
      assert [["HNHBK", "1", "3"] | _] = hd(segments)

      hnvsk = Enum.find(segments, &match?([["HNVSK" | _] | _], &1))
      assert ["HNVSK", "998", "3"] = hd(hnvsk)

      hnvds = Enum.find(segments, &match?([["HNVSD" | _] | _], &1))
      assert [["HNVSD", "999", "1"], {:binary, inner}] = hnvds
      assert String.starts_with?(inner, "HNSHK:2:4+")
      assert {:ok, inner_segments} = Wire.decode(inner)

      assert Enum.map(inner_segments, fn segment -> segment |> hd() |> hd() end) ==
               ["HNSHK", "HIRMG", "HNSHA"]
    end

    test "rejects malformed input" do
      assert {:error, "invalid escape sequence"} = Wire.decode("X:1:1+a?b'")
      assert {:error, "dangling escape"} = Wire.decode("X:1:1+a?")
      assert {:error, "unterminated segment"} = Wire.decode("X:1:1+a")
      assert {:error, "binary data truncated"} = Wire.decode("X:1:1+@5@ab'")
      assert {:error, "invalid binary length"} = Wire.decode("X:1:1+@x@ab'")
    end
  end

  defp random_segment do
    case :rand.uniform(5) do
      1 -> []
      _count -> for _ <- 1..:rand.uniform(4), do: random_element()
    end
  end

  defp random_element do
    case :rand.uniform(10) do
      n when n <= 5 -> random_text()
      n when n <= 7 -> {:binary, random_bytes()}
      _group -> for _ <- 1..(:rand.uniform(3) + 1), do: random_scalar()
    end
  end

  defp random_scalar do
    if :rand.uniform(2) == 1, do: random_text(), else: {:binary, random_bytes()}
  end

  defp random_text do
    for _ <- 1..:rand.uniform(8), into: "", do: <<random_char()>>
  end

  defp random_char do
    case :rand.uniform(10) do
      n when n <= 2 -> Enum.at([?+, ?:, ?', ?@, ??], :rand.uniform(5) - 1)
      _other -> :rand.uniform(94) + 32
    end
  end

  defp random_bytes do
    case :rand.uniform(8) - 1 do
      0 -> ""
      count -> for _ <- 1..count, into: "", do: <<:rand.uniform(256) - 1>>
    end
  end
end
