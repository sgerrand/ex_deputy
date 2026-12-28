defmodule Deputy.HTTPClient.Req do
  @moduledoc """
  HTTP client implementation using Req.

  See `Deputy`'s moduledoc for the `[:deputy, :request, :start | :stop |
  :exception]` telemetry events emitted around each request.
  """
  @behaviour Deputy.HTTPClient

  alias Deputy.Error
  alias Deputy.HTTPClient.Request

  @impl true
  def request(%Request{method: method, url: url} = request) do
    metadata = %{method: method, url: url}

    :telemetry.span([:deputy, :request], metadata, fn ->
      result = do_request(request)
      {result, Map.put(metadata, :status, stop_status(result))}
    end)
  end

  # `rescue` turns raw Erlang errors (such as `:badarg`) into exception
  # structs, so the `:exception` event's `reason` is always an exception
  # for `kind: :error`. Throws and exits pass through unchanged.
  defp do_request(request) do
    send_request(request)
  rescue
    exception -> reraise exception, __STACKTRACE__
  end

  defp send_request(request) do
    case Req.request(to_req_opts(request)) do
      {:ok, %{status: status, body: body}} when status in 200..299 ->
        {:ok, body}

      {:ok, response} ->
        {:error, Error.from_response(response)}

      {:error, error} ->
        {:error, Error.from_response(error)}
    end
  end

  defp to_req_opts(%Request{} = request) do
    [method: request.method, url: request.url, headers: request.headers]
    |> put_unless_nil(:json, request.body)
    |> put_unless_nil(:params, request.params)
    |> put_unless_nil(:retry, request.retry)
    |> Keyword.merge(request.adapter_opts)
  end

  defp put_unless_nil(opts, _key, nil), do: opts
  defp put_unless_nil(opts, key, value), do: Keyword.put(opts, key, value)

  defp stop_status({:ok, _}), do: :ok
  # `RateLimitError` has no `:status` field, but it only comes from a 429.
  defp stop_status({:error, %Error.RateLimitError{}}), do: 429
  defp stop_status({:error, %{status: s}}) when not is_nil(s), do: s
  defp stop_status({:error, _}), do: :error
end
