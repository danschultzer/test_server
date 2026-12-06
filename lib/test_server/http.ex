defmodule TestServer.HTTP do
  @external_resource "lib/test_server/http/README.md"
  @moduledoc "lib/test_server/http/README.md"
             |> File.read!()
             |> String.split("<!-- MDOC !-->")
             |> Enum.fetch!(1)
             |> String.trim()

  alias Plug.Conn
  alias TestServer.HTTP.Instance

  @type plug :: plug_module() | plug_fun()
  @type plug_module :: module() | {module(), Plug.opts()}
  @type plug_fun :: (conn :: Plug.Conn.t() -> Plug.Conn.t())

  @typedoc "An anonymous function that matches a request."
  @type match_fun :: (conn :: Plug.Conn.t() -> boolean())

  @typedoc "An anonymous function that processes a request."
  @type handler_fun :: (conn :: Plug.Conn.t() -> Plug.Conn.t())

  @opaque websocket :: {TestServer.instance(), reference()}
  @type websocket_frame :: {:text | :binary, iodata()}
  @type websocket_state :: term()

  @typedoc "An anonymous function that matches a websocket frame."
  @type websocket_match_fun :: (frame :: websocket_frame(), state :: websocket_state() ->
                                  boolean())

  @typedoc "An anonymous function that processes a websocket frame."
  @type websocket_handler_fun :: (frame :: websocket_frame(), state :: websocket_state() ->
                                    websocket_reply())

  @type websocket_reply ::
          {:reply, websocket_frame(), websocket_state()} | {:ok, websocket_state()}

  @typedoc "An anonymous function that sends a websocket frame."
  @type websocket_send_fun :: (state :: websocket_state() -> websocket_reply())

  @doc """
  Same as `start/1`, but returns the instance and raises on failure.
  """
  @spec start!(keyword()) :: TestServer.instance()
  def start!(options \\ []) do
    caller_stacktrace = TestServer.capture_caller_stacktrace(__MODULE__)

    case start(options) do
      {:ok, instance} ->
        instance

      {:error, reason} ->
        TestServer.raise_start_failure!(__MODULE__, options, reason, caller_stacktrace)
    end
  end

  @doc """
  Starts a test server HTTP instance.

  The instance will be terminated when the test case finishes. Error is
  returned if the server cannot be started. Invalid options will raise.

  ## Options

    * `:scheme`           - an atom for the http scheme. Defaults to `:http`;

    * `:port`        - integer of port number. Defaults to `0` which selects a
      random port;

    * `:ip`               - a `t:TestServer.ip_address/0` the server will bind
      to. IP in `:http_server` option takes precedence. Defaults to
      `:loopback`;

    * `:ipfamily`    - the IP address type to use, either `:inet` or `:inet6`.
       IP address type in `:http_server` option takes precedence.  Defaults to
       `:inet6` if `:ip` is IPv6 format, otherwise `:inet`;

    * `:tls`         - options for TLS configuration passed directly to the
      webserver. When `scheme: :https` defaults to
      `[key: key, cert: cert, cacerts: cacerts]` with generated certificates
      when neither `:key` nor `:keyfile` is set in `:tls`. The generated CA
      certificates can be fetched from `cacerts/0`;

    * `:http_server` - HTTP server configuration. Defaults to
      `{TestServer.HTTP.Server.Bandit, []}`,
      `{TestServer.HTTP.Server.Plug.Cowboy, []}`, or
      `{TestServer.HTTP.Server.Httpd, []}` depending on which web server is
      available in the project dependencies;

    * `:log`         - The log level for the instance when errors occur.
      Defaults to `:warning`, can be set to false to disable it.;

  ## Examples

      TestServer.HTTP.start!(
        scheme: :https,
        ipfamily: :inet6,
        http_server: {TestServer.HTTP.Server.Bandit, [http_options: [compress: false]]}
      )

      TestServer.HTTP.handle(
        to: fn conn ->
          assert conn.remote_ip == {0, 0, 0, 0, 0, 0, 0, 1}

          Plug.Conn.resp(conn, 200, to_string(Plug.Conn.get_http_protocol(conn)))
        end
      )

      req_options = [
        connect_options: [
          transport_opts: [cacerts: TestServer.HTTP.cacerts()],
          protocols: [:http2]
        ]
      ]

      assert {:ok, %Req.Response{status: 200, body: "HTTP/2"}} =
               Req.get(TestServer.HTTP.url(), req_options)
  """
  @spec start(keyword()) :: {:ok, TestServer.instance()} | {:error, term()}
  def start(options \\ []) do
    stacktrace = TestServer.capture_stacktrace()
    caller_stacktrace = TestServer.filter_protocol_stacktrace(stacktrace, __MODULE__)

    TestServer.validate_options!(
      options,
      [
        :scheme,
        :port,
        :ip,
        :ipfamily,
        :http_server,
        :tls,
        :log
      ],
      caller_stacktrace
    )

    TestServer.start_instance(__MODULE__, stacktrace, options, &verify_instance!/1)
  end

  defp verify_instance!(instance) do
    start_stacktrace = instance |> Instance.options() |> Keyword.fetch!(:stacktrace)

    verify_handlers!(instance, start_stacktrace)
    verify_websocket_handlers!(instance, start_stacktrace)
  end

  defp verify_handlers!(instance, start_stacktrace) do
    instance
    |> Instance.handlers()
    |> Enum.reject(& &1.suspended)
    |> case do
      [] ->
        :ok

      active_handlers ->
        reraise RuntimeError.exception("""
                expected to receive a request before the test ended

                The following handlers are active:

                #{Instance.format_handlers(active_handlers)}
                """),
                start_stacktrace
    end
  end

  defp verify_websocket_handlers!(instance, start_stacktrace) do
    instance
    |> Instance.websocket_handlers()
    |> Enum.reject(& &1.suspended)
    |> case do
      [] ->
        :ok

      active_websocket_handlers ->
        reraise RuntimeError.exception("""
                expected to receive a frame before the test ended

                The following websocket handlers are active:

                #{Instance.format_websocket_handlers(active_websocket_handlers)}
                """),
                start_stacktrace
    end
  end

  @doc """
  Shuts down the current test server.

  Stopping the server discards outstanding expectations. Errors already
  recorded still fail the test during teardown.

  ## Examples

      _instance = TestServer.HTTP.start!()
      url = TestServer.HTTP.url()
      :ok = TestServer.HTTP.stop()

      assert {:error, %Req.TransportError{}} = Req.get(url, retry: false)
  """
  @spec stop() :: :ok
  def stop do
    stacktrace = TestServer.capture_caller_stacktrace(__MODULE__)
    instance = TestServer.fetch_protocol_instance!(__MODULE__, {:stop, 1}, stacktrace)

    stop(instance)
  end

  @doc """
  Shuts down a test server instance.

  See `stop/0` for more.
  """
  @spec stop(TestServer.instance()) :: :ok
  def stop({__MODULE__, _instance_pid} = instance) do
    stacktrace = TestServer.capture_caller_stacktrace(__MODULE__)
    _ = TestServer.assert_instance_alive!(instance, stacktrace)
    server_pid = instance |> Instance.options() |> Keyword.fetch!(:server)
    monitor = Process.monitor(server_pid)

    TestServer.stop_instance(instance, stacktrace)

    receive do
      {:DOWN, ^monitor, :process, ^server_pid, _reason} -> :ok
    after
      5_000 -> raise "expected HTTP server #{inspect(server_pid)} to shut down"
    end
  end

  @doc "Equivalent to `url/1` with empty path."
  @spec url() :: binary()
  def url, do: url("")

  @doc """
  Returns the URL for current test server.

  ## Options

    * `:host` - binary host value. The host name will be registered with the
      instance's IP in the `m::inet` lookup file and removed once no more
      processes that registered it are alive. Defaults to `"localhost"`.

  ## Examples

      TestServer.HTTP.start!(port: 4444)

      assert TestServer.HTTP.url() == "http://localhost:4444"
      assert TestServer.HTTP.url("/test") == "http://localhost:4444/test"
      assert TestServer.HTTP.url(host: "example.test") == "http://example.test:4444"
  """
  @spec url(uri_path :: binary() | keyword() | TestServer.instance()) :: binary()
  def url(path) when is_binary(path), do: url(path, [])
  def url(options) when is_list(options), do: url("", options)
  def url({__MODULE__, _instance_pid} = instance), do: url(instance, [])

  @doc "Equivalent to `url/3` with current instance, empty path, or empty options."
  @spec url(uri_path :: binary(), keyword()) :: binary()
  def url(path, options) when is_binary(path) and is_list(options) do
    stacktrace = TestServer.capture_caller_stacktrace(__MODULE__)
    instance = TestServer.fetch_protocol_instance!(__MODULE__, {:url, 2}, stacktrace)

    url(instance, path, options)
  end

  @spec url(TestServer.instance(), uri_path :: binary()) :: binary()
  def url({__MODULE__, _instance_pid} = instance, path) when is_binary(path),
    do: url(instance, path, [])

  @spec url(TestServer.instance(), keyword()) :: binary()
  def url({__MODULE__, _instance_pid} = instance, options) when is_list(options),
    do: url(instance, "", options)

  @doc """
  Returns the URL for a test server instance.

  See `url/1` for options.
  """
  @spec url(TestServer.instance(), uri_path :: binary(), keyword()) :: binary()
  def url({__MODULE__, _instance_pid} = instance, path, options)
      when is_binary(path) and is_list(options) do
    stacktrace = TestServer.capture_caller_stacktrace(__MODULE__)
    options = TestServer.validate_options!(options, [:host], stacktrace)
    _entry = TestServer.assert_instance_alive!(instance, stacktrace)
    path = validate_path!(path, stacktrace)

    options =
      instance
      |> Instance.options()
      |> Keyword.take(~w(scheme port ip ipfamily)a)
      |> Keyword.merge(options)

    {scheme, options} = Keyword.pop(options, :scheme)
    port = Keyword.fetch!(options, :port)
    host = TestServer.add_host(options, stacktrace)

    "#{scheme}://#{host}:#{port}#{path}"
  end

  defp validate_path!("", _stacktrace), do: ""
  defp validate_path!("/" <> _ = path, _stacktrace), do: path
  defp validate_path!("?" <> _ = path, _stacktrace), do: path
  defp validate_path!("#" <> _ = path, _stacktrace), do: path

  defp validate_path!(path, stacktrace) do
    message =
      "expected path to start with /, got: #{inspect(path)}"

    reraise ArgumentError.exception(message), stacktrace
  end

  @doc """
  Fetches the generated CA certificates for the current test server.

  ## Examples

      TestServer.HTTP.start!(scheme: :https)
      TestServer.HTTP.handle()

      cacerts = TestServer.HTTP.cacerts()
      req_options = [connect_options: [transport_opts: [cacerts: cacerts]]]

      assert {:ok, %Req.Response{status: 200, body: "HTTP/1.1"}} =
               Req.get(TestServer.HTTP.url(), req_options)
  """
  @spec cacerts() :: TestServer.cacerts()
  def cacerts do
    stacktrace = TestServer.capture_caller_stacktrace(__MODULE__)
    instance = TestServer.fetch_protocol_instance!(__MODULE__, {:cacerts, 1}, stacktrace)

    cacerts(instance)
  end

  @doc """
  Fetches the generated CA certificates for a test server instance.

  See `cacerts/0` for more.
  """
  @spec cacerts(TestServer.instance()) :: TestServer.cacerts()
  def cacerts({__MODULE__, _instance_pid} = instance) do
    stacktrace = TestServer.capture_caller_stacktrace(__MODULE__)
    _entry = TestServer.assert_instance_alive!(instance, stacktrace)
    options = Instance.options(instance)

    cond do
      Keyword.fetch!(options, :scheme) != :https ->
        message =
          "expected #{TestServer.format_instance(instance)} to be running with [scheme: :https] option"

        reraise RuntimeError.exception(message), stacktrace

      not Keyword.has_key?(options, :cacerts) ->
        message =
          "expected #{TestServer.format_instance(instance)} to have generated CA certificates, but it was started with custom TLS key in `:tls` option"

        reraise RuntimeError.exception(message), stacktrace

      true ->
        Keyword.fetch!(options, :cacerts)
    end
  end

  @doc """
  Adds a plug to the current test server.

  This `t:plug/0` will be called for all requests before a handler is matched.

  ## Examples

      TestServer.HTTP.plug(MyPlug)

      TestServer.HTTP.plug(fn conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn, [])

        %{conn | body_params: Jason.decode!(body)}
      end)
  """
  @spec plug(plug_module() | plug_fun()) :: :ok
  def plug(plug) do
    stacktrace = TestServer.capture_caller_stacktrace(__MODULE__)
    instance = TestServer.get_or_start_current_instance(__MODULE__, {:plug, 2}, stacktrace)

    plug(instance, plug)
  end

  @doc """
  Adds a plug to a test server instance.

  See `plug/1` for more.
  """
  @spec plug(TestServer.instance(), plug_module() | plug_fun()) :: :ok
  def plug({__MODULE__, _instance_pid} = instance, plug) do
    stacktrace = TestServer.capture_caller_stacktrace(__MODULE__)
    _entry = TestServer.assert_instance_alive!(instance, stacktrace)
    {:ok, _plug} = Instance.register(instance, {:plug, plug, stacktrace})

    :ok
  end

  @doc "Equivalent to `handle/1` with empty options."
  @spec handle() :: :ok
  def handle, do: handle([])

  @doc """
  Adds a request handler to the current test server.

  Handlers are matched FIFO (first in, first out). Any requests not matched by
  a handler, or any handlers not consumed by a request, will raise an error in
  the test case.

  ## Options

    * `:path`      - matches the handler against a specific path defined as a
      binary. The path can also be passed as the first argument. Defaults to
      any path;

    * `:method`    - matches the handler against some specific HTTP method(s)
      specified as an atom, like `:get` or `:put`, or a list, like
      `[:get, :post]`. Defaults to any method;

    * `:match`     - an `t:match_fun/0` function that returns a boolean.
      Defaults to matching anything;

    * `:to`        - a `t:handler_fun/0` or `t:plug/0` that will be
      called when the handler matches. Defaults to return a 200 status response
      with the HTTP protocol as body;

  ## Examples

      TestServer.HTTP.handle(
        match: fn conn ->
          conn.query_params["a"] == "1"
        end,
        to: fn conn ->
          Plug.Conn.resp(conn, 200, "a = 1")
        end
      )

      TestServer.HTTP.handle(to: &Plug.Conn.resp(&1, 200, "PONG"))
      TestServer.HTTP.handle("/")

      assert {:ok, %Req.Response{status: 200, body: "PONG"}} = Req.get(TestServer.HTTP.url())
      assert {:ok, %Req.Response{status: 200, body: "HTTP/1.1"}} = Req.post(TestServer.HTTP.url())
      assert {:ok, %Req.Response{status: 200, body: "a = 1"}} = Req.get(TestServer.HTTP.url("/?a=1"))
  """
  @spec handle(keyword()) :: :ok
  def handle(options) when is_list(options) do
    stacktrace = TestServer.capture_caller_stacktrace(__MODULE__)
    instance = TestServer.get_or_start_current_instance(__MODULE__, {:handle, 2}, stacktrace)

    handle(instance, options)
  end

  @spec handle(uri_path :: binary()) :: :ok
  def handle(path) when is_binary(path), do: handle(path, [])

  @spec handle(TestServer.instance()) :: :ok
  def handle({__MODULE__, _instance_pid} = instance), do: handle(instance, [])

  @doc """
  Adds a request handler to a test server instance.

  See `handle/1` for options.
  """
  @spec handle(TestServer.instance(), uri_path :: binary()) :: :ok
  def handle({__MODULE__, _instance_pid} = instance, path) when is_binary(path),
    do: handle(instance, path, [])

  @spec handle(TestServer.instance(), keyword()) :: :ok
  def handle({__MODULE__, _instance_pid} = instance, options) when is_list(options) do
    stacktrace = TestServer.capture_caller_stacktrace(__MODULE__)
    options = TestServer.validate_options!(options, [:path, :method, :match, :to], stacktrace)
    {:ok, _handler} = register_handler(instance, options, stacktrace)

    :ok
  end

  @spec handle(uri_path :: binary(), keyword()) :: :ok
  def handle(path, options) when is_binary(path) and is_list(options) do
    handle(Keyword.put(options, :path, path))
  end

  @doc "Equivalent to `handle/2` with `path: path` in options."
  @spec handle(TestServer.instance(), uri_path :: binary(), keyword()) :: :ok
  def handle({__MODULE__, _instance_pid} = instance, path, options)
      when is_binary(path) and is_list(options) do
    handle(instance, Keyword.put(options, :path, path))
  end

  defp register_handler(instance, options, stacktrace) do
    _entry = TestServer.assert_instance_alive!(instance, stacktrace)
    options = Keyword.put_new(options, :to, &default_handler/1)

    Instance.register(instance, {:handle, options, stacktrace})
  end

  defp default_handler(conn) do
    Conn.resp(conn, 200, to_string(Conn.get_http_protocol(conn)))
  end

  @doc "Equivalent to `websocket/1` with empty options."
  @spec websocket() :: websocket()
  def websocket, do: websocket([])

  @doc """
  Adds a websocket endpoint to the current test server.

  The `:to` option can be overridden the same way as for `handle/1`, and will
  be called during the HTTP handshake. If the `conn.state` is `:unset` the
  websocket will be initiated otherwise response is returned as-is.

  ## Options

  Takes the same options as `handle/1`. A path passed as the first argument is
  shorthand for `:path`.

  ## Examples

      websocket = TestServer.HTTP.websocket("/ws")
      TestServer.HTTP.websocket_handle(websocket)

      assert {:ok, client} = WebSocketClient.start_link(TestServer.HTTP.url("/ws"))
      assert WebSocketClient.send_message(client, "echo") == {:ok, "echo"}

  `:method` and `:match` are called during the HTTP handshake:

      TestServer.HTTP.websocket(
        path: "/ws",
        method: :get,
        match: fn conn ->
          conn.params["token"] == "secret"
        end
      )

      assert {:ok, _client} = WebSocketClient.start_link(TestServer.HTTP.url("/ws?token=secret"))

  `:to` option is also called during the HTTP handshake:

      TestServer.HTTP.websocket(
        path: "/ws",
        to: fn conn ->
          Plug.Conn.send_resp(conn, 403, "Forbidden")
        end
      )

      assert {:error, %WebSockex.RequestError{code: 403}} =
               WebSocketClient.start_link(TestServer.HTTP.url("/ws"))
  """
  @spec websocket(keyword()) :: websocket()
  def websocket(options) when is_list(options) do
    stacktrace = TestServer.capture_caller_stacktrace(__MODULE__)
    instance = TestServer.get_or_start_current_instance(__MODULE__, {:websocket, 2}, stacktrace)

    websocket(instance, options)
  end

  @spec websocket(uri_path :: binary()) :: websocket()
  def websocket(path) when is_binary(path), do: websocket(path, [])

  @spec websocket(TestServer.instance()) :: websocket()
  def websocket({__MODULE__, _instance_pid} = instance), do: websocket(instance, [])

  @doc """
  Adds a websocket endpoint to a test server instance.

  See `websocket/1` for options.
  """
  @spec websocket(TestServer.instance(), uri_path :: binary()) :: websocket()
  def websocket({__MODULE__, _instance_pid} = instance, path) when is_binary(path),
    do: websocket(instance, path, [])

  @spec websocket(TestServer.instance(), keyword()) :: websocket()
  def websocket({__MODULE__, _instance_pid} = instance, options) when is_list(options) do
    stacktrace = TestServer.capture_caller_stacktrace(__MODULE__)

    options =
      options
      |> TestServer.validate_options!([:path, :method, :match, :to], stacktrace)
      |> Keyword.put(:websocket, true)
      |> Keyword.put_new(:to, & &1)

    {:ok, %{ref: ref}} = register_handler(instance, options, stacktrace)

    {instance, ref}
  end

  @spec websocket(uri_path :: binary(), keyword()) :: websocket()
  def websocket(path, options) when is_binary(path) and is_list(options) do
    websocket(Keyword.put(options, :path, path))
  end

  @doc "Equivalent to `websocket/2` with `path: path` in options."
  @spec websocket(TestServer.instance(), uri_path :: binary(), keyword()) :: websocket()
  def websocket({__MODULE__, _instance_pid} = instance, path, options)
      when is_binary(path) and is_list(options) do
    websocket(instance, Keyword.put(options, :path, path))
  end

  @doc "Equivalent to `websocket_handle/2` with empty options."
  @spec websocket_handle(websocket()) :: :ok
  def websocket_handle(websocket), do: websocket_handle(websocket, [])

  @doc """
  Adds a message handler to a websocket endpoint.

  Messages are matched FIFO (first in, first out). Any messages not expected by
  TestServer or any message expectations not receiving a message will raise an
  error in the test case.

  ## Options

    * `:match`     - an `t:websocket_match_fun/0` function that returns a
      boolean. Defaults to matching anything;

    * `:to`        - a `t:websocket_handler_fun/0` function called when the
      handler matches. Defaults to echoing the received message;

  ## Examples

      websocket = TestServer.HTTP.websocket("/ws")

      TestServer.HTTP.websocket_handle(
        websocket,
        match: fn frame, _state ->
          frame == {:text, "ping"}
        end,
        to: fn _frame, state ->
          {:reply, {:text, "pong"}, state}
        end
      )

      TestServer.HTTP.websocket_handle(websocket)

      assert {:ok, client} = WebSocketClient.start_link(TestServer.HTTP.url("/ws"))
      assert WebSocketClient.send_message(client, "echo") == {:ok, "echo"}
      assert WebSocketClient.send_message(client, "ping") == {:ok, "pong"}
  """
  @spec websocket_handle(websocket(), keyword()) :: :ok
  def websocket_handle(
        {{__MODULE__, _instance_pid} = instance, websocket_ref} = _websocket,
        options
      )
      when is_list(options) do
    stacktrace = TestServer.capture_caller_stacktrace(__MODULE__)
    options = TestServer.validate_options!(options, [:match, :to], stacktrace)
    _entry = TestServer.assert_instance_alive!(instance, stacktrace)
    options = Keyword.put_new(options, :to, &default_websocket_handler/2)

    case Instance.register(instance, {:websocket, {:handle, websocket_ref, options, stacktrace}}) do
      {:ok, _handler} -> :ok
      {:error, :not_found} -> raise_websocket_not_found!(instance, websocket_ref, stacktrace)
    end
  end

  defp default_websocket_handler(frame, state),
    do: {:reply, frame, state}

  @doc "Equivalent to `websocket_send/2` with empty options."
  @spec websocket_send(websocket()) :: :ok
  def websocket_send(websocket), do: websocket_send(websocket, [])

  defp raise_websocket_not_found!(instance, websocket_ref, stacktrace) do
    message =
      "expected #{TestServer.format_instance(instance)} to have a websocket registered under #{inspect(websocket_ref)}"

    reraise RuntimeError.exception(message), stacktrace
  end

  @doc """
  Sends a frame to a websocket endpoint.

  The `:to` callback receives the websocket state and returns
  `{:reply, frame, state}` or `{:ok, state}`.

  ## Options

    * `:to` - a `t:websocket_send_fun/0` that will run on the server.
      Defaults to sending the text message `"ping"`.

  ## Examples

      websocket = TestServer.HTTP.websocket("/ws")

      assert {:ok, client} = WebSocketClient.start_link(TestServer.HTTP.url("/ws"))

      TestServer.HTTP.websocket_send(websocket,
        to: fn state ->
          {:reply, {:text, "hello"}, state}
        end
      )

      assert WebSocketClient.receive_message(client) == {:ok, "hello"}
  """
  @spec websocket_send(websocket(), keyword()) :: :ok
  def websocket_send(
        {{__MODULE__, _instance_pid} = instance, websocket_ref} = _websocket,
        options
      )
      when is_list(options) do
    stacktrace = TestServer.capture_caller_stacktrace(__MODULE__)
    options = TestServer.validate_options!(options, [:to], stacktrace)
    _entry = TestServer.assert_instance_alive!(instance, stacktrace)
    options = Keyword.put_new(options, :to, &default_websocket_send/1)

    case Instance.register(instance, {:websocket, {:send, websocket_ref, options, stacktrace}}) do
      {:ok, owner_pid} ->
        Kernel.send(owner_pid, {:send, {options, stacktrace}})

        :ok

      {:error, :not_found} ->
        raise_websocket_not_found!(instance, websocket_ref, stacktrace)

      {:error, :enotconn} ->
        raise_send_error!(instance, "no client has connected to it", stacktrace)

      {:error, :closed} ->
        raise_send_error!(instance, "the client has disconnected", stacktrace)
    end
  end

  defp default_websocket_send(state), do: {:reply, {:text, "ping"}, state}

  defp raise_send_error!(instance, reason, stacktrace) do
    reraise RuntimeError.exception(
              "cannot send to websocket on #{TestServer.format_instance(instance)} because #{reason}"
            ),
            stacktrace
  end
end
