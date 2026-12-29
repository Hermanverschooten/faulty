defmodule Faulty.ScrubberTest do
  use ExUnit.Case

  alias Faulty.Scrubber

  doctest Faulty.Scrubber

  describe "scrub/1" do
    test "redacts the value under a sensitive key" do
      assert Scrubber.scrub(%{"password" => "hunter2", "name" => "Herman"}) ==
               %{"password" => "[FILTERED]", "name" => "Herman"}
    end

    test "works with atom keys" do
      assert Scrubber.scrub(%{password: "hunter2", name: "Herman"}) ==
               %{password: "[FILTERED]", name: "Herman"}
    end

    test "ignores case and separators in the key" do
      context = %{
        "Authorization" => "Bearer abc",
        "x-api-key" => "abc",
        "apiKey" => "abc",
        "credit_card_number" => "4111 1111 1111 1111",
        "CSRF-Token" => "abc",
        "set-cookie" => "session=abc"
      }

      assert Scrubber.scrub(context) |> Map.values() |> Enum.uniq() == ["[FILTERED]"]
    end

    test "redacts the whole value whatever its type" do
      assert Scrubber.scrub(%{"token" => %{"a" => 1}, "secret" => [1, 2], "pwd" => 12}) ==
               %{"token" => "[FILTERED]", "secret" => "[FILTERED]", "pwd" => "[FILTERED]"}
    end

    test "recurses into nested maps and lists" do
      context = %{
        "request.params" => %{"user" => %{"email" => "a@b.c", "password" => "hunter2"}},
        "job.args" => [%{"api_key" => "abc"}, %{"id" => 1}]
      }

      assert Scrubber.scrub(context) == %{
               "request.params" => %{"user" => %{"email" => "a@b.c", "password" => "[FILTERED]"}},
               "job.args" => [%{"api_key" => "[FILTERED]"}, %{"id" => 1}]
             }
    end

    test "leaves nil values, unrelated keys and non-map values alone" do
      assert Scrubber.scrub(%{"password" => nil, "username" => "herman", "author" => "x"}) ==
               %{"password" => nil, "username" => "herman", "author" => "x"}

      assert Scrubber.scrub("plain") == "plain"
      assert Scrubber.scrub(42) == 42
    end

    test "leaves structs opaque" do
      now = DateTime.utc_now()

      assert Scrubber.scrub(%{"at" => now}) == %{"at" => now}
    end
  end

  describe "scrub/1 on query strings" do
    defp scrub_query(query), do: Scrubber.scrub(%{"request.query" => query})["request.query"]

    test "redacts sensitive parameters and keeps the rest as it was" do
      assert scrub_query("token=abc&page=2") == "token=[FILTERED]&page=2"
      assert scrub_query("id=1&id=2&_csrf_token=a=b&x") == "id=1&id=2&_csrf_token=[FILTERED]&x"
      assert scrub_query("user[password]=abc") == "user[password]=[FILTERED]"
    end

    test "recognises percent-encoded names" do
      assert scrub_query("user%5Bpassword%5D=abc") == "user%5Bpassword%5D=[FILTERED]"
      assert scrub_query("t%6Fken=abc") == "t%6Fken=[FILTERED]"
    end

    test "only looks at the name" do
      assert scrub_query("q=token&page=2") == "q=token&page=2"
      assert scrub_query("token") == "token"
    end

    test "accepts nil, empty and malformed query strings" do
      for query <- [nil, "", "&&=&", "a[=1", "discount=100%", "a=%zz", "a=%E9", "%=1", "%E9=1"] do
        assert scrub_query(query) == query
      end

      assert scrub_query("discount=100%&token%=a%E9") == "discount=100%&token%=[FILTERED]"
    end
  end

  describe "scrub/1 on URLs" do
    test "redacts the query string and fragment of the LiveView URI" do
      uri = "https://example.com/users?token=abc&page=2#access_token=def"

      assert Scrubber.scrub(%{"live_view.uri" => uri}) == %{
               "live_view.uri" =>
                 "https://example.com/users?token=[FILTERED]&page=2#access_token=[FILTERED]"
             }
    end

    test "redacts the query string of the referer" do
      context = %{"request.headers" => %{"referer" => "https://example.com/?token=abc#top"}}

      assert Scrubber.scrub(context) == %{
               "request.headers" => %{"referer" => "https://example.com/?token=[FILTERED]#top"}
             }
    end

    test "leaves URLs without a query string alone" do
      context = %{"live_view.uri" => "https://example.com/tokens#token"}

      assert Scrubber.scrub(context) == context
    end
  end

  describe "scrub/1 on paths" do
    test "redacts segments that hold the value of a sensitive param" do
      context = %{
        "request.path" => "/password-reset/abc/edit",
        "request.params" => %{"token" => "abc"},
        "live_view.uri" => "https://example.com/unsubscribe/d%20f?page=2",
        "live_view.params" => %{"token" => "d f", "page" => "2"}
      }

      assert Scrubber.scrub(context) == %{
               "request.path" => "/password-reset/[FILTERED]/edit",
               "request.params" => %{"token" => "[FILTERED]"},
               "live_view.uri" => "https://example.com/unsubscribe/[FILTERED]?page=2",
               "live_view.params" => %{"token" => "[FILTERED]", "page" => "2"}
             }
    end

    test "only redacts whole segments and ignores empty values" do
      context = %{"request.path" => "//abcdef/100%", "request.params" => %{"token" => "abc"}}
      assert Scrubber.scrub(context)["request.path"] == "//abcdef/100%"

      context = %{"request.path" => "/users/", "request.params" => %{"token" => ""}}
      assert Scrubber.scrub(context)["request.path"] == "/users/"
    end

    test "copes with missing params" do
      assert Scrubber.scrub(%{"request.path" => "/users", "request.params" => nil}) ==
               %{"request.path" => "/users", "request.params" => nil}
    end
  end

  describe "Faulty.report/3" do
    defmodule CapturingFilter do
      @behaviour Faulty.Filter

      def sanitize(context) do
        send(self(), {:filtered, context})
        context
      end
    end

    setup do
      original_filter = Application.get_env(:faulty, :filter)
      original_scrub = Application.get_env(:faulty, :scrub_pii)
      original_enabled = Application.get_env(:faulty, :enabled, true)

      Application.put_env(:faulty, :enabled, true)
      Application.put_env(:faulty, :filter, CapturingFilter)
      Application.delete_env(:faulty, :scrub_pii)
      Faulty.clear_reported()

      on_exit(fn ->
        Application.put_env(:faulty, :enabled, original_enabled)
        Application.put_env(:faulty, :filter, original_filter)

        if original_scrub,
          do: Application.put_env(:faulty, :scrub_pii, original_scrub),
          else: Application.delete_env(:faulty, :scrub_pii)

        Faulty.clear_reported()
        Process.delete(:faulty_context)
      end)

      :ok
    end

    test "scrubs the context before the filter sees it" do
      Faulty.report(%RuntimeError{message: "boom"}, [], %{"password" => "hunter2", "id" => 1})

      assert_received {:filtered, %{"password" => "[FILTERED]", "id" => 1}}
    end

    test "scrubs the process context too" do
      Faulty.set_context(%{"request.headers" => %{"authorization" => "Bearer abc"}})
      Faulty.report(%RuntimeError{message: "boom"}, [])

      assert_received {:filtered, %{"request.headers" => %{"authorization" => "[FILTERED]"}}}
    end

    test "leaves the context alone when scrub_pii is false" do
      Application.put_env(:faulty, :scrub_pii, false)

      Faulty.report(%RuntimeError{message: "boom"}, [], %{"password" => "hunter2"})

      assert_received {:filtered, %{"password" => "hunter2"}}
    end
  end
end
