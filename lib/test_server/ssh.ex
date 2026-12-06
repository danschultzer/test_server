defmodule TestServer.SSH do
  @external_resource "lib/test_server/ssh/README.md"
  @moduledoc "lib/test_server/ssh/README.md"
             |> File.read!()
             |> String.split("<!-- MDOC !-->")
             |> Enum.fetch!(1)
             |> String.trim()

  alias TestServer.SSH.Instance

  @opaque channel :: {TestServer.instance(), reference()}
  @type state :: term()

  @typedoc "An anonymous function that matches a channel message."
  @type match_fun :: (:ssh_connection.channel_msg(), state() -> boolean())

  @typedoc "An anonymous function that processes a channel message."
  @type handler_fun :: (:ssh_connection.channel_msg(), state() ->
                          {:reply, iodata(), state()}
                          | {:reply, {iodata(), reply_options()}, state()}
                          | {:ok, state()}
                          | {:ok, response_options(), state()})

  @typedoc "Options for the `{:ok, options, state}` return of a `t:handler_fun/0`."
  @type response_options :: [
          close: boolean(),
          exit_status: 0..0xFFFF_FFFF
        ]

  @typedoc "Options for the `{:reply, {data, options}, state}` return of a `t:handler_fun/0`."
  @type reply_options :: [
          data_type_code: 0..0xFFFF_FFFF,
          close: boolean(),
          exit_status: 0..0xFFFF_FFFF
        ]

  @typedoc "An anonymous function that processes a raw channel message."
  @type raw_handler_fun :: (:ssh_connection.channel_msg(), :ssh.connection_ref(), state() ->
                              {:ok, state()}
                              | {:stop, :ssh.channel_id(), state()})

  @type host_key :: %{
          key:
            :public_key.rsa_private_key()
            | :public_key.eddsa_private_key()
            | :public_key.ecdsa_private_key(),
          algorithms: [:ssh.pubkey_alg()],
          fingerprint: binary()
        }

  @type log_level :: :logger.level() | :none | :all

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
  Starts a test server SSH instance.

  The instance will be terminated when the test case finishes. Error is
  returned if the server cannot be started. Invalid options will raise.

  ## Options

    * `:port`           - integer of port number. Defaults to `0` which selects
      a random port;

    * `:ip`             - a `t:TestServer.ip_address/0` the server will bind
      to. IP in `:daemon` option takes precedence. Defaults to `:loopback`;

    * `:ipfamily`       - the IP address type to use, either `:inet` or
      `:inet6`. IP address type in `:daemon` option takes precedence. Defaults
      to `:inet6` if `:ip` is IPv6 format, otherwise `:inet`;

    * `:host_keys`      - list of host keys, or a
      `c::ssh_server_key_api.host_key/2` function. Default will autogenerate
      keys for algorithms specified in `t::ssh.pubkey_alg/0` and they can be
      fetched from `host_keys/1`;

    * `:auth_keys`      - list of `{"user", public_key}` tuples, or a
      `c::ssh_server_key_api.is_auth_key/3` function. Defaults to an empty
      list.

    * `:user_passwords` - list of `{"user", "password"}` tuples;

    * `:no_auth_needed` - boolean value indicating whether to allow connections
      with no authentication. Defaults to `true` if `:auth_keys` and
      `:user_passwords` has not been set, otherwise `false`;

    * `:subsystems`     - list of SSH subsystem names to handle with channel
      expectations. Channels initialized with subsystems will have a
      `:subsystem` key set in the state. Defaults to `[]`;

    * `:daemon`         - options to pass directly to `:ssh.daemon/2`;

      * `:log_level`    - a `t:log_level/0` that sets the minimum severity log
        level for SSH daemon log messages. Defaults to `:warning`;

    * `:log`            - The log level for the instance when errors occur.
      Defaults to `:warning`, can be set to false to disable it.;

  ## Examples

      host_key = :public_key.generate_key({:rsa, 2_048, 65_537})
      auth_key = :public_key.generate_key({:rsa, 2_048, 65_537})
      {:RSAPrivateKey, _, mod, exp, _, _, _, _, _, _, _} = auth_key
      auth_public_key = {:RSAPublicKey, mod, exp}
      user_dir = SSHClient.write_user_dir_pem!(auth_key, "id_rsa")

      TestServer.SSH.start!(
        port: 2222,
        host_keys: [host_key],
        auth_keys: [{"user", auth_public_key}]
      )

      TestServer.SSH.handle(
        match: fn {:data, _channel_id, _want_reply, data}, _state ->
          data == "ping"
        end,
        to: fn {:data, _channel_id, _want_reply, _data}, state ->
          {:reply, "pong", state}
        end
      )

      TestServer.SSH.handle()

      [%{fingerprint: host_fingerprint}] = TestServer.SSH.host_keys()

      assert {:ok, conn} =
               SSHClient.connect(
                 TestServer.SSH.address(),
                 user: "user",
                 auth_methods: "publickey",
                 user_dir: user_dir,
                 silently_accept_hosts: fn _peer, fingerprint ->
                   fingerprint == host_fingerprint
                 end
               )

      assert {:ok, channel_id} = SSHClient.session_channel(conn)
      assert SSHClient.send(conn, channel_id, "echo") == :ok
      assert SSHClient.receive_data(conn, channel_id) == {:ok, "echo"}
      assert SSHClient.send(conn, channel_id, "ping") == :ok
      assert SSHClient.receive_data(conn, channel_id) == {:ok, "pong"}
      assert SSHClient.close(conn) == :ok
  """
  @spec start(keyword()) :: {:ok, TestServer.instance()} | {:error, term()}
  def start(options \\ []) do
    stacktrace = TestServer.capture_stacktrace()
    caller_stacktrace = TestServer.filter_protocol_stacktrace(stacktrace, __MODULE__)

    TestServer.validate_options!(
      options,
      [
        :port,
        :ip,
        :ipfamily,
        :host_keys,
        :auth_keys,
        :user_passwords,
        :no_auth_needed,
        :subsystems,
        :daemon,
        :log
      ],
      caller_stacktrace
    )

    case TestServer.start_instance(__MODULE__, stacktrace, options, &verify_instance!/1) do
      {:ok, instance} ->
        {:ok, instance}

      # OTP 27 returns `{:cannot_start_daemon, :exit, reason}` shape
      # Can be removed when OTP 27 support is dropped
      {:error, {:cannot_start_daemon, :exit, reason}} ->
        {:error, reason}

      # OTP 27 returns `{{:shutdown, _}, _child_spec}` shape
      # Can be removed when OTP 27 support is dropped
      {:error,
       {{:shutdown, {:failed_to_start_child, {:ssh_acceptor_sup, _address}, reason}}, _child_spec}} ->
        {:error, reason}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp verify_instance!(instance) do
    start_stacktrace = instance |> Instance.options() |> Keyword.fetch!(:stacktrace)

    verify_handlers!(instance, start_stacktrace)
    verify_channels!(instance, start_stacktrace)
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
                expected to receive a message before the test ended

                The following handlers are active:

                #{Instance.format_handlers(active_handlers)}
                """),
                start_stacktrace
    end
  end

  defp verify_channels!(instance, start_stacktrace) do
    instance
    |> Instance.channels()
    |> Enum.filter(&is_nil(&1.channel_id))
    |> case do
      [] ->
        :ok

      unused_channels ->
        reraise RuntimeError.exception("""
                expected all channels to be used before the test ended

                #{Instance.format_channels(unused_channels)}
                """),
                start_stacktrace
    end
  end

  @doc """
  Shuts down the current test server SSH instance.

  Stopping the server discards outstanding expectations. Errors already
  recorded still fail the test during teardown.

  ## Examples

      _instance = TestServer.SSH.start!()
      address = TestServer.SSH.address()
      :ok = TestServer.SSH.stop()

      assert {:error, reason} = SSHClient.connect(address)
      assert reason in [:econnrefused, :econnreset]
  """
  @spec stop() :: :ok
  def stop do
    stacktrace = TestServer.capture_caller_stacktrace(__MODULE__)
    instance = TestServer.fetch_protocol_instance!(__MODULE__, {:stop, 1}, stacktrace)

    stop(instance)
  end

  @doc """
  Shuts down a test server SSH instance.

  See `stop/0` for more.
  """
  @spec stop(TestServer.instance()) :: :ok
  def stop({__MODULE__, _instance_pid} = instance) do
    stacktrace = TestServer.capture_caller_stacktrace(__MODULE__)
    _entry = TestServer.assert_instance_alive!(instance, stacktrace)
    daemon_pid = instance |> Instance.options() |> Keyword.fetch!(:daemon)
    monitor = Process.monitor(daemon_pid)

    TestServer.stop_instance(instance, stacktrace)

    receive do
      {:DOWN, ^monitor, :process, ^daemon_pid, _reason} -> :ok
    after
      5_000 -> raise "expected SSH daemon #{inspect(daemon_pid)} to shut down"
    end
  end

  @doc "Equivalent to `address/1` with empty options."
  @spec address() :: {binary(), TestServer.port_number()}
  def address, do: address([])

  @doc """
  Returns the address for current test server.

  ## Options

    * `:host` - binary host value. The host name will be registered with the
      instance's IP in the `m::inet` lookup file and removed once no more
      processes that registered it are alive. Defaults to `"localhost"`.

  ## Examples

      TestServer.SSH.start!(port: 2222)

      assert TestServer.SSH.address() == {"localhost", 2222}
      assert TestServer.SSH.address(host: "example.test") == {"example.test", 2222}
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
  Fetches the host keys for the current test server.

  ## Examples

      _instance = TestServer.SSH.start!()
      [host_key | _] = TestServer.SSH.host_keys()

      assert {:ok, _conn} =
               SSHClient.connect(
                 TestServer.SSH.address(),
                 silently_accept_hosts: fn _peer, fingerprint ->
                   fingerprint == host_key.fingerprint
                 end
               )
  """
  @spec host_keys() :: [host_key()]
  def host_keys do
    stacktrace = TestServer.capture_caller_stacktrace(__MODULE__)
    instance = TestServer.fetch_protocol_instance!(__MODULE__, {:host_keys, 1}, stacktrace)

    host_keys(instance)
  end

  @doc """
  Fetches the generated host keys for a test server instance.

  See `host_keys/0` for more.
  """
  @spec host_keys(TestServer.instance()) :: [host_key()]
  def host_keys({__MODULE__, _instance_pid} = instance) do
    stacktrace = TestServer.capture_caller_stacktrace(__MODULE__)
    _entry = TestServer.assert_instance_alive!(instance, stacktrace)
    options = Instance.options(instance)

    case Keyword.fetch!(options, :host_keys) do
      host_keys when is_list(host_keys) ->
        host_keys

      :function ->
        message =
          "expected #{TestServer.format_instance(instance)} to have host keys, but it was started with `:host_keys` option containing a function"

        reraise RuntimeError.exception(message), stacktrace
    end
  end

  @doc "Equivalent to `channel/1` with empty options."
  @spec channel() :: channel()
  def channel, do: channel([])

  @doc """
  Adds an expected channel to the current test server.

  ## Options

    * `:messages` - list of message types to dispatch to handlers, or `:all`.
      Defaults to `[:exec, :data]`. Available types: `:exec`, `:data`, `:env`,
      `:pty`, `:shell`, `:eof`;

  ## Examples

      channel_1 = TestServer.SSH.channel()
      channel_2 = TestServer.SSH.channel()

      TestServer.SSH.handle(channel_1, to: fn _data, state -> {:reply, "channel 1", state} end)
      TestServer.SSH.handle(channel_2, to: fn _data, state -> {:reply, "channel 2", state} end)

      assert {:ok, conn} = SSHClient.connect(TestServer.SSH.address())
      assert {:ok, channel_id_1} = SSHClient.session_channel(conn)
      assert {:ok, channel_id_2} = SSHClient.session_channel(conn)
      assert SSHClient.exec(conn, channel_id_2, "ping") == :ok
      assert SSHClient.exec(conn, channel_id_1, "ping") == :ok
      assert SSHClient.receive_data(conn, channel_id_1) == {:ok, "channel 2"}
      assert SSHClient.receive_data(conn, channel_id_2) == {:ok, "channel 1"}
      assert SSHClient.close(conn) == :ok
  """
  @spec channel(keyword()) :: channel()
  def channel(options) when is_list(options) do
    stacktrace = TestServer.capture_caller_stacktrace(__MODULE__)
    instance = TestServer.get_or_start_current_instance(__MODULE__, {:channel, 2}, stacktrace)

    channel(instance, options)
  end

  @spec channel(TestServer.instance()) :: channel()
  def channel({__MODULE__, _instance_pid} = instance), do: channel(instance, [])

  @doc """
  Adds an expected channel to a test server instance.

  See `channel/1` for options.
  """
  @spec channel(TestServer.instance(), keyword()) :: channel()
  def channel({__MODULE__, _instance_pid} = instance, options) when is_list(options) do
    stacktrace = TestServer.capture_caller_stacktrace(__MODULE__)
    options = TestServer.validate_options!(options, [:messages], stacktrace)
    _entry = TestServer.assert_instance_alive!(instance, stacktrace)
    options = Keyword.put_new(options, :messages, [:exec, :data])

    {:ok, channel} = Instance.register(instance, {:channel, options, stacktrace})

    {instance, channel.ref}
  end

  @doc "Equivalent to `handle/1` with empty options."
  @spec handle() :: :ok
  def handle, do: handle([])

  @doc """
  Adds a handler to the current test server SSH channel.

  Handlers are matched FIFO (first in, first out). Any messages not matched by
  a handler, or any handlers not consumed by a message, will raise an error in
  the test case.

  The `:to` callback can be either a two-arity `t:handler_fun/0` or a
  three-arity `t:raw_handler_fun/0`. A two-arity handler uses the default SSH
  handling, including request acknowledgements, sending replies, and closing
  `:exec` channels. A three-arity handler does nothing; you instead get full
  control over the SSH connection with the raw `t::ssh.connection_ref/0`.

  ## Options

    * `:match` - a `t:match_fun/0` function that returns a boolean. Defaults to
      matching anything;

    * `:to`    - a `t:handler_fun/0` or `t:raw_handler_fun/0` function called
      when the handler matches. Defaults to send back the received data for
      `:exec` and `:data` type channel messages, with no `:data` message
      returned for any other message types;

  ## `:to` return options

  The `{:reply, {data, options}, state}` and `{:ok, options, state}` returns
  from a `t:handler_fun/0` allow you to specify options in a keyword list:

    * `:data_type_code` - an unsigned 32-bit SSH data type code to send with
      the reply. Defaults to `0` (SSH_MSG_CHANNEL_DATA). Only valid for
      `:reply` responses;

    * `:close`          - whether to send an exit status and EOF and close the
      channel. Defaults to `true` for `:exec` messages and `false` for other
      messages;

    * `:exit_status`    - an unsigned 32-bit exit status to send when closing
      the channel. Defaults to `0`;

  ## Examples

      TestServer.SSH.handle(
        match: fn {:data, _channel_id, _want_reply, data}, _state ->
          data == "ping"
        end,
        to: fn {:data, _channel_id, _want_reply, _data}, state ->
          {:reply, "pong", state}
        end
      )

      TestServer.SSH.handle()

      assert {:ok, conn} = SSHClient.connect(TestServer.SSH.address())
      assert {:ok, channel_id} = SSHClient.session_channel(conn)
      assert SSHClient.send(conn, channel_id, "echo") == :ok
      assert SSHClient.receive_data(conn, channel_id) == {:ok, "echo"}
      assert SSHClient.send(conn, channel_id, "ping") == :ok
      assert SSHClient.receive_data(conn, channel_id) == {:ok, "pong"}
  """
  @spec handle(keyword()) :: :ok
  def handle(options) when is_list(options) do
    stacktrace = TestServer.capture_caller_stacktrace(__MODULE__)
    channel = get_or_register_channel({:handle, 2}, stacktrace)

    handle(channel, options)
  end

  @spec handle(channel()) :: :ok
  def handle(channel), do: handle(channel, [])

  @doc """
  Adds a handler to a test server SSH channel.

  See `handle/1` for options.
  """
  @spec handle(channel(), keyword()) :: :ok
  def handle({{__MODULE__, _instance_pid} = instance, channel_ref} = _channel, options)
      when is_list(options) do
    stacktrace = TestServer.capture_caller_stacktrace(__MODULE__)
    options = TestServer.validate_options!(options, [:match, :to], stacktrace)
    _entry = TestServer.assert_instance_alive!(instance, stacktrace)
    options = Keyword.put_new(options, :to, &default_handler/2)

    case Instance.register(instance, {:handle, channel_ref, options, stacktrace}) do
      {:ok, _handler} -> :ok
      {:error, :not_found} -> raise_channel_not_found!(instance, channel_ref, stacktrace)
    end
  end

  defp get_or_register_channel({f, a}, stacktrace) do
    case TestServer.get_current_instance(__MODULE__, {f, a}, stacktrace) do
      nil ->
        channel()

      instance ->
        case Instance.channels(instance) do
          [channel] ->
            {instance, channel.ref}

          [] ->
            channel(instance, [])

          channels ->
            message =
              """
              expected exactly one channel to be registered, got #{length(channels)}

              Pass the channel to #{Exception.format_mfa(__MODULE__, f, a)} when registering multiple channels.

              The following channels are registered:

              #{Instance.format_channels(channels)}
              """

            reraise RuntimeError.exception(message), stacktrace
        end
    end
  end

  defp default_handler({:exec, _channel_id, _want_reply, command}, state),
    do: {:reply, to_string(command), state}

  defp default_handler({:data, _channel_id, _type, data}, state),
    do: {:reply, data, state}

  defp default_handler(_message, state),
    do: {:ok, state}

  defp raise_channel_not_found!(instance, channel_ref, stacktrace) do
    message =
      "expected #{TestServer.format_instance(instance)} to have a channel registered under #{inspect(channel_ref)}"

    reraise RuntimeError.exception(message), stacktrace
  end
end
