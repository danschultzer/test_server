defmodule TestServer.HTTP.WebSocket do
  @moduledoc false

  alias TestServer.HTTP.Instance

  def handle_frame(frame, {instance, websocket, state}) do
    case Instance.dispatch(instance, {:websocket, {:handle, websocket.ref, frame, state}}) do
      {:ok, result} ->
        handle_reply(result, instance, websocket)

      {:error, :not_found} ->
        websocket_handlers =
          Instance.websocket_handlers(instance)
          |> Enum.filter(&(&1.websocket_ref == websocket.ref))
          |> Enum.split_with(&(not &1.suspended))

        message =
          """
          expected a websocket handler to match frame: #{format_frame(frame)}

          #{format_handlers(websocket_handlers)}
          """

        error = {RuntimeError.exception(message), websocket.stacktrace}

        handle_error_reply({instance, websocket.ref, state}, error)

      {:error, {exception, stacktrace}} ->
        handle_error_reply({instance, websocket.ref, state}, {exception, stacktrace})
    end
  end

  defp handle_error_reply({instance, _websocket, state}, error) do
    message = TestServer.report_error(instance, error, Instance.options(instance))

    {:reply, :ok, {:text, message}, state}
  end

  defp format_frame(frame), do: inspect(frame)

  defp format_handlers({[], []}), do: "There are no active websocket handlers."

  defp format_handlers({[], suspended_websocket_handlers}) do
    """
    The following websocket handlers have been processed:

    #{Instance.format_websocket_handlers(suspended_websocket_handlers)}\
    """
  end

  defp format_handlers({active_websocket_handlers, _suspended_websocket_handlers}) do
    """
    The following websocket handlers are active:

    #{Instance.format_websocket_handlers(active_websocket_handlers)}\
    """
  end

  defp handle_reply({:reply, frame, state}, instance, websocket),
    do: {:reply, :ok, frame, {instance, websocket, state}}

  defp handle_reply({:ok, state}, instance, websocket),
    do: {:ok, {instance, websocket, state}}

  def handle_info({:send, {options, stacktrace}}, {instance, websocket, state}) do
    case Instance.dispatch(
           instance,
           {:websocket, {:send, websocket.ref, options, state, stacktrace}}
         ) do
      {:ok, result} ->
        handle_reply(result, instance, websocket)

      {:error, {exception, stacktrace}} ->
        handle_error_reply({instance, websocket, state}, {exception, stacktrace})
    end
  end
end
