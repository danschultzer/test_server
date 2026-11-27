defmodule TestServer.HTTP.Plug do
  @moduledoc false

  alias Plug.Conn
  alias TestServer.HTTP.Instance

  def init({http_server, args, instance}), do: {http_server, args, instance}

  def call(conn, {http_server, args, instance}) do
    case Instance.dispatch(instance, {:plug, conn}) do
      {:ok,
       %{state: :unset, private: %{test_server: %{websocket: true, handler_ref: handler_ref}}} =
           conn} ->
        {:ok, websocket, state} =
          Instance.dispatch(
            instance,
            {:websocket, {:upgrade, handler_ref, http_server.socket_pid(conn)}}
          )

        Plug.Conn.upgrade_adapter(
          conn,
          :websocket,
          {http_server, {instance, websocket, state}, args}
        )

      {:ok, conn} ->
        conn

      {:error, {:not_found, conn}} ->
        options = Instance.options(instance)
        start_stacktrace = Keyword.fetch!(options, :stacktrace)
        handlers = Enum.split_with(Instance.handlers(instance), &(not &1.suspended))

        params_message =
          case format_params(conn) do
            "" -> ""
            params -> "\n#{params}"
          end

        message =
          """
          expected a handler to match request on #{conn.method} #{conn.request_path}

          #{format_handlers(handlers)}#{params_message}
          """

        error = {RuntimeError.exception(message), start_stacktrace}

        send_error_resp(conn, instance, error, options)

      {:error, {exception, stacktrace}} ->
        options = Instance.options(instance)

        send_error_resp(conn, instance, {exception, stacktrace}, options)
    end
  end

  defp format_handlers({[], []}), do: "There are no active handlers."

  defp format_handlers({[], suspended_handlers}) do
    """
    The following handlers have been processed:

    #{Instance.format_handlers(suspended_handlers)}\
    """
  end

  defp format_handlers({active_handlers, _suspended_handlers}) do
    """
    The following handlers are active:

    #{Instance.format_handlers(active_handlers)}\
    """
  end

  defp format_params(conn) do
    Enum.map_join(
      [
        {"Query params", conn.query_params},
        {"Body params", conn.body_params}
      ],
      fn {name, params} ->
        case params do
          nil -> ""
          %Conn.Unfetched{} -> ""
          %{} = params when map_size(params) == 0 -> ""
          %{} = params -> "\n#{name}: #{inspect(params)}"
        end
      end
    )
  end

  defp send_error_resp(conn, instance, error, options) do
    message = TestServer.report_error(instance, error, options)

    Conn.send_resp(conn, 500, message)
  end

  @location [file: __ENV__.file, line: __ENV__.line + 1]
  def fetch_query_params(conn), do: Plug.Conn.fetch_query_params(conn)

  def fetch_query_params_stacktrace, do: [{__MODULE__, :fetch_query_params, 1, @location}]
end
