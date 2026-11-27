defmodule TestServer.SSH.Channel do
  @moduledoc false

  @behaviour :ssh_server_channel

  alias TestServer.SSH.Instance

  defstruct [:instance, :channel_id, :channel_ref, :options, :stacktrace, :channel_state]

  @impl true
  def init(options) do
    channel_state = options |> Keyword.take([:subsystem]) |> Enum.into(%{})

    {:ok, %__MODULE__{instance: Keyword.fetch!(options, :instance), channel_state: channel_state}}
  end

  @impl true
  def handle_msg({:EXIT, _pid, _reason}, state) do
    {:stop, state.channel_id, state}
  end

  def handle_msg({:ssh_channel_up, channel_id, connection}, state) do
    case Instance.dispatch(state.instance, {:channel_up, channel_id, connection}) do
      {:ok, %{ref: channel_ref, options: options, stacktrace: stacktrace}} ->
        {:ok,
         %{
           state
           | channel_id: channel_id,
             channel_ref: channel_ref,
             options: options,
             stacktrace: stacktrace
         }}

      {:error, :not_found} ->
        channels = Instance.channels(state.instance)
        options = Instance.options(state.instance)
        start_stacktrace = Keyword.fetch!(options, :stacktrace)

        formatted_channels =
          case channels do
            [] -> ""
            _ -> " #{format_channels(channels)}"
          end

        message =
          """
          expected an available channel

          The channel up request is rejected because there are no available channels.#{formatted_channels}
          """

        error = {RuntimeError.exception(message), start_stacktrace}

        send_error(connection, channel_id, state.instance, error)

        {:stop, channel_id, state}
    end
  end

  defp format_channels(channels) do
    """
    The following channels were registered:

    #{Instance.format_channels(channels)}\
    """
  end

  defp send_error(connection, channel_id, instance, error) do
    message = TestServer.report_error(instance, error, Instance.options(instance))

    :ssh_connection.send(connection, channel_id, message)
  end

  @impl true
  def handle_ssh_msg({:ssh_cm, connection, frame}, state) do
    type = elem(frame, 0)
    messages = Keyword.fetch!(state.options, :messages)

    case dispatch(messages, type, connection, frame, state) do
      {:raw, {:ok, channel_state}} ->
        {:ok, %{state | channel_state: channel_state}}

      {:raw, {:stop, channel_id, channel_state}} ->
        {:stop, channel_id, %{state | channel_state: channel_state}}

      response ->
        respond(response, connection, frame, state)
    end
  end

  defp dispatch(messages, type, connection, frame, state) do
    case messages == :all or type in messages do
      true ->
        Instance.dispatch(
          state.instance,
          {:handle, state.channel_ref, connection, frame, state.channel_state}
        )

      false ->
        {:ok, [], state.channel_state}
    end
  end

  defp respond(response, connection, frame, state) do
    type = elem(frame, 0)
    channel_id = elem(frame, 1)

    %{
      type: type,
      channel_id: channel_id,
      connection: connection,
      frame: frame,
      state: state
    }
    |> acknowledge()
    |> send_response(response)
    |> finish(response)
  end

  defp acknowledge(
         %{
           type: type,
           channel_id: channel_id,
           connection: connection,
           frame: frame
         } = reply
       )
       when type in ~w(exec env pty shell subsystem)a do
    want_reply = elem(frame, 2)

    :ssh_connection.reply_request(connection, want_reply, :success, channel_id)

    reply
  end

  defp acknowledge(
         %{
           type: :data,
           channel_id: channel_id,
           connection: connection,
           frame: {:data, _channel_id, _want_reply, data}
         } = reply
       ) do
    :ssh_connection.adjust_window(connection, channel_id, byte_size(data))

    reply
  end

  defp acknowledge(%{type: type} = reply) when type in ~w(eof closed signal window_change)a,
    do: reply

  defp send_response(%{state: state} = reply, {:ok, _options, channel_state}) do
    %{reply | state: %{state | channel_state: channel_state}}
  end

  defp send_response(
         %{
           channel_id: channel_id,
           connection: connection,
           state: state
         } = reply,
         {:reply, {data, options}, channel_state}
       ) do
    data_type_code = Keyword.get(options, :data_type_code, 0)

    :ssh_connection.send(connection, channel_id, data_type_code, data)

    %{reply | state: %{state | channel_state: channel_state}}
  end

  defp send_response(
         %{
           channel_id: channel_id,
           connection: connection,
           frame: frame,
           state: state
         } = reply,
         {:error, :not_found}
       ) do
    handlers =
      Instance.handlers(state.instance)
      |> Enum.filter(&(&1.channel_ref == state.channel_ref))
      |> Enum.split_with(&(not &1.suspended))

    message =
      """
      expected a handler to match message #{format_frame(frame)}

      #{format_handlers(handlers)}
      """

    error = {RuntimeError.exception(message), state.stacktrace}

    send_error(connection, channel_id, state.instance, error)

    reply
  end

  defp send_response(
         %{
           channel_id: channel_id,
           connection: connection,
           state: state
         } = reply,
         {:error, {exception, stacktrace}}
       ) do
    send_error(connection, channel_id, state.instance, {exception, stacktrace})

    reply
  end

  defp format_frame(frame), do: inspect(frame)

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

  defp finish(%{frame: {:closed, channel_id}, state: state}, _response),
    do: {:stop, channel_id, state}

  defp finish(
         %{
           type: type,
           channel_id: channel_id,
           connection: connection,
           state: state
         },
         response
       ) do
    options =
      case response do
        {:reply, {_data, options}, _channel_state} -> options
        {:ok, options, _channel_state} -> options
        {:error, _reason} -> [close: true, exit_status: 1]
      end

    case Keyword.get(options, :close, type == :exec) do
      true ->
        exit_status = Keyword.get(options, :exit_status, 0)

        :ssh_connection.exit_status(connection, channel_id, exit_status)
        :ssh_connection.send_eof(connection, channel_id)
        :ssh_connection.close(connection, channel_id)

        {:stop, channel_id, state}

      false ->
        {:ok, state}
    end
  end

  @impl true
  def terminate(_reason, _state), do: :ok
end
