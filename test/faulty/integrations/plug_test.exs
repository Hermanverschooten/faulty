defmodule Faulty.Integrations.PlugTest do
  use ExUnit.Case

  alias Faulty.Integrations.Plug, as: PlugIntegration

  setup do
    on_exit(fn -> Process.delete(:faulty_context) end)
  end

  defp request_ip(remote_ip, forwarded \\ []) do
    conn = %{
      Plug.Test.conn(:get, "/")
      | remote_ip: remote_ip,
        req_headers: Enum.map(forwarded, &{"x-forwarded-for", &1})
    }

    PlugIntegration.set_context(conn)
    Faulty.get_context()["request.ip"]
  end

  describe "request.ip" do
    test "is the address of the connection without a proxy" do
      assert request_ip({203, 0, 113, 7}) == "203.0.113.7"
      assert request_ip({127, 0, 0, 1}) == "127.0.0.1"
      assert request_ip({0x2001, 0xDB8, 0, 0, 0, 0, 0, 1}) == "2001:db8::1"
    end

    test "ignores the header when the connection comes from a public address" do
      assert request_ip({203, 0, 113, 7}, ["198.51.100.1"]) == "203.0.113.7"
      assert request_ip({172, 32, 0, 1}, ["198.51.100.1"]) == "172.32.0.1"
      assert request_ip({0x2001, 0xDB8, 0, 0, 0, 0, 0, 1}, ["198.51.100.1"]) == "2001:db8::1"
    end

    test "reads the header when the connection comes from a local proxy" do
      proxies = [
        {127, 0, 0, 1},
        {10, 0, 0, 1},
        {172, 16, 0, 1},
        {172, 31, 0, 1},
        {192, 168, 1, 1},
        {169, 254, 1, 1},
        {100, 64, 0, 1},
        {0, 0, 0, 0, 0, 0, 0, 1},
        {0xFD00, 0, 0, 0, 0, 0, 0, 1},
        {0xFE80, 0, 0, 0, 0, 0, 0, 1},
        {0, 0, 0, 0, 0, 0xFFFF, 0x7F00, 1},
        {:local, "/run/app.sock"}
      ]

      for proxy <- proxies do
        assert request_ip(proxy, ["198.51.100.1"]) == "198.51.100.1"
      end
    end

    test "takes the last public address, the earlier ones can be made up by the client" do
      assert request_ip({127, 0, 0, 1}, ["1.1.1.1, 198.51.100.1"]) == "198.51.100.1"
      assert request_ip({127, 0, 0, 1}, ["1.1.1.1, 198.51.100.1, 10.0.0.2"]) == "198.51.100.1"
      assert request_ip({127, 0, 0, 1}, ["1.1.1.1", "198.51.100.1"]) == "198.51.100.1"
    end

    test "takes the last address when they are all private" do
      assert request_ip({127, 0, 0, 1}, ["10.0.0.9, 192.168.1.20"]) == "192.168.1.20"
    end

    test "accepts IPv6 addresses and ports" do
      assert request_ip({127, 0, 0, 1}, ["2001:db8::1"]) == "2001:db8::1"
      assert request_ip({127, 0, 0, 1}, ["[2001:db8::1]:4711"]) == "2001:db8::1"
      assert request_ip({127, 0, 0, 1}, ["198.51.100.1:4711"]) == "198.51.100.1"
    end

    test "shows an IPv4 address mapped to IPv6 as IPv4" do
      assert request_ip({0, 0, 0, 0, 0, 0xFFFF, 0xCB00, 0x7107}) == "203.0.113.7"
    end

    test "skips what is not an address" do
      assert request_ip({127, 0, 0, 1}, ["198.51.100.1, unknown, "]) == "198.51.100.1"
      assert request_ip({127, 0, 0, 1}, ["unknown", "", <<255>>]) == "127.0.0.1"
    end

    test "is unknown on a Unix socket without a usable header" do
      assert request_ip({:local, "/run/app.sock"}) == "unknown"
      assert request_ip({:local, "/run/app.sock"}, ["junk"]) == "unknown"
    end
  end
end
