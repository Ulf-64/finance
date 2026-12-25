defmodule Finance.Merchants.HttpIconSourceTest do
  use ExUnit.Case, async: true

  alias Finance.Merchants.HttpIconSource

  # These are refused before any request is made, so the tests stay offline.
  describe "fetch/1 refuses addresses outside the public internet" do
    test "loopback, private, CGNAT (tailnet) and link-local addresses" do
      for url <- [
            "http://127.0.0.1/favicon.ico",
            "http://localhost/favicon.ico",
            "http://10.0.0.1/",
            "http://172.16.5.4/",
            "http://192.168.1.1/",
            "http://100.100.100.100/",
            "http://169.254.169.254/latest/meta-data",
            "http://[::1]/",
            "http://[fd00::1]/"
          ] do
        assert HttpIconSource.fetch(url) == {:error, :private_address}, url
      end
    end

    test "other schemes and URLs without a host" do
      assert HttpIconSource.fetch("file:///etc/passwd") == {:error, :invalid_url}
      assert HttpIconSource.fetch("ftp://example.com/x.png") == {:error, :invalid_url}
      assert HttpIconSource.fetch("https://") == {:error, :invalid_url}
    end
  end
end
