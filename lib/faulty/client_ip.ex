defmodule Faulty.ClientIp do
  @moduledoc false

  # Every proxy appends the address it was called from to `X-Forwarded-For`, so only
  # the end of the header can be trusted: a client can send the first entries itself.

  import Bitwise

  @spec resolve(tuple(), [String.t()]) :: String.t()
  def resolve(remote_ip, forwarded_for) do
    remote_ip = unmap(remote_ip)

    if local?(remote_ip),
      do: format(forwarded_ip(forwarded_for) || remote_ip),
      else: format(remote_ip)
  end

  defp forwarded_ip(forwarded_for) do
    addresses =
      forwarded_for
      |> Enum.flat_map(&String.split(&1, ","))
      |> Enum.flat_map(&parse/1)
      |> Enum.reverse()

    Enum.find(addresses, List.first(addresses), &(not local?(&1)))
  end

  defp parse(entry) do
    address =
      entry
      |> String.trim()
      |> String.replace(~r/^\[(.+)\](:\d+)?$/, "\\1")
      |> String.replace(~r/^(\d+\.\d+\.\d+\.\d+):\d+$/, "\\1")
      |> :binary.bin_to_list()

    case :inet.parse_strict_address(address) do
      {:ok, ip} -> [unmap(ip)]
      {:error, _reason} -> []
    end
  end

  defp unmap({0, 0, 0, 0, 0, 0xFFFF, _, _} = ip), do: :inet.ipv4_mapped_ipv6_address(ip)
  defp unmap(ip), do: ip

  defp format(ip) do
    case :inet.ntoa(ip) do
      {:error, _reason} -> "unknown"
      address -> to_string(address)
    end
  end

  defp local?({127, _, _, _}), do: true
  defp local?({10, _, _, _}), do: true
  defp local?({172, second, _, _}) when second in 16..31, do: true
  defp local?({192, 168, _, _}), do: true
  defp local?({169, 254, _, _}), do: true
  defp local?({100, second, _, _}) when second in 64..127, do: true
  defp local?({0, 0, 0, 0, 0, 0, 0, 1}), do: true
  defp local?({first, _, _, _, _, _, _, _}) when (first &&& 0xFE00) == 0xFC00, do: true
  defp local?({first, _, _, _, _, _, _, _}) when (first &&& 0xFFC0) == 0xFE80, do: true
  defp local?({:local, _path}), do: true
  defp local?(_ip), do: false
end
