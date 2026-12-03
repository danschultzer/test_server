defmodule TestServer do
  @external_resource "README.md"
  @moduledoc "README.md"
             |> File.read!()
             |> String.split("<!-- MDOC !-->")
             |> Enum.fetch!(1)
             |> then(&Regex.replace(~r/\[(`[^`]+`)\]\([^)]+\)/, &1, "\\1"))
             |> String.trim()

  require Logger

  @type instance :: {module(), pid()}
  @type stacktrace :: list()
  @type cacerts :: [binary()]
  @type ip_address :: :inet.ip_address() | :any | :loopback
  @type ipfamily :: :inet | :inet6
  @type port_number :: :inet.port_number()

  alias TestServer.InetDB
  alias TestServer.InstanceManager

  @doc false
  def capture_stacktrace do
    {:current_stacktrace, stacktrace} = Process.info(self(), :current_stacktrace)
    [{Process, :info, _, _}, {__MODULE__, _, _, _} | stacktrace] = stacktrace

    Enum.take_while(stacktrace, fn
      {ExUnit.Runner, _, _, _} -> false
      _ -> true
    end)
  end

  @doc false
  def capture_caller_stacktrace(protocol_module) do
    stacktrace =
      case capture_stacktrace() do
        [{__MODULE__, :capture_caller_stacktrace, 1, _} | stacktrace] -> stacktrace
        stacktrace -> stacktrace
      end

    filter_protocol_stacktrace(stacktrace, protocol_module)
  end

  @doc false
  def filter_protocol_stacktrace(stacktrace, protocol_module) do
    Enum.drop_while(stacktrace, fn
      {^protocol_module, _, _, _} -> true
      _ -> false
    end)
  end

  @doc false
  def start_instance(protocol_module, start_stacktrace, options, verify_instance_fn) do
    caller_stacktrace = filter_protocol_stacktrace(start_stacktrace, protocol_module)

    options =
      options
      |> Keyword.put(:caller_stacktrace, caller_stacktrace)
      |> Keyword.put(:log, validate_log_option!(options, caller_stacktrace))

    case ExUnit.fetch_test_supervisor() do
      {:ok, _sup} ->
        start_with_ex_unit(protocol_module, start_stacktrace, options, verify_instance_fn)

      :error ->
        message = "expected function to be called inside an ExUnit test process"

        reraise ArgumentError.exception(message: message), caller_stacktrace
    end
  end

  defp start_with_ex_unit(protocol_module, start_stacktrace, options, verify_instance_fn) do
    caller = self()

    case InstanceManager.start_instance(caller, start_stacktrace, protocol_module, options) do
      {:ok, %{instance: instance}} ->
        put_ex_unit_on_exit_callback(instance, start_stacktrace, verify_instance_fn)

        {:ok, instance}

      {:error, {exception, stacktrace}} when is_exception(exception) ->
        reraise exception, stacktrace

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp put_ex_unit_on_exit_callback(instance, start_stacktrace, verify_instance_fn) do
    {protocol_module, _instance_pid} = instance

    ExUnit.Callbacks.on_exit({TestServer, instance}, fn ->
      errors =
        run_verify_instance(instance, start_stacktrace, protocol_module, verify_instance_fn)

      _ = InstanceManager.delete_instance_entry(instance)
      :ok = raise_error!(errors)
    end)
  end

  defp run_verify_instance(instance, start_stacktrace, protocol_module, verify_instance_fn) do
    verify_errors =
      case InstanceManager.fetch_instance_entry(instance) do
        {:ok, %{status: :running}} ->
          capture_exceptions(instance, [verify_instance_fn, &protocol_module.stop(&1)])

        {:ok, %{status: {:stopped, _stacktrace}}} ->
          []

        {:ok, %{status: {:exited, _reason}} = entry} ->
          capture_exceptions(entry, &raise_instance_exited!/1)

        {:error, :not_found} ->
          capture_exceptions([instance, start_stacktrace], &raise_instance_not_found!/2)
      end

    recorded_errors =
      case InstanceManager.fetch_instance_entry(instance) do
        {:ok, %{errors: errors}} -> errors
        {:error, :not_found} -> []
      end

    recorded_errors ++ verify_errors
  end

  defp capture_exceptions(args, funs) do
    funs
    |> List.wrap()
    |> Enum.reduce([], fn fun, acc ->
      case capture_exception(args, fun) do
        :ok -> acc
        {:error, error} -> acc ++ [error]
      end
    end)
  end

  defp capture_exception(args, fun) do
    apply(fun, List.wrap(args))

    :ok
  rescue
    exception -> {:error, {exception, __STACKTRACE__}}
  catch
    :exit, reason -> {:error, {:exit, {reason, __STACKTRACE__}}}
  end

  defp raise_instance_exited!(%{
         instance: instance,
         status: {:exited, reason},
         stacktrace: stacktrace
       }) do
    reraise RuntimeError.exception("""
            expected #{format_instance(instance)} to be running, but it exited

            #{format_exit(reason)}
            """),
            stacktrace
  end

  defp format_exit({:shutdown, {exception, stacktrace}})
       when is_exception(exception) and is_list(stacktrace) do
    Exception.format(:error, exception, stacktrace)
  end

  defp format_exit(reason), do: Exception.format_exit(reason)

  defp raise_instance_not_found!(instance, stacktrace) do
    reraise RuntimeError.exception(
              "expected #{format_instance(instance)} to be a TestServer-managed instance"
            ),
            stacktrace
  end

  defp raise_error!(errors) do
    Enum.each(errors, fn
      {:exit, {reason, stacktrace}} -> :erlang.raise(:exit, reason, stacktrace)
      {exception, stacktrace} -> reraise(exception, stacktrace)
    end)
  end

  @doc false
  def format_instance({protocol_module, instance_pid}) do
    instance_module = Module.concat(protocol_module, Instance)

    "#{inspect(instance_module)} #{inspect(instance_pid)}"
  end

  @doc false
  def format_entries_list(entries, render_fn) do
    entries
    |> Enum.with_index()
    |> Enum.map(fn {entry, index} ->
      "  ##{index + 1}: #{Enum.join(render_fn.(entry), "\n      ")}"
    end)
    |> then(fn lines ->
      case Enum.any?(lines, &String.contains?(&1, "\n")) do
        true -> Enum.join(lines, "\n\n")
        false -> Enum.join(lines, "\n")
      end
    end)
  end

  @doc false
  def supervise_server(server_pid, shutdown_fn) do
    parent = self()

    supervisor_pid =
      spawn_link(fn ->
        false = Process.flag(:trap_exit, true)
        monitor = Process.monitor(server_pid)

        # This ensures monitor is in place before caller can continue
        # https://www.erlang.org/doc/apps/erts/erlang.html#is_process_alive/1
        Process.alive?(server_pid)

        send(parent, {self(), :done})

        receive do
          {:DOWN, ^monitor, :process, ^server_pid, reason} -> exit({:shutdown, reason})
          {:EXIT, _pid, _reason} -> shutdown_fn.(server_pid)
        end
      end)

    receive do
      {^supervisor_pid, :done} -> :ok
      {:EXIT, ^supervisor_pid, reason} -> exit(reason)
    end
  end

  @doc false
  def raise_start_failure!(protocol_module, options, reason, stacktrace) do
    reraise RuntimeError.exception("""
            expected #{inspect(protocol_module)} instance#{format_address(options)} to start

            #{Exception.format_exit(reason)}
            """),
            stacktrace
  end

  defp format_address(options) do
    case {Keyword.get(options, :ip, :any), Keyword.get(options, :port)} do
      {:any, nil} -> ""
      {:any, port} -> " on port #{port}"
      {ip, nil} -> " on #{format_ip(ip)}"
      {ip, port} -> " on #{format_ip(ip)}:#{port}"
    end
  end

  defp format_ip({_, _, _, _} = ip), do: :inet.ntoa(ip)
  defp format_ip({_, _, _, _, _, _, _, _} = ip), do: "[#{:inet.ntoa(ip)}]"
  defp format_ip(:loopback), do: "localhost"

  @doc false
  def assert_instance_alive!(instance, stacktrace) do
    case InstanceManager.fetch_instance_entry(instance) do
      {:ok, %{status: :running} = entry} ->
        entry

      {:ok, %{status: {:stopped, stop_stacktrace}}} ->
        raise_instance_stopped!(instance, stop_stacktrace, stacktrace)

      {:ok, %{status: {:exited, _reason}} = entry} ->
        raise_instance_exited!(entry)

      {:error, :not_found} ->
        raise_instance_not_found!(instance, stacktrace)
    end
  end

  defp raise_instance_stopped!(instance, stop_stacktrace, stacktrace) do
    message = "expected #{format_instance(instance)} to be running, but it was stopped"

    message =
      case stop_stacktrace do
        [{m, f, a, location} | _] ->
          """
          #{message}

          Stopped at #{Exception.format_file_line(location[:file], location[:line])} #{Exception.format_mfa(m, f, a)}
          """

        _ ->
          message
      end

    reraise RuntimeError.exception(message), stacktrace
  end

  @doc false
  def get_or_start_current_instance(protocol_module, function, stacktrace) do
    case get_current_instance(protocol_module, function, stacktrace) do
      nil -> protocol_module.start!()
      instance -> instance
    end
  end

  @doc false
  def get_current_instance(protocol_module, {f, a}, stacktrace) do
    case InstanceManager.instances_by_caller_protocol(self(), protocol_module) do
      [] -> nil
      [instance] -> instance
      instances -> raise_multiple_instances_error!(instances, protocol_module, {f, a}, stacktrace)
    end
  end

  defp raise_multiple_instances_error!(instances, protocol_module, {f, a}, stacktrace) do
    message =
      """
      expected exactly one instance to be running, got #{length(instances)}

      Pass the instance to #{Exception.format_mfa(protocol_module, f, a)} when running multiple instances.

      The following instances are currently running:

      #{format_instances(instances, protocol_module)}
      """

    reraise RuntimeError.exception(message: message), stacktrace
  end

  defp format_instances(instances, protocol_module) do
    format_entries_list(instances, fn instance ->
      instance_module = Module.concat(protocol_module, Instance)
      options = instance_module.options(instance)
      stacktrace = Keyword.fetch!(options, :stacktrace)

      {m, f, a, location} =
        case filter_protocol_stacktrace(stacktrace, protocol_module) do
          [] -> List.last(stacktrace)
          [entry | _rest] -> entry
        end

      [
        format_instance(instance),
        "started at #{Exception.format_file_line(location[:file], location[:line])} #{Exception.format_mfa(m, f, a)}"
      ]
    end)
  end

  @doc false
  def fetch_protocol_instance!(protocol_module, {f, a}, stacktrace) do
    instance_module = Module.concat(protocol_module, Instance)

    case InstanceManager.instances_by_caller_protocol(self(), protocol_module) do
      [] ->
        reraise "expected #{inspect(instance_module)} to be running", stacktrace

      [instance] ->
        instance

      instances ->
        raise_multiple_instances_error!(instances, protocol_module, {f, a}, stacktrace)
    end
  end

  @doc false
  def stop_instance(instance, stacktrace) do
    case InstanceManager.stop_instance(instance, stacktrace) do
      {:ok, %{status: {:stopped, _stacktrace}}} ->
        :ok

      {:error, :not_found} ->
        raise_instance_not_found!(instance, stacktrace)

      {:error, %{status: {:stopped, stop_stacktrace}}} ->
        raise_instance_stopped!(instance, stop_stacktrace, stacktrace)

      {:error, %{status: {:exited, _reason}} = entry} ->
        raise_instance_exited!(entry)
    end
  end

  @doc false
  def validate_options!(options, keys, caller_stacktrace) do
    Keyword.validate!(options, keys)
  rescue
    exception in ArgumentError ->
      reraise exception, caller_stacktrace
  end

  @doc false
  def validate_port!(options, stacktrace) do
    port = Keyword.get(options, :port, 0)

    unless is_integer(port) and port >= 0 and port <= 65_535 do
      message = "expected :port to be an integer from 0 to 65535, got: #{inspect(port)}"

      reraise ArgumentError.exception(message: message), stacktrace
    end

    port
  end

  @doc false
  def validate_ip!(options, stacktrace) do
    ipfamily = validate_ipfamily!(options, stacktrace)
    ip = validate_ip!(options, Keyword.get(options, :ipfamily), stacktrace)

    {ipfamily, ip}
  end

  defp validate_ipfamily!(options, stacktrace) do
    ip = Keyword.get(options, :ip)
    ipfamily = Keyword.get(options, :ipfamily, ipfamily(ip))

    case ipfamily do
      :inet ->
        :inet

      :inet6 ->
        :inet6

      other ->
        message = "expected :ipfamily to be one of :inet or :inet6, got: #{inspect(other)}"

        reraise ArgumentError.exception(message: message), stacktrace
    end
  end

  defp ipfamily({_, _, _, _, _, _, _, _}), do: :inet6
  defp ipfamily(_other), do: :inet

  defp validate_ip!(options, ipfamily, stacktrace) when is_list(options) do
    ip = Keyword.get(options, :ip, :loopback)

    case {ip, ipfamily} do
      {{_, _, _, _}, ipfamily} when ipfamily in [:inet, nil] ->
        ip

      {{_, _, _, _, _, _, _, _}, ipfamily} when ipfamily in [:inet6, nil] ->
        ip

      {ip, _} when ip in [:loopback, :any] ->
        ip

      {_ip, :inet} ->
        message = "expected :ip to be an IPv4 tuple, got: #{inspect(ip)}"

        reraise ArgumentError.exception(message: message), stacktrace

      {_ip, :inet6} ->
        message = "expected :ip to be an IPv6 tuple, got: #{inspect(ip)}"

        reraise ArgumentError.exception(message: message), stacktrace

      {_ip, nil} ->
        message = "expected :ip to be an IP tuple, :any, or :loopback, got: #{inspect(ip)}"

        reraise ArgumentError.exception(message: message), stacktrace
    end
  end

  @doc false
  def validate_function_option!(options, option, arity, stacktrace) do
    value = Keyword.get(options, option)
    arities = List.wrap(arity)

    case Enum.any?(arities, &is_function(value, &1)) do
      true ->
        :ok

      false ->
        message =
          "expected #{inspect(option)} to be a #{Enum.join(arities, " or ")}-arity function, got: #{inspect(value)}"

        reraise ArgumentError.exception(message: message), stacktrace
    end
  end

  @doc false
  def validate_timeout!(options, default_timeout, stacktrace) do
    timeout = Keyword.get(options, :timeout, default_timeout)

    case is_integer(timeout) and timeout > 0 do
      true ->
        timeout

      false ->
        message = "expected :timeout to be a positive integer, got: #{inspect(timeout)}"

        reraise ArgumentError.exception(message: message), stacktrace
    end
  end

  @log_levels ~w(emergency alert critical error warning notice info debug)a
  @log @log_levels ++ [false]

  defp validate_log_option!(options, stacktrace) do
    case Keyword.get(options, :log, :warning) do
      log when log in @log ->
        log

      other ->
        message =
          "expected :log to be one of #{Enum.map_join(@log, ", ", &inspect/1)}, got: #{inspect(other)}"

        reraise ArgumentError.exception(message: message), stacktrace
    end
  end

  @doc false
  def validate_log_level!(:none, _stacktrace), do: :ok
  def validate_log_level!(:all, _stacktrace), do: :ok
  def validate_log_level!(level, _stacktrace) when level in @log_levels, do: :ok

  def validate_log_level!(level, stacktrace) do
    message =
      "expected :log_level in :daemon to be one of #{Enum.map_join(@log_levels ++ [:none, :all], ", ", &inspect/1)}, got: #{inspect(level)}"

    reraise ArgumentError.exception(message: message), stacktrace
  end

  @doc false
  def split_atom_options_with_ipfamily(options, ipfamily_options) do
    {atoms, options} = Enum.split_with(options, &is_atom/1)

    atoms =
      case atoms -- ~w(inet inet6)a do
        ^atoms ->
          atoms ++ List.wrap(Keyword.get(ipfamily_options, :ipfamily))

        _atoms ->
          atoms
      end

    {atoms, options}
  end

  @doc false
  def add_host(options, stacktrace) do
    case Keyword.fetch(options, :host) do
      :error -> "localhost"
      {:ok, name} -> do_add_host(name, options, stacktrace)
    end
  end

  defp do_add_host(name, options, stacktrace) when is_binary(name) do
    ipfamily = Keyword.get(options, :ipfamily)
    ip = resolve_ip(Keyword.get(options, :ip), ipfamily)
    ipfamily = resolve_ipfamily(ip)

    case InetDB.add_host(ip, name, ipfamily) do
      :ok ->
        :ok

      {:error, ips} ->
        message = "expected :host not to resolve to an IP address, got: #{inspect(ips)}"

        reraise ArgumentError.exception(message: message), stacktrace
    end

    name
  end

  defp do_add_host(name, _options, stacktrace) do
    message = "expected :host to be a binary, got: #{inspect(name)}"

    reraise ArgumentError.exception(message: message), stacktrace
  end

  defp resolve_ip({0, 0, 0, 0}, _inet), do: {127, 0, 0, 1}
  defp resolve_ip({0, 0, 0, 0, 0, 0, 0, 0}, _inet), do: {0, 0, 0, 0, 0, 0, 0, 1}
  defp resolve_ip({_, _, _, _} = ip, _inet), do: ip
  defp resolve_ip({_, _, _, _, _, _, _, _} = ip, _inet), do: ip
  defp resolve_ip(_, :inet6), do: {0, 0, 0, 0, 0, 0, 0, 1}
  defp resolve_ip(_, :inet), do: {127, 0, 0, 1}
  defp resolve_ip(_, nil), do: {127, 0, 0, 1}

  defp resolve_ipfamily({_, _, _, _, _, _, _, _}), do: :inet6
  defp resolve_ipfamily({_, _, _, _}), do: :inet

  @doc false
  def put_tls_options(options, x509_opts \\ []) do
    tls_options = Keyword.get(options, :tls, [])

    case Keyword.take(tls_options, [:key, :keyfile]) do
      [] ->
        suite = X509.Test.Suite.new(x509_opts)
        type = elem(suite.server_key, 0)
        server_key = X509.PrivateKey.to_der(suite.server_key)
        cert = X509.Certificate.to_der(suite.valid)

        tls =
          [
            key: {type, server_key},
            cert: cert,
            cacerts: suite.chain ++ suite.cacerts
          ]

        options
        |> Keyword.put(:tls, Keyword.merge(tls, tls_options))
        |> Keyword.put(:cacerts, suite.cacerts)

      _any ->
        options
    end
  end

  @doc false
  def report_error(instance, error, options) do
    {:ok, _entry} = InstanceManager.add_error(instance, error)

    {exception, stacktrace} = error
    message = Exception.format(:error, exception, stacktrace)

    case Keyword.fetch!(options, :log) do
      false -> :ok
      level -> Logger.log(level, message, domain: [:test_server])
    end

    Exception.format_banner(:error, exception, stacktrace)
  end
end
