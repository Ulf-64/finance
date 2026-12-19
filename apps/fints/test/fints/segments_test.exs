defmodule FinTS.SegmentsTest do
  use ExUnit.Case, async: true

  alias FinTS.Segments
  alias FinTS.Wire

  @fixture Path.join(__DIR__, "../fixtures/dialog_init.fints")

  describe "encode/1" do
    test "renders the segment header and a zero-padded message size" do
      segment = %{
        type: "HNHBK",
        number: 1,
        version: 3,
        fields: %{
          message_size: 42,
          hbci_version: 300,
          dialog_id: "0",
          message_number: 1
        }
      }

      assert {:ok, [["HNHBK", "1", "3"], "000000000042", "300", "0", "1"]} =
               Segments.encode(segment)
    end

    test "flattens groups, including nested groups" do
      segment = %{
        type: "HKIDN",
        number: 2,
        version: 2,
        fields: %{
          bank_identifier: %{country_identifier: "280", bank_code: "20041111"},
          customer_id: "9999999999",
          system_id: "0",
          system_id_status: "0"
        }
      }

      assert {:ok, [["HKIDN", "2", "2"], ["280", "20041111"], "9999999999", "0", "0"]} =
               Segments.encode(segment)
    end

    test "omits trailing optional fields but keeps the placeholders before them" do
      segment = %{
        type: "HNSHA",
        number: 4,
        version: 2,
        fields: %{
          security_reference: "9166926",
          user_defined_signature: %{pin: "12345"}
        }
      }

      assert {:ok, [["HNSHA", "4", "2"], "9166926", "", "12345"]} =
               Segments.encode(segment)
    end

    test "reports missing required fields" do
      segment = %{type: "HKEND", number: 1, version: 1, fields: %{}}

      assert {:error, {:missing_field, :dialog_id}} = Segments.encode(segment)
    end
  end

  describe "decode/1" do
    test "restores typed values from a recorded message" do
      {:ok, segments} = Wire.decode(File.read!(@fixture))
      hnvsk = Enum.find(segments, &match?([["HNVSK" | _] | _], &1))

      assert {:ok, decoded} = Segments.decode(hnvsk)
      assert decoded.type == "HNVSK"
      assert decoded.number == 998
      assert decoded.version == 3

      assert decoded.fields.security_profile == %{
               security_method: "PIN",
               security_method_version: 1
             }

      assert decoded.fields.security_identification_details.identifier ==
               "oIm3BlHv6mQBAADYgbPpp+kWrAQA"

      assert decoded.fields.security_datetime.date_time_type == "1"
      assert decoded.fields.security_datetime.date == nil

      assert decoded.fields.key_name.bank_identifier == %{
               country_identifier: "280",
               bank_code: "12345678"
             }
    end

    test "restores dates and times" do
      segment = %{
        type: "HNVSK",
        number: 998,
        version: 3,
        fields: %{
          security_profile: %{security_method: "PIN", security_method_version: 1},
          security_function: "998",
          security_role: "1",
          security_identification_details: %{identified_role: "1", identifier: "0"},
          security_datetime: %{
            date_time_type: "1",
            date: ~D[2026-11-20],
            time: ~T[12:34:56]
          },
          encryption_algorithm: %{
            usage_encryption: "2",
            operation_mode: "2",
            encryption_algorithm: "13",
            algorithm_parameter_value: <<0::64>>,
            algorithm_parameter_name: "5",
            algorithm_parameter_iv_name: "1"
          },
          key_name: %{
            bank_identifier: %{country_identifier: "280", bank_code: "20041111"},
            user_id: "user",
            key_type: "V",
            key_number: 0,
            key_version: 0
          },
          compression_function: "0"
        }
      }

      assert {:ok, raw} = Segments.encode(segment)
      assert {:ok, decoded} = Segments.decode(raw)
      assert decoded.fields.security_datetime.date == ~D[2026-11-20]
      assert decoded.fields.security_datetime.time == ~T[12:34:56]
    end

    test "is stable for encode, decode and encode again" do
      segment = %{
        type: "HNHBK",
        number: 1,
        version: 3,
        fields: %{
          message_size: 12,
          hbci_version: 300,
          dialog_id: "0",
          message_number: 1,
          reference_message: %{dialog_id: "0", message_number: 1}
        }
      }

      assert {:ok, raw} = Segments.encode(segment)
      assert {:ok, decoded} = Segments.decode(raw)
      assert {:ok, ^raw} = Segments.encode(decoded)
    end

    test "rejects unknown segments and invalid headers" do
      assert {:error, {:unknown_segment, "HIRMG", 2}} =
               Segments.decode([["HIRMG", "2", "2"], "0010", "", "ok"])

      assert {:error, {:invalid_segment, _}} = Segments.decode(["HNHBK"])
    end
  end
end
