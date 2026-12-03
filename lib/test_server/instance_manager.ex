defmodule TestServer.InstanceManager do
  @moduledoc false

  use GenServer

  alias TestServer.InstanceSupervisor

  @type instance_entry :: %{
          caller: pid(),
          instance: {module(), pid()},
          stacktrace: TestServer.stacktrace(),
          monitor: reference(),
          status: :running | {:stopped, TestServer.stacktrace()} | {:exited, term()},
          errors: [{Exception.t(), TestServer.stacktrace()}]
        }

  def start_link(options) do
    GenServer.start_link(__MODULE__, options, name: __MODULE__)
  end

  @spec start_instance(pid(), TestServer.stacktrace(), module(), keyword()) ::
          {:ok, instance_entry()} | {:error, term()}
  def start_instance(caller, stacktrace, protocol_module, options) do
    instance_module = Module.concat(protocol_module, Instance)

    options =
      options
      |> Keyword.put(:protocol_module, protocol_module)
      |> Keyword.put(:caller, caller)
      |> Keyword.put(:stacktrace, stacktrace)

    child_spec = Supervisor.child_spec({instance_module, options}, restart: :temporary)

    case DynamicSupervisor.start_child(InstanceSupervisor, child_spec) do
      {:ok, instance_pid} ->
        instance = {protocol_module, instance_pid}

        GenServer.call(__MODULE__, {:register, {caller, instance, stacktrace}})

      {:error, reason} ->
        {:error, prune_stacktrace(reason)}
    end
  end

  defp prune_stacktrace({exception, [_, _ | _] = stacktrace})
       when is_exception(exception) and is_list(stacktrace) do
    stacktrace =
      Enum.reject(stacktrace, fn
        {:proc_lib, :init_p_do_apply, _, _} -> true
        {:gen_server, :init_it, _, _} -> true
        {_, _, _, _} -> false
      end)

    {exception, stacktrace}
  end

  defp prune_stacktrace(error), do: error

  @spec stop_instance(TestServer.instance(), TestServer.stacktrace()) ::
          {:ok, instance_entry()} | {:error, :not_found} | {:error, instance_entry()}
  def stop_instance(instance, stacktrace) do
    GenServer.call(__MODULE__, {:stop_instance, instance, stacktrace})
  end

  @spec instances_by_caller_protocol(pid(), module()) :: [TestServer.instance()]
  def instances_by_caller_protocol(caller, protocol_module) do
    GenServer.call(__MODULE__, {:instances_by_caller_protocol, caller, protocol_module})
  end

  @spec fetch_instance_entry(TestServer.instance()) ::
          {:ok, instance_entry()} | {:error, :not_found}
  def fetch_instance_entry(instance) do
    GenServer.call(__MODULE__, {:fetch_entry, instance})
  end

  @spec delete_instance_entry(TestServer.instance()) ::
          {:ok, instance_entry()} | {:error, :not_found}
  def delete_instance_entry(instance) do
    GenServer.call(__MODULE__, {:delete_entry, instance})
  end

  @spec add_error(TestServer.instance(), {Exception.t(), TestServer.stacktrace()}) ::
          {:ok, instance_entry()} | {:error, :not_found}
  def add_error(instance, error) do
    GenServer.call(__MODULE__, {:add_error, instance, error})
  end

  @impl true
  def init(_options) do
    {:ok, %{entries: []}}
  end

  @impl true
  def handle_call({:register, {caller, instance, stacktrace}}, _from, state) do
    {_protocol_module, instance_pid} = instance
    monitor = Process.monitor(instance_pid)

    # This ensures monitor is in place before registration returns to caller
    # https://www.erlang.org/doc/apps/erts/erlang.html#is_process_alive/1
    Process.alive?(instance_pid)

    entry = %{
      caller: caller,
      instance: instance,
      stacktrace: stacktrace,
      monitor: monitor,
      status: :running,
      errors: []
    }

    state = %{state | entries: state.entries ++ [entry]}

    {:reply, {:ok, entry}, state}
  end

  def handle_call({:instances_by_caller_protocol, caller, protocol_module}, _from, state) do
    instances =
      state.entries
      |> Enum.filter(fn
        %{instance: {^protocol_module, _instance_pid}, caller: ^caller, status: :running} -> true
        %{instance: _instance, caller: _caller, status: _status} -> false
      end)
      |> Enum.map(& &1.instance)

    {:reply, instances, state}
  end

  def handle_call({:stop_instance, instance, stacktrace}, _from, state) do
    {instance_entries, entries} = Enum.split_with(state.entries, &(&1.instance == instance))

    case instance_entries do
      [] ->
        {:reply, {:error, :not_found}, state}

      [%{status: :running} = entry] ->
        {_protocol_module, instance_pid} = entry.instance
        alive? = Process.alive?(instance_pid)
        monitor = entry.monitor

        DynamicSupervisor.terminate_child(InstanceSupervisor, instance_pid)

        reason =
          receive do
            {:DOWN, ^monitor, :process, ^instance_pid, reason} -> reason
          end

        case {alive?, reason} do
          {true, :shutdown} ->
            updated_entry = %{entry | status: {:stopped, stacktrace}}
            state = %{state | entries: entries ++ [updated_entry]}

            {:reply, {:ok, updated_entry}, state}

          {_, _} ->
            updated_entry = %{entry | status: {:exited, reason}}
            state = %{state | entries: entries ++ [updated_entry]}

            {:reply, {:error, updated_entry}, state}
        end

      [%{status: _status} = entry] ->
        {:reply, {:error, entry}, state}
    end
  end

  def handle_call({:fetch_entry, instance}, _from, state) do
    case Enum.find(state.entries, &(&1.instance == instance)) do
      nil ->
        {:reply, {:error, :not_found}, state}

      %{status: :running} = entry ->
        {entry, state} = synchronize_entry(entry, state)

        {:reply, {:ok, entry}, state}

      %{status: _other} = entry ->
        {:reply, {:ok, entry}, state}
    end
  end

  def handle_call({:delete_entry, instance}, _from, state) do
    case Enum.split_with(state.entries, &(&1.instance == instance)) do
      {[], _entries} ->
        {:reply, {:error, :not_found}, state}

      {[entry], entries} ->
        {:reply, {:ok, entry}, %{state | entries: entries}}
    end
  end

  def handle_call({:add_error, instance, error}, _from, state) do
    case Enum.find_index(state.entries, &(&1.instance == instance)) do
      nil ->
        {:reply, {:error, :not_found}, state}

      index ->
        entry = Enum.at(state.entries, index)
        updated_entry = %{entry | errors: entry.errors ++ [error]}
        entries = List.replace_at(state.entries, index, updated_entry)

        {:reply, {:ok, updated_entry}, %{state | entries: entries}}
    end
  end

  defp synchronize_entry(
         %{status: :running, instance: {_protocol_module, instance_pid}, monitor: monitor} = entry,
         state
       ) do
    case Process.alive?(instance_pid) do
      true ->
        {entry, state}

      false ->
        receive do
          {:DOWN, ^monitor, :process, ^instance_pid, reason} ->
            {[entry], entries} = Enum.split_with(state.entries, &(&1.monitor == monitor))
            updated_entry = %{entry | status: {:exited, reason}}

            {updated_entry, %{state | entries: entries ++ [updated_entry]}}
        end
    end
  end

  @impl true
  def handle_info({:DOWN, monitor, :process, _pid, reason}, state) do
    {monitor_entries, entries} = Enum.split_with(state.entries, &(&1.monitor == monitor))

    monitor_entries =
      case monitor_entries do
        [] ->
          []

        [%{status: :running} = entry] ->
          abnormal_exit?(reason) && Process.exit(entry.caller, reason)

          [%{entry | status: {:exited, reason}}]
      end

    {:noreply, %{state | entries: entries ++ monitor_entries}}
  end

  defp abnormal_exit?(:normal), do: false
  defp abnormal_exit?(:shutdown), do: false
  defp abnormal_exit?({:shutdown, _}), do: false
  defp abnormal_exit?(_), do: true
end
