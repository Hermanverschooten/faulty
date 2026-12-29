defmodule Faulty.Scrubber do
  @moduledoc """
  Redacts sensitive values from an error context before it is sent.

  Faulty scrubs every context by default, before your `Faulty.Filter` runs. The
  value under a sensitive key is replaced by `"[FILTERED]"`, whatever its type,
  and maps and lists are scrubbed recursively.

  A key is sensitive when, compared case-insensitively and ignoring everything
  that is not a letter or a digit, it contains one of: `password`, `passwd`,
  `pwd`, `secret`, `token`, `apikey`, `authorization`, `bearer`, `cookie`,
  `creditcard`, `cardnumber`, `cardnum`, `cvv`, `cvc`, `ssn`, `socialsecurity`
  or `privatekey`. So `Authorization`, `x-api-key` and `apiKey` all match.

  Error reasons and other strings are left as they are, except for the URLs
  described below. Structs are left untouched.

  ## URLs

  In `request.query`, `live_view.uri` and the `referer` header, the value of every
  query parameter with a sensitive name is replaced, the rest of the URL is kept:
  `token=[FILTERED]&page=2`.

  In `request.path` and `live_view.uri`, a path segment is replaced when it is the
  value of a sensitive param in `request.params` or `live_view.params`. For a route
  such as `/password-reset/:token` that gives `/password-reset/[FILTERED]`.

  A secret in a URL is not recognised, and is up to your own `Faulty.Filter`, when:

  * it is in the path and the route gives it a name that is not sensitive, such as `:id`,
  * it is in the path and the error is raised before the router has matched the route,
  * it is in the path of the `referer`,
  * it is in a URL that is itself the value of a parameter, such as
    `return_to=%2Freset%3Ftoken%3Dabc`. The same goes for that value in the params.

  ## Configuration

  It can be turned off with:

      config :faulty, scrub_pii: false

  Your own `Faulty.Filter` runs afterwards, whether or not this is enabled.
  """

  @redacted "[FILTERED]"

  @sensitive_keys ~w(
    password passwd pwd secret token apikey authorization bearer cookie
    creditcard cardnumber cardnum cvv cvc ssn socialsecurity privatekey
  )

  @query_keys ["request.query"]
  @url_keys ["live_view.uri", "referer"]

  @doc """
  Scrubs a context, or any value found inside one.

  ## Examples

      iex> Faulty.Scrubber.scrub(%{"password" => "hunter2", "name" => "Herman"})
      %{"password" => "[FILTERED]", "name" => "Herman"}

  """
  @spec scrub(term()) :: term()
  def scrub(%_{} = struct), do: struct

  def scrub(map) when is_map(map) do
    map
    |> Map.new(fn {key, value} -> {key, scrub_value(key, value)} end)
    |> scrub_path("request.path", map["request.params"])
    |> scrub_path("live_view.uri", map["live_view.params"])
  end

  def scrub(list) when is_list(list), do: Enum.map(list, &scrub/1)
  def scrub(other), do: other

  defp scrub_value(_key, nil), do: nil

  defp scrub_value(key, query) when key in @query_keys and is_binary(query),
    do: scrub_query(query)

  defp scrub_value(key, url) when key in @url_keys and is_binary(url), do: scrub_url(url)

  defp scrub_value(key, value) do
    if sensitive_key?(key), do: @redacted, else: scrub(value)
  end

  defp scrub_url(url) do
    {url, fragment} = split_at(url, "#")
    {path, query} = split_at(url, "?")

    path <> scrub_query(query) <> scrub_query(fragment)
  end

  defp split_at(string, separator) do
    case String.split(string, separator, parts: 2) do
      [before, rest] -> {before, separator <> rest}
      [before] -> {before, ""}
    end
  end

  defp scrub_query("?" <> query), do: "?" <> scrub_query(query)
  defp scrub_query("#" <> fragment), do: "#" <> scrub_query(fragment)

  defp scrub_query(query) do
    query |> String.split("&") |> Enum.map_join("&", &scrub_parameter/1)
  end

  defp scrub_parameter(parameter) do
    with [name, _value] <- String.split(parameter, "=", parts: 2),
         true <- name |> decode(&URI.decode_www_form/1) |> sensitive_key?() do
      name <> "=" <> @redacted
    else
      _ -> parameter
    end
  end

  defp scrub_path(context, key, %{} = params) when not is_struct(params) do
    secrets =
      for {name, value} <- params,
          is_binary(value) and value != "" and sensitive_key?(name),
          do: value

    case context do
      %{^key => url} when is_binary(url) and secrets != [] ->
        %{context | key => redact_segments(url, secrets)}

      _ ->
        context
    end
  end

  defp scrub_path(context, _key, _params), do: context

  defp redact_segments(url, secrets) do
    [path | rest] = String.split(url, ~r/[?#]/, parts: 2, include_captures: true)

    path =
      path
      |> String.split("/")
      |> Enum.map_join("/", fn segment ->
        if decode(segment, &URI.decode/1) in secrets, do: @redacted, else: segment
      end)

    Enum.join([path | rest])
  end

  defp decode(string, decoder) do
    decoder.(string)
  rescue
    ArgumentError -> string
  end

  defp sensitive_key?(key) when is_atom(key) and not is_nil(key),
    do: key |> Atom.to_string() |> sensitive_key?()

  defp sensitive_key?(key) when is_binary(key) do
    normalized =
      for <<char <- String.downcase(key)>>, char in ?a..?z or char in ?0..?9,
        into: "",
        do: <<char>>

    Enum.any?(@sensitive_keys, &String.contains?(normalized, &1))
  end

  defp sensitive_key?(_key), do: false
end
