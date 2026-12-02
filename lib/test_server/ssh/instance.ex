defmodule TestServer.SSH.Instance do
  @moduledoc false

  use GenServer

  alias TestServer.SSH.Server

  def start_link(options) do
    GenServer.start_link(__MODULE__, options)
  end

  def stop(instance) do
    GenServer.stop(instance)
  end

  @spec register(TestServer.instance(), {:channel, keyword(), TestServer.stacktrace()}) ::
          {:ok, %{ref: TestServer.SSH.channel_ref()}}
  def register({TestServer.SSH, instance_pid}, {:channel, options, stacktrace}) do
    Keyword.has_key?(options, :messages) && validate_messages!(options[:messages], stacktrace)

    GenServer.call(instance_pid, {:register, {:channel, options, stacktrace}})
  end

  @spec register(
          TestServer.instance(),
          {:handle, TestServer.SSH.channel_ref(), keyword(), TestServer.stacktrace()}
        ) ::
          {:ok, map()} | {:error, :not_found}
  def register({TestServer.SSH, instance_pid}, {:handle, channel_ref, options, stacktrace}) do
    Keyword.has_key?(options, :match) &&
      TestServer.validate_function_option!(options, :match, 2, stacktrace)

    Keyword.has_key?(options, :to) &&
      TestServer.validate_function_option!(options, :to, [2, 3], stacktrace)

    GenServer.call(instance_pid, {:register, {:handle, channel_ref, options, stacktrace}})
  end

  @message_events ~w(exec data env pty shell eof)a

  defp validate_messages!(messages, stacktrace) when is_list(messages) do
    case Enum.all?(messages, &(&1 in @message_events)) do
      true ->
        :ok

      false ->
        message =
          "expected :messages to contain only #{inspect(@message_events)}, got: #{inspect(messages)}"

        reraise ArgumentError.exception(message), stacktrace
    end
  end

  defp validate_messages!(messages, stacktrace) do
    case messages do
      :all ->
        :ok

      _ ->
        message = "expected :messages to be :all or a list, got: #{inspect(messages)}"

        reraise ArgumentError.exception(message), stacktrace
    end
  end

  @spec dispatch(
          TestServer.instance(),
          {:channel_up, :ssh.channel_id(), :ssh.connection_ref()}
        ) ::
          {:ok,
           %{
             ref: TestServer.SSH.channel_ref(),
             options: keyword(),
             stacktrace: TestServer.stacktrace()
           }}
          | {:error, :not_found}
  def dispatch({TestServer.SSH, instance_pid}, {:channel_up, channel_id, connection}) do
    GenServer.call(instance_pid, {:dispatch, {:channel_up, channel_id, connection}})
  end

  @spec dispatch(
          TestServer.instance(),
          {:handle, TestServer.SSH.channel_ref(), :ssh.connection_ref(),
           :ssh_connection.channel_msg(), TestServer.SSH.state()}
        ) ::
          {:raw, {:ok, TestServer.SSH.state()}}
          | {:raw, {:stop, :ssh.channel_id(), TestServer.SSH.state()}}
          | {:reply, {iodata(), TestServer.SSH.reply_options()}, TestServer.SSH.state()}
          | {:ok, TestServer.SSH.response_options(), TestServer.SSH.state()}
          | {:error, :not_found}
          | {:error, {term(), TestServer.stacktrace()}}
  def dispatch(
        {TestServer.SSH, instance_pid},
        {:handle, channel_ref, connection, message, channel_state}
      ) do
    GenServer.call(
      instance_pid,
      {:dispatch, {:handle, channel_ref, connection, message, channel_state}}
    )
  end

  @spec handlers(TestServer.instance()) :: [map()]
  def handlers({TestServer.SSH, instance_pid}) do
    GenServer.call(instance_pid, :handlers)
  end

  @spec channels(TestServer.instance()) :: [map()]
  def channels({TestServer.SSH, instance_pid}) do
    GenServer.call(instance_pid, :channels)
  end

  @spec options(TestServer.instance()) :: keyword()
  def options({TestServer.SSH, instance_pid}) do
    GenServer.call(instance_pid, :options)
  end

  @spec format_handlers([map()]) :: binary()
  def format_handlers(handlers) do
    TestServer.format_entries_list(handlers, fn handler ->
      Enum.map(handler.stacktrace, &Exception.format_stacktrace_entry/1)
    end)
  end

  @spec format_channels([map()]) :: binary()
  def format_channels(channels) do
    TestServer.format_entries_list(channels, fn channel ->
      Enum.map(channel.stacktrace, &Exception.format_stacktrace_entry/1)
    end)
  end

  @impl true
  def init(options) do
    {protocol_module, options} = Keyword.pop!(options, :protocol_module)
    {caller_stacktrace, options} = Keyword.pop!(options, :caller_stacktrace)

    case Server.start({protocol_module, self()}, options, caller_stacktrace) do
      {:ok, options} ->
        {:ok,
         %{
           options: options,
           channels: [],
           handlers: []
         }}

      {:error, reason} ->
        {:stop, reason}
    end
  end

  @impl true
  def handle_call({:register, {:channel, options, stacktrace}}, _from, state) do
    channel = %{
      ref: make_ref(),
      options: options,
      stacktrace: stacktrace,
      channel_id: nil,
      connection_ref: nil
    }

    {:reply, {:ok, channel}, %{state | channels: state.channels ++ [channel]}}
  end

  def handle_call({:dispatch, {:channel_up, channel_id, connection_ref}}, _from, state) do
    case Enum.find_index(state.channels, &(is_nil(&1.channel_id) and is_nil(&1.connection_ref))) do
      nil ->
        {:reply, {:error, :not_found}, state}

      index ->
        channel = %{
          Enum.at(state.channels, index)
          | channel_id: channel_id,
            connection_ref: connection_ref
        }

        channels = List.replace_at(state.channels, index, channel)

        {:reply, {:ok, Map.take(channel, [:ref, :options, :stacktrace])},
         %{state | channels: channels}}
    end
  end

  def handle_call({:register, {:handle, channel_ref, options, stacktrace}}, _from, state) do
    case Enum.find(state.channels, &(&1.ref == channel_ref)) do
      nil ->
        {:reply, {:error, :not_found}, state}

      _channel ->
        handler = %{
          channel_ref: channel_ref,
          match: Keyword.get(options, :match),
          to: Keyword.fetch!(options, :to),
          stacktrace: stacktrace,
          suspended: false
        }

        {:reply, {:ok, handler}, %{state | handlers: state.handlers ++ [handler]}}
    end
  end

  def handle_call(
        {:dispatch, {:handle, channel_ref, connection, message, channel_state}},
        _from,
        state
      ) do
    {result, state} = run_handlers(message, channel_ref, connection, channel_state, state)

    {:reply, result, state}
  end

  def handle_call(option, _from, state) when option in [:handlers, :channels, :options] do
    {:reply, Map.fetch!(state, option), state}
  end

  defp run_handlers(message, channel_ref, connection, channel_state, state) do
    state.handlers
    |> fetch_match_index([message, channel_state], fn
      %{channel_ref: ^channel_ref, suspended: true} -> false
      %{channel_ref: ^channel_ref, suspended: false} -> true
      %{channel_ref: _other, suspended: _any} -> false
    end)
    |> case do
      {:error, :not_found} ->
        {{:error, :not_found}, state}

      {:error, {exception, stacktrace}} ->
        {{:error, {exception, stacktrace}}, state}

      {:ok, index} ->
        %{to: handler, stacktrace: stacktrace} = Enum.at(state.handlers, index)

        result = try_run_handler(handler, message, connection, channel_state, stacktrace)

        handlers =
          List.update_at(state.handlers, index, fn handler ->
            %{handler | suspended: true}
          end)

        {result, %{state | handlers: handlers}}
    end
  end

  defp fetch_match_index(items, args, callback) do
    items
    |> Enum.find_index(fn %{match: match} = item ->
      callback.(item) && (is_nil(match) || apply(match, args))
    end)
    |> case do
      nil -> {:error, :not_found}
      index -> {:ok, index}
    end
  rescue
    exception -> {:error, {exception, __STACKTRACE__}}
  end

  defp try_run_handler(handler, message, connection, channel_state, stacktrace) do
    message
    |> run_handler(handler, connection, channel_state)
    |> validate_handler_response!(handler, stacktrace)
  rescue
    exception -> {:error, {exception, __STACKTRACE__}}
  end

  defp run_handler(message, handler, connection, channel_state) when is_function(handler, 3) do
    handler.(message, connection, channel_state)
  end

  defp run_handler(message, handler, _connection, channel_state) when is_function(handler, 2) do
    handler.(message, channel_state)
  end

  defp validate_handler_response!(response, handler, stacktrace) when is_function(handler, 3) do
    case response do
      {:ok, state} ->
        {:raw, {:ok, state}}

      {:stop, channel_id, state} ->
        {:raw, {:stop, channel_id, state}}

      _other ->
        reraise RuntimeError.exception("""
                expected valid callback response, got: #{inspect(response)}

                Expected one of:

                  - {:ok, state}
                  - {:stop, channel_id, state}
                """),
                stacktrace
    end
  end

  defp validate_handler_response!(response, handler, stacktrace) when is_function(handler, 2) do
    case response do
      {:reply, {data, options}, state} ->
        validate_handler_response_options!(
          options,
          ~w(exit_status data_type_code close)a,
          stacktrace
        )

        {:reply, {data, options}, state}

      {:reply, data, state} ->
        {:reply, {data, []}, state}

      {:ok, state} ->
        {:ok, [], state}

      {:ok, options, state} ->
        validate_handler_response_options!(options, ~w(exit_status close)a, stacktrace)

        {:ok, options, state}

      _other ->
        reraise RuntimeError.exception("""
                expected valid callback response, got: #{inspect(response)}

                Expected one of:

                  - {:reply, data, state}
                  - {:reply, {data, options}, state}
                  - {:ok, state}
                  - {:ok, options, state}
                """),
                stacktrace
    end
  end

  defp validate_handler_response_options!(options, valid_options, stacktrace) do
    with true <- Keyword.keyword?(options),
         true <- validate_handler_response_options(options, valid_options),
         true <- validate_close_option(options),
         true <- validate_exit_status_option(options),
         true <- validate_data_type_code_option(options) do
      :ok
    else
      false ->
        reraise RuntimeError.exception("""
                expected valid options in callback response, got: #{inspect(options)}

                Valid options: #{inspect(valid_options)}
                """),
                stacktrace
    end
  end

  defp validate_handler_response_options(options, valid_options) do
    case Keyword.validate(options, valid_options) do
      {:ok, _} -> true
      {:error, _} -> false
    end
  end

  defp validate_close_option(options) do
    case Keyword.has_key?(options, :close) do
      true -> is_boolean(Keyword.get(options, :close))
      false -> true
    end
  end

  @max_uint32 0xFFFF_FFFF

  defp validate_exit_status_option(options) do
    case Keyword.has_key?(options, :exit_status) do
      true -> Keyword.get(options, :exit_status) in 0..@max_uint32
      false -> true
    end
  end

  defp validate_data_type_code_option(options) do
    case Keyword.has_key?(options, :data_type_code) do
      true -> Keyword.get(options, :data_type_code) in 0..@max_uint32
      false -> true
    end
  end
end
