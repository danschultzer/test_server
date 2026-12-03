defmodule TestServer.UDP do
  @external_resource "lib/test_server/udp/README.md"
  @moduledoc "lib/test_server/udp/README.md"
             |> File.read!()
             |> String.split("<!-- MDOC !-->")
             |> Enum.fetch!(1)
             |> String.trim()

  import Kernel, except: [send: 2]

  alias TestServer.UDP.Instance

  @opaque peer :: {TestServer.instance(), reference()}
  @type data :: iodata()
  @type state :: term()

  @typedoc "An anonymous function that matches received data."
  @type match_fun :: (data(), state() -> boolean())

  @typedoc "An anonymous function that processes received data."
  @type handler_fun :: (data(), state() -> {:reply, iodata(), state()} | {:ok, state()})

  @typedoc "An anonymous function that sends data."
  @type send_fun :: (state() -> {:reply, iodata(), state()} | {:ok, state()})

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
  Starts a test server UDP instance.

  The instance will be terminated when the test case finishes. Error is
  returned if the server cannot be started. Invalid options will raise.

  ## Options

    * `:transport` - the supported socket transport, either `:udp` or `:dtls`.
      Defaults to `:udp`;

    * `:port`      - integer of port number. Defaults to `0` which selects a
      random port;

    * `:ip`        - a `t:TestServer.ip_address/0` the server will bind to. IP
      in `:listen` option takes precedence.  Defaults to `:loopback`;

    * `:ipfamily`  - the IP address type to use, either `:inet` or `:inet6`. IP
      address type in `:listen` option takes precedence. Defaults to `:inet6`
      if `:ip` is IPv6 format, otherwise `:inet`;

    * `:tls`       - options for DTLS configuration passed directly to
      `:ssl.listen/2`. When `transport: :dtls` defaults to
      `[key: key, cert: cert, cacerts: cacerts]` with generated certificates
      when neither `:key` nor `:keyfile` is set in `:tls`. The generated CA
      certificates can be fetched from `cacerts/0`;

    * `:listen`    - options passed to the transport listener. Defaults to
      `[mode: :binary]`, `:active` can't be set;

    * `:log`       - The log level for the instance when errors occur. Defaults
      to `:warning`, can be set to false to disable it.;

  ## Examples

      TestServer.UDP.handle(to: fn _data, state -> {:reply, "pong", state} end)

      assert {:ok, socket} = UDPClient.open()
      assert UDPClient.send(socket, TestServer.UDP.address(), "ping") == :ok
      assert UDPClient.receive_data(socket) == {:ok, "pong"}
  """
  @spec start(keyword()) :: {:ok, TestServer.instance()} | {:error, term()}
  def start(options \\ []) do
    stacktrace = TestServer.capture_stacktrace()
    caller_stacktrace = TestServer.filter_protocol_stacktrace(stacktrace, __MODULE__)

    TestServer.validate_options!(
      options,
      [
        :transport,
        :port,
        :ip,
        :ipfamily,
        :tls,
        :listen,
        :log
      ],
      caller_stacktrace
    )

    TestServer.start_instance(__MODULE__, stacktrace, options, &verify_instance!/1)
  end

  defp verify_instance!(instance) do
    start_stacktrace = instance |> Instance.options() |> Keyword.fetch!(:stacktrace)

    verify_handlers!(instance, start_stacktrace)
    verify_peers!(instance, start_stacktrace)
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
                expected to receive a datagram before the test ended

                The following handlers are active:

                #{Instance.format_handlers(active_handlers)}
                """),
                start_stacktrace
    end
  end

  defp verify_peers!(instance, start_stacktrace) do
    instance
    |> Instance.peers()
    |> Enum.filter(&is_nil(&1.owner))
    |> case do
      [] ->
        :ok

      unused_peers ->
        reraise RuntimeError.exception("""
                expected all peers to be used before the test ended

                #{Instance.format_peers(unused_peers)}
                """),
                start_stacktrace
    end
  end

  @doc """
  Shuts down the current test server UDP instance.

  Stopping the server discards outstanding expectations. Errors already
  recorded still fail the test during teardown.

  ## Examples

      _instance = TestServer.UDP.start!()
      address = TestServer.UDP.address()
      :ok = TestServer.UDP.stop()

      assert {:ok, socket} = UDPClient.open()
      assert UDPClient.send(socket, address, "ping") == :ok
      assert {:error, _reason} = UDPClient.receive_data(socket)
  """
  @spec stop() :: :ok
  def stop do
    stacktrace = TestServer.capture_caller_stacktrace(__MODULE__)
    instance = TestServer.fetch_protocol_instance!(__MODULE__, {:stop, 1}, stacktrace)

    stop(instance)
  end

  @doc """
  Shuts down a test server UDP instance.

  See `stop/0` for more.
  """
  @spec stop(TestServer.instance()) :: :ok
  def stop({__MODULE__, _instance_pid} = instance) do
    stacktrace = TestServer.capture_caller_stacktrace(__MODULE__)
    _entry = TestServer.assert_instance_alive!(instance, stacktrace)
    receiver_pid = instance |> Instance.options() |> Keyword.fetch!(:receiver)
    monitor = Process.monitor(receiver_pid)

    TestServer.stop_instance(instance, stacktrace)

    receive do
      {:DOWN, ^monitor, :process, ^receiver_pid, _reason} -> :ok
    after
      5_000 -> raise "expected UDP receiver #{inspect(receiver_pid)} to shut down"
    end
  end

  @doc "Equivalent to `address/1` with empty options."
  @spec address() :: {binary(), TestServer.port_number()}
  def address, do: address([])

  @doc """
  Returns the address for the current test server.

  ## Options

    * `:host` - binary host value. The host name will be registered with the
      instance's IP in the `m::inet` lookup file and removed once no more
      processes that registered it are alive. Defaults to `"localhost"`.

  ## Examples

      TestServer.UDP.start!(port: 4040)

      assert TestServer.UDP.address() == {"localhost", 4040}
      assert TestServer.UDP.address(host: "example.test") == {"example.test", 4040}
  """
  @spec address(keyword() | TestServer.instance()) :: {binary(), TestServer.port_number()}
  def address(options) when is_list(options) do
    stacktrace = TestServer.capture_caller_stacktrace(__MODULE__)
    instance = TestServer.fetch_protocol_instance!(__MODULE__, {:address, 2}, stacktrace)

    address(instance, options)
  end

  def address({__MODULE__, _instance_pid} = instance), do: address(instance, [])

  @doc """
  Returns the address for a test server instance.

  See `address/1` for options.
  """
  @spec address(TestServer.instance(), keyword()) :: {binary(), TestServer.port_number()}
  def address({__MODULE__, _instance_pid} = instance, options) when is_list(options) do
    stacktrace = TestServer.capture_caller_stacktrace(__MODULE__)
    options = TestServer.validate_options!(options, [:host], stacktrace)
    _entry = TestServer.assert_instance_alive!(instance, stacktrace)

    options =
      instance
      |> Instance.options()
      |> Keyword.take(~w(port ip ipfamily)a)
      |> Keyword.merge(options)

    port = Keyword.fetch!(options, :port)
    host = TestServer.add_host(options, stacktrace)

    {host, port}
  end

  @doc """
  Fetches the generated CA certificates for the current test server.

  ## Examples

      TestServer.UDP.start!(transport: :dtls)
      TestServer.UDP.handle()

      options = [cacerts: TestServer.UDP.cacerts()]

      assert {:ok, socket} = DTLSClient.connect(TestServer.UDP.address(), options)
      assert DTLSClient.send(socket, "ping") == :ok
      assert DTLSClient.receive_data(socket) == {:ok, "ping"}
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
      Keyword.fetch!(options, :transport) != :dtls ->
        message =
          "expected #{TestServer.format_instance(instance)} to be running with [transport: :dtls] option"

        reraise RuntimeError.exception(message), stacktrace

      not Keyword.has_key?(options, :cacerts) ->
        message =
          "expected #{TestServer.format_instance(instance)} to have generated CA certificates, but it was started with custom DTLS key in `:tls` option"

        reraise RuntimeError.exception(message), stacktrace

      true ->
        Keyword.fetch!(options, :cacerts)
    end
  end

  @doc """
  Adds an expected UDP peer on the current test server instance.

  Peers are exhausted FIFO (first in, first out) after first time receiving
  UDP data from a peer or after DTLS transport handshake succeeds.

  ## Examples

      peer_1 = TestServer.UDP.peer()
      peer_2 = TestServer.UDP.peer()

      TestServer.UDP.handle(peer_1, to: fn _data, state -> {:reply, "peer 1", state} end)
      TestServer.UDP.handle(peer_2, to: fn _data, state -> {:reply, "peer 2", state} end)

      assert {:ok, socket_1} = UDPClient.open()
      assert {:ok, socket_2} = UDPClient.open()
      assert UDPClient.send(socket_2, TestServer.UDP.address(), "ping") == :ok
      assert UDPClient.receive_data(socket_2) == {:ok, "peer 1"}
      assert UDPClient.send(socket_1, TestServer.UDP.address(), "ping") == :ok
      assert UDPClient.receive_data(socket_1) == {:ok, "peer 2"}
  """
  @spec peer() :: peer()
  def peer do
    stacktrace = TestServer.capture_caller_stacktrace(__MODULE__)
    instance = TestServer.get_or_start_current_instance(__MODULE__, {:peer, 1}, stacktrace)

    peer(instance)
  end

  @doc """
  Adds an expected UDP peer to a test server instance.

  See `peer/0` for behaviour.
  """
  @spec peer(TestServer.instance()) :: peer()
  def peer({__MODULE__, _instance_pid} = instance) do
    stacktrace = TestServer.capture_caller_stacktrace(__MODULE__)
    _entry = TestServer.assert_instance_alive!(instance, stacktrace)
    {:ok, peer} = Instance.register(instance, {:peer, stacktrace})

    {instance, peer.ref}
  end

  @doc "Equivalent to `handle/1` with empty options."
  @spec handle() :: :ok
  def handle, do: handle([])

  @doc """
  Adds a data handler to the current test server UDP peer.

  Handlers are matched FIFO (first in, first out). Any data not matched by a
  handler, or any handlers not consumed by data, will raise an error in the
  test case.

  The `:to` callback returns `{:reply, data, state}` or `{:ok, state}`.

  ## Options

    * `:match` - a `t:match_fun/0` function that returns a boolean. Defaults
      to matching anything;

    * `:to`    - a `t:handler_fun/0` function called when the handler
      matches. Defaults to echoing the received data;

  ## Examples

      TestServer.UDP.handle(
        match: fn data, _state -> data == "ping" end,
        to: fn _data, state -> {:reply, "pong", state} end
      )

      TestServer.UDP.handle()

      assert {:ok, socket} = UDPClient.open()
      assert UDPClient.send(socket, TestServer.UDP.address(), "ping") == :ok
      assert UDPClient.send(socket, TestServer.UDP.address(), "echo") == :ok
      assert UDPClient.receive_data(socket) == {:ok, "pong"}
      assert UDPClient.receive_data(socket) == {:ok, "echo"}
  """
  @spec handle(keyword()) :: :ok
  def handle(options) when is_list(options) do
    stacktrace = TestServer.capture_caller_stacktrace(__MODULE__)
    peer = get_or_register_peer({:handle, 2}, stacktrace)

    handle(peer, options)
  end

  @spec handle(peer()) :: :ok
  def handle(peer), do: handle(peer, [])

  @doc """
  Adds a data handler to a test server UDP peer.

  See `handle/1` for options.
  """
  @spec handle(peer(), keyword()) :: :ok
  def handle({{__MODULE__, _instance_pid} = instance, peer_ref} = _peer, options)
      when is_list(options) do
    stacktrace = TestServer.capture_caller_stacktrace(__MODULE__)
    options = TestServer.validate_options!(options, [:match, :to], stacktrace)
    _entry = TestServer.assert_instance_alive!(instance, stacktrace)
    options = Keyword.put_new(options, :to, &default_handler/2)

    case Instance.register(instance, {:handle, peer_ref, options, stacktrace}) do
      {:ok, _handler} -> :ok
      {:error, :not_found} -> raise_peer_not_found!(instance, peer_ref, stacktrace)
    end
  end

  defp get_or_register_peer({f, a}, stacktrace) do
    case TestServer.get_current_instance(__MODULE__, {f, a}, stacktrace) do
      nil ->
        peer()

      instance ->
        case Instance.peers(instance) do
          [peer] ->
            {instance, peer.ref}

          [] ->
            peer(instance)

          peers ->
            message =
              """
              expected exactly one peer to be registered, got #{length(peers)}

              Pass the peer to #{Exception.format_mfa(__MODULE__, f, a)} when registering multiple peers.

              The following peers are registered:

              #{Instance.format_peers(peers)}
              """

            reraise RuntimeError.exception(message), stacktrace
        end
    end
  end

  defp default_handler(data, state), do: {:reply, data, state}

  defp raise_peer_not_found!(instance, peer_ref, stacktrace) do
    message =
      "expected #{TestServer.format_instance(instance)} to have a peer registered under #{inspect(peer_ref)}"

    reraise RuntimeError.exception(message), stacktrace
  end

  @doc "Equivalent to `send/2` with empty options."
  @spec send(peer()) :: :ok
  def send(peer), do: send(peer, [])

  @doc """
  Sends a datagram to a test server UDP peer.

  The `:to` callback receives the peer state and returns `{:reply, data,
  state}` or `{:ok, state}`.

  ## Options

    * `:to` - a `t:send_fun/0` function called with the peer state.
      Defaults to sending `"ping"`.

    * `:timeout` - the maximum time in milliseconds to wait for the peer to
      send data or establish a DTLS connection before sending the data.
      Defaults to `1_000`.

  ## Examples

      peer = TestServer.UDP.peer()
      :ok = TestServer.UDP.handle()

      assert {:ok, socket} = UDPClient.open()
      assert UDPClient.send(socket, TestServer.UDP.address(), "ping") == :ok
      assert UDPClient.receive_data(socket) == {:ok, "ping"}

      TestServer.UDP.send(peer, to: fn state -> {:reply, "hello", state} end)

      assert UDPClient.receive_data(socket) == {:ok, "hello"}
  """
  @spec send(peer(), keyword()) :: :ok
  def send({{__MODULE__, _instance_pid} = instance, peer_ref} = _peer, options)
      when is_list(options) do
    stacktrace = TestServer.capture_caller_stacktrace(__MODULE__)
    options = TestServer.validate_options!(options, [:to, :timeout], stacktrace)
    _entry = TestServer.assert_instance_alive!(instance, stacktrace)
    options = Keyword.put_new(options, :to, &default_send/1)

    case Instance.register(instance, {:send, peer_ref, options, stacktrace}) do
      {:ok, owner_pid} ->
        Kernel.send(owner_pid, {:send, {options, stacktrace}})

        :ok

      {:error, :not_found} ->
        raise_peer_not_found!(instance, peer_ref, stacktrace)

      {:error, :enotconn} ->
        raise_send_error!(
          instance,
          "no client has sent a datagram or established a DTLS connection",
          stacktrace
        )

      {:error, :closed} ->
        raise_send_error!(instance, "the client has disconnected", stacktrace)
    end
  end

  defp default_send(state), do: {:reply, "ping", state}

  defp raise_send_error!(instance, reason, stacktrace) do
    reraise RuntimeError.exception(
              "cannot send to peer on #{TestServer.format_instance(instance)} because #{reason}"
            ),
            stacktrace
  end
end
