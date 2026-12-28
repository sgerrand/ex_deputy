defmodule Deputy.ErrorTest do
  use ExUnit.Case, async: true
  doctest Deputy.Error

  alias Deputy.Error
  alias Deputy.Error.{APIError, HTTPError, ParseError, RateLimitError, ValidationError}

  import Mox

  # Make sure mocks are verified when the test exits
  setup :verify_on_exit!

  describe "from_response/1" do
    test "creates an API error for 4xx responses with error code and message" do
      response = %{
        status: 400,
        body: %{
          "error" => %{
            "code" => "invalid_parameter",
            "message" => "Invalid parameter value"
          },
          "details" => %{"field" => "employee_id"}
        }
      }

      error = Error.from_response(response)

      assert %APIError{} = error
      assert error.status == 400
      assert error.code == "invalid_parameter"
      assert error.message == "Invalid parameter value"
      assert error.details == %{"field" => "employee_id"}
    end

    test "creates an API error for 4xx responses with simple message" do
      response = %{
        status: 404,
        body: %{
          "message" => "Resource not found",
          "resource_type" => "employee"
        }
      }

      error = Error.from_response(response)

      assert %APIError{} = error
      assert error.status == 404
      assert error.code == nil
      assert error.message == "Resource not found"
      assert error.details == %{"resource_type" => "employee"}
    end

    test "creates an HTTP error for 4xx responses without structured error information" do
      response = %{
        status: 400,
        body: "Bad request format"
      }

      error = Error.from_response(response)

      assert %HTTPError{} = error
      assert error.status == 400
      assert error.reason == "Bad request"
      assert error.body == "Bad request format"
    end

    test "creates a RateLimitError for 429 status" do
      response = %{
        status: 429,
        body: %{
          "retry_after" => 60,
          "rate_limit" => 100,
          "rate_remaining" => 0
        }
      }

      error = Error.from_response(response)

      assert %RateLimitError{} = error
      assert error.retry_after == 60
      assert error.limit == 100
      assert error.remaining == 0
    end

    test "creates a RateLimitError for 429 status with Retry-After header" do
      response = %{
        status: 429,
        body: %{},
        headers: %{"retry-after" => "45"}
      }

      error = Error.from_response(response)

      assert %RateLimitError{} = error
      assert error.retry_after == 45
    end

    test "prefers Retry-After header over body field when both present" do
      response = %{
        status: 429,
        body: %{"retry_after" => 60},
        headers: %{"retry-after" => "30"}
      }

      error = Error.from_response(response)

      assert %RateLimitError{} = error
      assert error.retry_after == 30
    end

    test "creates a RateLimitError for 429 status with camelCase" do
      response = %{
        status: 429,
        body: %{
          "retryAfter" => 30,
          "rateLimit" => 200,
          "rateRemaining" => 0
        }
      }

      error = Error.from_response(response)

      assert %RateLimitError{} = error
      assert error.retry_after == 30
      assert error.limit == 200
      assert error.remaining == 0
    end

    test "creates an HTTP error for 5xx responses" do
      response = %{
        status: 500,
        body: %{"message" => "Internal server error"}
      }

      error = Error.from_response(response)

      assert %HTTPError{} = error
      assert error.status == 500
      assert error.reason == "Server error"
      assert error.body == %{"message" => "Internal server error"}
    end

    test "creates an HTTP error for unexpected errors" do
      error = Error.from_response(:timeout)

      assert %HTTPError{} = error
      assert error.status == nil
      assert error.reason == :timeout
      assert error.body == nil
    end

    test "creates an HTTP error for unexpected status codes like 3xx" do
      response = %{
        status: 301,
        body: "Moved Permanently"
      }

      error = Error.from_response(response)

      assert %HTTPError{} = error
      assert error.status == 301
      assert error.reason == "Unexpected status code"
      assert error.body == "Moved Permanently"
    end

    test "returns nil retry_after when Retry-After header is not parseable" do
      response = %{
        status: 429,
        body: %{},
        headers: %{"retry-after" => "not-a-number"}
      }

      error = Error.from_response(response)

      assert %RateLimitError{} = error
      assert error.retry_after == nil
    end

    test "returns nil retry_after when Retry-After header is non-binary" do
      response = %{
        status: 429,
        body: %{},
        headers: %{"retry-after" => 45}
      }

      error = Error.from_response(response)

      assert %RateLimitError{} = error
      assert error.retry_after == nil
    end

    test "handles 429 with empty list headers gracefully" do
      response = %{
        status: 429,
        body: %{"retry_after" => 60},
        headers: []
      }

      error = Error.from_response(response)

      assert %RateLimitError{} = error
      assert error.retry_after == 60
    end

    test "reads X-RateLimit headers from a map" do
      response = %{
        status: 429,
        body: %{},
        headers: %{
          "retry-after" => "10",
          "x-ratelimit-limit" => "100",
          "x-ratelimit-remaining" => "0"
        }
      }

      error = Error.from_response(response)

      assert %RateLimitError{retry_after: 10, limit: 100, remaining: 0} = error
    end

    test "prefers an exact lower-case key in a map holding two casings of a header" do
      response = %{
        status: 429,
        body: %{},
        headers: %{"Retry-After" => "99", "retry-after" => "5"}
      }

      assert %RateLimitError{retry_after: 5} = Error.from_response(response)
    end

    test "reads X-RateLimit headers from a list of tuples (case-insensitive)" do
      response = %{
        status: 429,
        body: %{},
        headers: [
          {"Retry-After", "5"},
          {"X-RateLimit-Limit", "60"},
          {"X-RateLimit-Remaining", "12"}
        ]
      }

      error = Error.from_response(response)

      assert %RateLimitError{retry_after: 5, limit: 60, remaining: 12} = error
    end

    test "reads X-RateLimit headers when values are wrapped in a list" do
      response = %{
        status: 429,
        body: %{},
        headers: %{
          "x-ratelimit-limit" => ["200"],
          "x-ratelimit-remaining" => ["199"]
        }
      }

      error = Error.from_response(response)

      assert %RateLimitError{limit: 200, remaining: 199} = error
    end

    test "header values override body fields" do
      response = %{
        status: 429,
        body: %{"rate_limit" => 50, "rate_remaining" => 5},
        headers: %{
          "x-ratelimit-limit" => "100",
          "x-ratelimit-remaining" => "0"
        }
      }

      error = Error.from_response(response)

      assert %RateLimitError{limit: 100, remaining: 0} = error
    end

    test "falls back to body when headers lack rate-limit fields" do
      response = %{
        status: 429,
        body: %{"rate_limit" => 50, "rate_remaining" => 5},
        headers: %{"retry-after" => "1"}
      }

      error = Error.from_response(response)

      assert %RateLimitError{retry_after: 1, limit: 50, remaining: 5} = error
    end

    test "ignores non-tuple entries in list headers" do
      response = %{
        status: 429,
        body: %{"retry_after" => 60},
        headers: [:not_a_tuple, {"retry-after", "5"}]
      }

      error = Error.from_response(response)

      assert %RateLimitError{retry_after: 5} = error
    end

    test "ignores non-binary keys in map headers" do
      response = %{
        status: 429,
        body: %{"retry_after" => 60},
        headers: %{atom_key: "ignored"}
      }

      error = Error.from_response(response)

      assert %RateLimitError{retry_after: 60} = error
    end

    test "returns nil rate-limit fields when body is not a map" do
      response = %{status: 429, body: "Too Many Requests"}

      error = Error.from_response(response)

      assert %RateLimitError{retry_after: nil, limit: nil, remaining: nil} = error
    end

    test "accepts X-Rate-Limit-* hyphenated variant" do
      response = %{
        status: 429,
        body: %{},
        headers: %{
          "x-rate-limit-limit" => "300",
          "x-rate-limit-remaining" => "299"
        }
      }

      error = Error.from_response(response)

      assert %RateLimitError{limit: 300, remaining: 299} = error
    end
  end

  describe "error structs formatting" do
    test "API error message formatting" do
      error = %APIError{
        status: 403,
        code: "forbidden",
        message: "You don't have permission to access this resource"
      }

      assert Exception.message(error) ==
               "Deputy API error (Status: 403, Code: forbidden): You don't have permission to access this resource"
    end

    test "API error message formatting without code" do
      error = %APIError{
        status: 404,
        message: "Resource not found"
      }

      assert Exception.message(error) == "Deputy API error (Status: 404): Resource not found"
    end

    test "HTTP error message formatting with status" do
      error = %HTTPError{
        reason: "connection_failed",
        status: 503
      }

      assert Exception.message(error) == "HTTP error (Status: 503): \"connection_failed\""
    end

    test "HTTP error message formatting without status" do
      error = %HTTPError{
        reason: :timeout
      }

      assert Exception.message(error) == "HTTP error: :timeout"
    end

    test "ParseError message formatting" do
      error = %ParseError{
        message: "Invalid JSON format",
        raw_data: "{invalid: json"
      }

      assert Exception.message(error) == "Parse error: Invalid JSON format"
    end

    test "ValidationError message formatting with field" do
      error = %ValidationError{
        message: "Value must be positive",
        field: :employee_id,
        value: -1
      }

      assert Exception.message(error) ==
               "Validation error for field 'employee_id': Value must be positive"
    end

    test "ValidationError message formatting without field" do
      error = %ValidationError{
        message: "Invalid request structure"
      }

      assert Exception.message(error) == "Validation error: Invalid request structure"
    end

    test "RateLimitError message formatting with retry_after" do
      error = %RateLimitError{
        retry_after: 60,
        limit: 100,
        remaining: 0
      }

      assert Exception.message(error) == "Rate limit exceeded. Retry after 60 seconds."
    end

    test "RateLimitError message formatting without retry_after" do
      error = %RateLimitError{
        limit: 100,
        remaining: 0
      }

      assert Exception.message(error) == "Rate limit exceeded."
    end
  end

  describe "bang functions" do
    test "request! raises API error" do
      client =
        Deputy.new(
          base_url: "https://test.deputy.com",
          api_key: "test-key",
          http_client: Deputy.HTTPClient.Mock
        )

      Deputy.HTTPClient.Mock
      |> expect(:request, fn _opts ->
        error = Error.from_response(%{status: 403, body: %{"message" => "Access denied"}})
        {:error, error}
      end)

      api_error = %APIError{status: 403, message: "Access denied"}

      assert_raise APIError, Exception.message(api_error), fn ->
        Deputy.request!(client, :get, "/test/path")
      end
    end

    test "request! raises HTTP error" do
      client =
        Deputy.new(
          base_url: "https://test.deputy.com",
          api_key: "test-key",
          http_client: Deputy.HTTPClient.Mock
        )

      Deputy.HTTPClient.Mock
      |> expect(:request, fn _opts ->
        error = Error.from_response(%{status: 503, body: "Service unavailable"})
        {:error, error}
      end)

      assert_raise HTTPError, fn ->
        Deputy.request!(client, :get, "/test/path")
      end
    end

    test "request! raises ValidationError" do
      client =
        Deputy.new(
          base_url: "https://test.deputy.com",
          api_key: "test-key"
        )

      invalid_body = "not a map"

      assert_raise ValidationError, fn ->
        Deputy.request!(client, :post, "/test/path", body: invalid_body)
      end
    end
  end
end
