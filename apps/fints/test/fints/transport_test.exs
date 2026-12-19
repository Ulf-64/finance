defmodule FinTS.TransportTest do
  use ExUnit.Case, async: true

  alias FinTS.Transport

  describe "Req transport" do
    # The PIN travels in clear text inside the message, so a plain HTTP
    # endpoint must be refused before any request is sent.
    test "refuses non-HTTPS endpoints" do
      for url <- ["http://bank.example/fints", "ftp://bank.example", "bank.example", "https://"] do
        assert Transport.Req.post(url, "HNHBK", timeout: 10) == {:error, :insecure_endpoint}
      end
    end

    # fints.comdirect.de sends no intermediate; without the bundled one the
    # TLS handshake fails with "Unknown CA".
    test "trusts the bundled GlobalSign intermediate" do
      names =
        for der <- Transport.Req.cacerts() do
          der |> :public_key.pkix_decode_cert(:otp) |> subject_common_name()
        end

      assert "GlobalSign GCC R46 OV TLS CA 2025" in names
    end
  end

  defp subject_common_name(cert) do
    {:rdnSequence, rdns} = cert |> elem(1) |> elem(6)

    Enum.find_value(List.flatten(rdns), fn
      {:AttributeTypeAndValue, {2, 5, 4, 3}, {_type, cn}} -> to_string(cn)
      {:AttributeTypeAndValue, {2, 5, 4, 3}, cn} when is_list(cn) -> to_string(cn)
      _ -> nil
    end)
  end

  test "the dialog session hides the PIN when inspected" do
    session = %FinTS.Dialog{pin: "secret-pin", user_id: "user"}

    refute inspect(session) =~ "secret-pin"
  end
end
