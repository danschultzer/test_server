defmodule TestServer.HTTP.Server do
  @moduledoc """
  HTTP server adapter behaviour.

  Defines the behaviour for custom HTTP server adapters used by
  `TestServer.HTTP`.

  ## Usage

      defmodule MyApp.MyHTTPServer do
        @behaviour TestServer.HTTP.Server

        @impl TestServer.HTTP.Server
        def start(instance, port, scheme, options, server_options) do
          my_http_server_options =
            options
            |> Keyword.take([:ipfamily, :ip])
            |> Keyword.merge(server_options)
            |> Keyword.put(:port, port)
            |> Keyword.put(:scheme, scheme)
            |> Keyword.put(:plug, {TestServer.HTTP.Plug, {__MODULE__, [], instance}})

          case MyHTTPServer.start(my_http_server_options) do
            {:ok, server_pid} ->
              {:ok, address} = MyHTTPServer.get_address(server_pid)

              {:ok, server_pid, address, my_http_server_options, &MyHTTPServer.stop/1}

            {:error, reason} ->
              {:error, reason}
          end
        end

        @impl TestServer.HTTP.Server
        # Return the PID of the process handling the request
        def socket_pid(%{adapter: {_, data}}), do: data.pid
      end
  """
  @type scheme :: :http | :https
  @type options :: [ip: TestServer.ip_address(), ipfamily: TestServer.ipfamily(), tls: keyword()]
  @type server_options :: keyword()
  @type address :: {TestServer.ip_address(), TestServer.port_number()}
  @type shutdown_fun :: (server_pid :: pid() -> :ok)

  @callback start(
              TestServer.instance(),
              TestServer.port_number(),
              scheme(),
              options(),
              server_options()
            ) ::
              {:ok, server_pid :: pid(), bind_address :: address(), server_options(),
               shutdown_fun()}
              | {:error, term()}

  @callback socket_pid(Plug.Conn.t()) :: pid()

  @doc false
  @spec start(TestServer.instance(), keyword(), TestServer.stacktrace()) ::
          {:ok, keyword()} | {:error, term()}
  def start(instance, options, caller_stacktrace) do
    scheme = validate_scheme!(options, caller_stacktrace)
    port = TestServer.validate_port!(options, caller_stacktrace)
    {ipfamily, ip} = TestServer.validate_ip!(options, caller_stacktrace)
    options = put_tls_options(options, scheme)
    {mod, server_options} = validate_http_server_option!(options, caller_stacktrace)

    test_server_options =
      options
      |> Keyword.take([:tls])
      |> Keyword.put(:ipfamily, ipfamily)
      |> Keyword.put(:ip, ip)

    case mod.start(instance, port, scheme, test_server_options, server_options) do
      {:ok, server_pid, {ip, port}, server_options, on_exit_fn} ->
        :ok = TestServer.supervise_server(server_pid, on_exit_fn)

        options =
          options
          |> Keyword.put(:scheme, scheme)
          |> Keyword.put(:ip, ip)
          |> Keyword.put(:port, port)
          |> Keyword.put(:http_server, {mod, server_options})
          |> Keyword.put(:server, server_pid)

        {:ok, options}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp put_tls_options(options, :https), do: TestServer.put_tls_options(options)
  defp put_tls_options(options, :http), do: options

  defp validate_scheme!(options, stacktrace) do
    scheme = Keyword.get(options, :scheme, :http)

    case scheme in [:http, :https] do
      true ->
        scheme

      false ->
        message = "expected :scheme to be :http or :https, got: #{inspect(scheme)}"

        reraise ArgumentError.exception(message: message), stacktrace
    end
  end

  defp validate_http_server_option!(options, stacktrace) do
    case options[:http_server] ||
           Application.get_env(:test_server, :http_server) ||
           default_http_server() do
      {mod, server_options} when is_atom(mod) and is_list(server_options) ->
        {mod, server_options}

      other ->
        message = "expected :http_server to be a {module, options} tuple, got: #{inspect(other)}"

        reraise ArgumentError.exception(message: message), stacktrace
    end
  end

  defp default_http_server do
    cond do
      Code.ensure_loaded?(TestServer.HTTP.Server.Bandit) ->
        {TestServer.HTTP.Server.Bandit, []}

      Code.ensure_loaded?(TestServer.HTTP.Server.Plug.Cowboy) ->
        {TestServer.HTTP.Server.Plug.Cowboy, []}

      true ->
        {TestServer.HTTP.Server.Httpd, []}
    end
  end
end
