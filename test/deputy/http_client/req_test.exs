defmodule Deputy.HTTPClient.ReqTest do
  use ExUnit.Case, async: false

  alias Deputy.Error.{APIError, HTTPError}
  alias Deputy.HTTPClient.Req, as: HTTPClientReq
  alias Deputy.HTTPClient.Request
  alias Req.Test, as: ReqTest

  def handle_telemetry_event(event, measurements, metadata, %{pid: pid, key: key}) do
    send(pid, {key, event, measurements, metadata})
  end

  defp build_request(opts) do
    {adapter_opts, fields} = Keyword.split(opts, [:plug, :adapter])

    %Request{
      method: Keyword.get(fields, :method, :get),
      url: Keyword.fetch!(fields, :url),
      headers: Keyword.get(fields, :headers, []),
      body: Keyword.get(fields, :body),
      params: Keyword.get(fields, :params),
      retry: Keyword.get(fields, :retry),
      adapter_opts: adapter_opts
    }
  end

  describe "request/1" do
    test "returns ok tuple for 2xx response" do
      ReqTest.stub(DeputyReqTest2xx, fn conn ->
        ReqTest.json(conn, %{"data" => "success"})
      end)

      request =
        build_request(
          method: :get,
          url: "https://test.deputy.com/api/test",
          headers: [{"Authorization", "Bearer test-key"}],
          plug: {ReqTest, DeputyReqTest2xx}
        )

      assert {:ok, %{"data" => "success"}} = HTTPClientReq.request(request)
    end

    test "returns error tuple for 4xx response" do
      ReqTest.stub(DeputyReqTest4xx, fn conn ->
        conn = Map.put(conn, :status, 404)
        ReqTest.json(conn, %{"message" => "Not found"})
      end)

      request =
        build_request(
          method: :get,
          url: "https://test.deputy.com/api/test",
          plug: {ReqTest, DeputyReqTest4xx}
        )

      assert {:error, %APIError{status: 404, message: "Not found"}} =
               HTTPClientReq.request(request)
    end

    test "returns error tuple for 5xx response" do
      ReqTest.stub(DeputyReqTest5xx, fn conn ->
        conn = Map.put(conn, :status, 500)
        ReqTest.json(conn, %{"error" => "server error"})
      end)

      request =
        build_request(
          method: :get,
          url: "https://test.deputy.com/api/test",
          plug: {ReqTest, DeputyReqTest5xx},
          retry: false
        )

      assert {:error, %HTTPError{status: 500}} = HTTPClientReq.request(request)
    end

    test "returns error tuple for transport errors" do
      request =
        build_request(
          method: :get,
          url: "https://test.deputy.com/api/test",
          adapter: fn r ->
            {r, RuntimeError.exception("connection refused")}
          end
        )

      assert {:error, %HTTPError{status: nil}} = HTTPClientReq.request(request)
    end

    test "emits start telemetry event" do
      ReqTest.stub(DeputyReqTestTelemetryStart, fn conn ->
        ReqTest.json(conn, %{})
      end)

      handler_id = "test-deputy-req-start-#{System.unique_integer()}"

      :telemetry.attach(
        handler_id,
        [:deputy, :request, :start],
        &__MODULE__.handle_telemetry_event/4,
        %{pid: self(), key: :telemetry_start}
      )

      on_exit(fn -> :telemetry.detach(handler_id) end)

      HTTPClientReq.request(
        build_request(
          method: :get,
          url: "https://test.deputy.com/api/telemetry-test",
          plug: {ReqTest, DeputyReqTestTelemetryStart}
        )
      )

      assert_receive {:telemetry_start, [:deputy, :request, :start], %{system_time: _},
                      %{method: :get, url: _}}
    end

    test "emits stop telemetry event with ok status for 2xx" do
      ReqTest.stub(DeputyReqTestTelemetryStop, fn conn ->
        ReqTest.json(conn, %{})
      end)

      handler_id = "test-deputy-req-stop-#{System.unique_integer()}"

      :telemetry.attach(
        handler_id,
        [:deputy, :request, :stop],
        &__MODULE__.handle_telemetry_event/4,
        %{pid: self(), key: :telemetry_stop}
      )

      on_exit(fn -> :telemetry.detach(handler_id) end)

      HTTPClientReq.request(
        build_request(
          method: :get,
          url: "https://test.deputy.com/api/telemetry-test",
          plug: {ReqTest, DeputyReqTestTelemetryStop}
        )
      )

      assert_receive {:telemetry_stop, [:deputy, :request, :stop], %{duration: _},
                      %{method: :get, url: _, status: :ok}}
    end

    test "emits stop telemetry event with status code for api errors" do
      ReqTest.stub(DeputyReqTestTelemetryApiError, fn conn ->
        conn = Map.put(conn, :status, 404)
        ReqTest.json(conn, %{"message" => "Not found"})
      end)

      handler_id = "test-deputy-req-api-error-#{System.unique_integer()}"

      :telemetry.attach(
        handler_id,
        [:deputy, :request, :stop],
        &__MODULE__.handle_telemetry_event/4,
        %{pid: self(), key: :telemetry_stop}
      )

      on_exit(fn -> :telemetry.detach(handler_id) end)

      HTTPClientReq.request(
        build_request(
          method: :get,
          url: "https://test.deputy.com/api/telemetry-test",
          plug: {ReqTest, DeputyReqTestTelemetryApiError}
        )
      )

      assert_receive {:telemetry_stop, _, _, %{status: 404}}
    end

    test "emits stop telemetry event with 429 status for rate limit errors" do
      ReqTest.stub(DeputyReqTestTelemetryRateLimit, fn conn ->
        conn = Map.put(conn, :status, 429)
        ReqTest.json(conn, %{"message" => "Too many requests"})
      end)

      handler_id = "test-deputy-req-rate-limit-#{System.unique_integer()}"

      :telemetry.attach(
        handler_id,
        [:deputy, :request, :stop],
        &__MODULE__.handle_telemetry_event/4,
        %{pid: self(), key: :telemetry_stop}
      )

      on_exit(fn -> :telemetry.detach(handler_id) end)

      HTTPClientReq.request(
        build_request(
          method: :get,
          url: "https://test.deputy.com/api/telemetry-test",
          retry: false,
          plug: {ReqTest, DeputyReqTestTelemetryRateLimit}
        )
      )

      assert_receive {:telemetry_stop, _, _, %{status: 429}}
    end

    test "emits stop telemetry event with :error status for transport errors" do
      handler_id = "test-deputy-req-transport-#{System.unique_integer()}"

      :telemetry.attach(
        handler_id,
        [:deputy, :request, :stop],
        &__MODULE__.handle_telemetry_event/4,
        %{pid: self(), key: :telemetry_stop}
      )

      on_exit(fn -> :telemetry.detach(handler_id) end)

      HTTPClientReq.request(
        build_request(
          method: :get,
          url: "https://test.deputy.com/api/telemetry-test",
          adapter: fn r ->
            {r, RuntimeError.exception("connection refused")}
          end
        )
      )

      assert_receive {:telemetry_stop, _, _, %{status: :error}}
    end

    test "emits exception telemetry event and re-raises when the adapter raises" do
      handler_id = "test-deputy-req-exception-#{System.unique_integer()}"

      :telemetry.attach_many(
        handler_id,
        [
          [:deputy, :request, :exception],
          [:deputy, :request, :stop]
        ],
        &__MODULE__.handle_telemetry_event/4,
        %{pid: self(), key: :telemetry}
      )

      on_exit(fn -> :telemetry.detach(handler_id) end)

      assert_raise RuntimeError, "boom", fn ->
        HTTPClientReq.request(
          build_request(
            method: :get,
            url: "https://test.deputy.com/api/telemetry-test",
            adapter: fn _r -> raise "boom" end
          )
        )
      end

      assert_receive {:telemetry, [:deputy, :request, :exception], %{duration: _},
                      %{
                        method: :get,
                        url: _,
                        kind: :error,
                        reason: %RuntimeError{message: "boom"},
                        stacktrace: stacktrace
                      }}

      assert is_list(stacktrace)
      refute_received {:telemetry, [:deputy, :request, :stop], _, _}
    end

    test "emits exception telemetry event for non-error throws" do
      handler_id = "test-deputy-req-throw-#{System.unique_integer()}"

      :telemetry.attach(
        handler_id,
        [:deputy, :request, :exception],
        &__MODULE__.handle_telemetry_event/4,
        %{pid: self(), key: :telemetry_exception}
      )

      on_exit(fn -> :telemetry.detach(handler_id) end)

      assert catch_throw(
               HTTPClientReq.request(
                 build_request(
                   method: :get,
                   url: "https://test.deputy.com/api/telemetry-test",
                   adapter: fn _r -> throw(:bail) end
                 )
               )
             ) == :bail

      assert_receive {:telemetry_exception, [:deputy, :request, :exception], %{duration: _},
                      %{kind: :throw, reason: :bail}}
    end

    test "emits exception telemetry event with a normalised reason for Erlang errors" do
      handler_id = "test-deputy-req-erlang-error-#{System.unique_integer()}"

      :telemetry.attach(
        handler_id,
        [:deputy, :request, :exception],
        &__MODULE__.handle_telemetry_event/4,
        %{pid: self(), key: :telemetry_exception}
      )

      on_exit(fn -> :telemetry.detach(handler_id) end)

      assert_raise ArgumentError, fn ->
        HTTPClientReq.request(
          build_request(
            method: :get,
            url: "https://test.deputy.com/api/telemetry-test",
            adapter: fn _r -> :erlang.error(:badarg) end
          )
        )
      end

      assert_receive {:telemetry_exception, [:deputy, :request, :exception], %{duration: _},
                      %{kind: :error, reason: %ArgumentError{}}}
    end
  end
end
