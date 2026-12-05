defmodule TestServer.UDPTest do
  use ExUnit.Case
  doctest TestServer.UDP

  import TestServer.TestHelper
  import ExUnit.CaptureLog

  alias __MODULE__.{LogHandler, DTLSClient, UDPClient}

  describe "start/1" do
    test "with invalid options" do
      assert_raise_at_call ArgumentError,
                           ~r/unknown keys \[:invalid\] in \[invalid: :option\]/ do
        TestServer.UDP.start(invalid: :option)
      end
    end

    test "with invalid `:port` option" do
      assert_raise_at_call ArgumentError,
                           "expected :port to be an integer from 0 to 65535, got: :invalid" do
        TestServer.UDP.start(port: :invalid)
      end
    end

    test "with invalid `:transport` option" do
      assert_raise_at_call ArgumentError,
                           "expected :transport to be :udp or :dtls, got: :invalid" do
        TestServer.UDP.start(transport: :invalid)
      end
    end

    test "with invalid `:ip` option" do
      assert_raise_at_call ArgumentError,
                           "expected :ip to be an IP tuple, :any, or :loopback, got: :invalid" do
        TestServer.UDP.start(ip: :invalid)
      end
    end

    test "with invalid `:ipfamily` option" do
      assert_raise_at_call ArgumentError,
                           "expected :ipfamily to be one of :inet or :inet6, got: :invalid" do
        TestServer.UDP.start(ipfamily: :invalid)
      end
    end

    test "when port is in use" do
      instance = TestServer.UDP.start!()
      {_, port} = TestServer.UDP.address(instance)

      assert TestServer.UDP.start(port: port) == {:error, :eaddrinuse}
    end

    test "with start error" do
      instance = TestServer.UDP.start!()
      {_, port} = TestServer.UDP.address(instance)

      assert TestServer.UDP.start(port: port) == {:error, :eaddrinuse}
    end

    test "when multiple instances are running" do
      {:ok, instance_1} = TestServer.UDP.start()
      {:ok, instance_2} = TestServer.UDP.start()

      refute instance_1 == instance_2

      {_, port_1} = TestServer.UDP.address(instance_1)
      {_, port_2} = TestServer.UDP.address(instance_2)

      refute port_1 == port_2
    end

    test "with `transport: :dtls` option" do
      instance = TestServer.UDP.start!(transport: :dtls)
      valid_cacerts = TestServer.UDP.cacerts()
      %{cacerts: invalid_cacerts} = X509.Test.Suite.new(key_type: {:ec, :secp256r1})
      options = TestServer.UDP.Instance.options(instance)

      assert Keyword.has_key?(options, :cacerts)

      assert {:error, {:tls_alert, _}} =
               DTLSClient.connect(TestServer.UDP.address(), tls_options(invalid_cacerts))

      TestServer.UDP.handle()

      assert {:ok, socket} =
               DTLSClient.connect(TestServer.UDP.address(), tls_options(valid_cacerts))

      assert DTLSClient.send(socket, "ping") == :ok
      assert DTLSClient.receive_data(socket) == {:ok, "ping"}
    end

    test "with `transport: :dtls` option with `:tls` option with custom DTLS key" do
      options = TestServer.put_tls_options([], key_type: {:ec, :secp256r1})
      tls = Keyword.fetch!(options, :tls)
      cacerts = Keyword.fetch!(options, :cacerts)
      tls = Keyword.put(tls, :alpn_preferred_protocols, ["test"])
      instance = TestServer.UDP.start!(transport: :dtls, tls: tls)
      options = TestServer.UDP.Instance.options(instance)

      refute Keyword.has_key?(options, :cacerts)

      TestServer.UDP.handle()

      tls_options = Keyword.put(tls_options(cacerts), :alpn_advertised_protocols, ["test"])

      assert {:ok, socket} = DTLSClient.connect(TestServer.UDP.address(), tls_options)
      assert :ssl.negotiated_protocol(socket) == {:ok, "test"}
      assert DTLSClient.send(socket, "ping") == :ok
      assert DTLSClient.receive_data(socket) == {:ok, "ping"}
    end

    test "with `transport: :dtls` option with `:tls` option with handshake extensions" do
      TestServer.UDP.start!(transport: :dtls, tls: [handshake: :hello])
      TestServer.UDP.handle()

      assert {:ok, socket} = DTLSClient.connect(TestServer.UDP.address(), tls_options())
      assert DTLSClient.send(socket, "ping") == :ok
      assert DTLSClient.receive_data(socket) == {:ok, "ping"}
    end

    test "with `:ip` option" do
      instance = TestServer.UDP.start!(ip: {0, 0, 0, 0})
      :ok = TestServer.UDP.handle()
      options = TestServer.UDP.Instance.options(instance)
      listener_socket = Keyword.fetch!(options, :listener)

      assert {:ok, {{0, 0, 0, 0}, _port}} = :inet.sockname(listener_socket)
      assert {:ok, socket} = UDPClient.open()
      assert UDPClient.send(socket, TestServer.UDP.address(), "ping") == :ok
      assert {:ok, data} = UDPClient.receive_data(socket, :raw)
      assert {{127, 0, 0, 1}, _server_port, "ping"} = data
      assert {:ok, {_client_address, client_port}} = :inet.sockname(socket)
      assert [%{socket: socket}] = TestServer.UDP.Instance.peers(instance)
      assert {:udp, ^listener_socket, {127, 0, 0, 1}, ^client_port} = socket
    end

    test "with `ipfamily: :inet6` option" do
      instance = TestServer.UDP.start!(ipfamily: :inet6)
      :ok = TestServer.UDP.handle()
      options = TestServer.UDP.Instance.options(instance)
      listener_socket = Keyword.fetch!(options, :listener)

      assert {:ok, {{0, 0, 0, 0, 0, 0, 0, 1}, _port}} = :inet.sockname(listener_socket)
      assert {:ok, socket} = UDPClient.open(:inet6)
      assert UDPClient.send(socket, TestServer.UDP.address(), "ping") == :ok
      assert {:ok, data} = UDPClient.receive_data(socket, :raw)
      assert {{0, 0, 0, 0, 0, 0, 0, 1}, _server_port, "ping"} = data
      assert {:ok, {_client_address, client_port}} = :inet.sockname(socket)
      assert [%{socket: socket}] = TestServer.UDP.Instance.peers(instance)
      assert {:udp, ^listener_socket, {0, 0, 0, 0, 0, 0, 0, 1}, ^client_port} = socket
    end

    test "with `:listen` option" do
      instance = TestServer.UDP.start!(listen: [:inet6, ip: {0, 0, 0, 0, 0, 0, 0, 0}])
      options = TestServer.UDP.Instance.options(instance)
      listener_socket = Keyword.fetch!(options, :listener)

      assert {:ok, {{0, 0, 0, 0, 0, 0, 0, 0}, _port}} = :inet.sockname(listener_socket)
    end

    test "when test ends" do
      defmodule StartEndTest do
        use ExUnit.Case

        test "succeeds" do
          instance = TestServer.UDP.start!()
          {TestServer.UDP, instance_pid} = instance
          options = TestServer.UDP.Instance.options(instance)
          receiver_pid = Keyword.fetch!(options, :receiver)
          listener_socket = Keyword.fetch!(options, :listener)

          assert {:ok, {ip, port}} = :inet.sockname(listener_socket)
          assert {:error, :eaddrinuse} = :gen_udp.open(port, ip: ip)

          send(__MODULE__, {:server, instance_pid, receiver_pid, listener_socket})
        end
      end

      Process.register(self(), StartEndTest)

      assert_test_run_success()
      assert_received {:server, instance_pid, receiver_pid, listener_socket}
      refute Process.alive?(instance_pid)
      refute Process.alive?(receiver_pid)
      assert {:error, _reason} = :inet.sockname(listener_socket)
    end

    test "when instance exits" do
      defmodule StartInstanceCrashTest do
        use ExUnit.Case

        test "fails" do
          {instance, start_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.UDP.start!()
            end

          {TestServer.UDP, instance_pid} = instance
          options = TestServer.UDP.Instance.options(instance)
          receiver_pid = Keyword.fetch!(options, :receiver)
          monitor = Process.monitor(receiver_pid)

          assert Process.exit(instance_pid, :shutdown)
          assert_receive {:DOWN, ^monitor, :process, ^receiver_pid, _reason}

          send(__MODULE__, {:instance, instance})
          send(__MODULE__, {:start, start_stacktrace_entry})
        end
      end

      Process.register(self(), StartInstanceCrashTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:instance, instance}
      assert_received {:start, start_stacktrace_entry}

      assert_test_failure_io io,
                             """
                             ** (RuntimeError) expected #{TestServer.format_instance(instance)} to be running, but it exited

                             shutdown
                             """

      assert_stacktrace stacktrace,
                        [
                          {TestServer.UDP, :start, 1, _},
                          {TestServer.UDP, :start!, 1, _},
                          ^start_stacktrace_entry
                        ]
    end

    test "when receiver process exits" do
      defmodule StartReceiverProcessCrashTest do
        use ExUnit.Case

        test "fails" do
          {instance, start_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.UDP.start!()
            end

          {TestServer.UDP, instance_pid} = instance
          monitor = Process.monitor(instance_pid)
          options = TestServer.UDP.Instance.options(instance)
          receiver_pid = Keyword.fetch!(options, :receiver)

          assert Process.exit(receiver_pid, :kill)
          assert_receive {:DOWN, ^monitor, :process, ^instance_pid, _reason}

          send(__MODULE__, {:instance, instance})
          send(__MODULE__, {:start, start_stacktrace_entry})
        end
      end

      Process.register(self(), StartReceiverProcessCrashTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:instance, instance}
      assert_received {:start, start_stacktrace_entry}

      assert_test_failure_io io,
                             """
                             ** (RuntimeError) expected #{TestServer.format_instance(instance)} to be running, but it exited

                             shutdown: :killed
                             """

      assert_stacktrace stacktrace,
                        [
                          {TestServer.UDP, :start, 1, _},
                          {TestServer.UDP, :start!, 1, _},
                          ^start_stacktrace_entry
                        ]
    end

    test "with `transport: :dtls` option when receiver exits" do
      defmodule StartDtlsReceiverProcessCrashTest do
        use ExUnit.Case

        test "fails" do
          {instance, start_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.UDP.start!(transport: :dtls)
            end

          {TestServer.UDP, instance_pid} = instance
          monitor = Process.monitor(instance_pid)
          options = TestServer.UDP.Instance.options(instance)
          receiver_pid = Keyword.fetch!(options, :receiver)

          assert Process.exit(receiver_pid, :kill)
          assert_receive {:DOWN, ^monitor, :process, ^instance_pid, _reason}

          send(__MODULE__, {:instance, instance})
          send(__MODULE__, {:start, start_stacktrace_entry})
        end
      end

      Process.register(self(), StartDtlsReceiverProcessCrashTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:instance, instance}
      assert_received {:start, start_stacktrace_entry}

      assert_test_failure_io io,
                             """
                             ** (RuntimeError) expected #{TestServer.format_instance(instance)} to be running, but it exited

                             shutdown: :killed
                             """

      assert_stacktrace stacktrace,
                        [
                          {TestServer.UDP, :start, 1, _},
                          {TestServer.UDP, :start!, 1, _},
                          ^start_stacktrace_entry
                        ]
    end

    # Remove tag when Elixir 1.15 is no longer supported.
    # OTP 24 DTLS listener does not use receiver_spawn_opts.
    @tag :skip_on_otp_24

    test "with `transport: :dtls` option when transport accept returns an error" do
      defmodule StartTransportAcceptErrorTest do
        use ExUnit.Case

        alias unquote(__MODULE__).DTLSClient

        test "fails" do
          {instance, start_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.UDP.start!(
                transport: :dtls,
                # OTP opens the listener before it uses the option to spawn a
                # peer. This allows us to test transport accept error.
                tls: [receiver_spawn_opts: [priority: :invalid]]
              )
            end

          {TestServer.UDP, instance_pid} = instance

          receiver_pid =
            instance |> TestServer.UDP.Instance.options() |> Keyword.fetch!(:receiver)

          instance_monitor = Process.monitor(instance_pid)
          receiver_monitor = Process.monitor(receiver_pid)
          {:monitored_by, monitorers} = Process.info(receiver_pid, :monitored_by)
          true = self() in monitorers
          address = TestServer.UDP.address(instance)
          client = Task.async(fn -> DTLSClient.connect(address, verify: :verify_none) end)

          try do
            assert_receive {:DOWN, ^receiver_monitor, :process, ^receiver_pid, receiver_reason},
                           1_000

            assert_receive {:DOWN, ^instance_monitor, :process, ^instance_pid, instance_reason},
                           1_000

            send(__MODULE__, {:instance, instance})
            send(__MODULE__, {:start, start_stacktrace_entry})
            send(__MODULE__, {:reason, {:receiver, receiver_reason}})
            send(__MODULE__, {:reason, {:instance, instance_reason}})
          after
            Task.shutdown(client, :brutal_kill)
          end
        end
      end

      Process.register(self(), StartTransportAcceptErrorTest)

      assert {{io, stacktrace}, _log} = with_log(fn -> assert_test_run_failure() end)
      assert_received {:instance, instance}
      assert_received {:start, start_stacktrace_entry}
      assert_received {:reason, {:receiver, receiver_reason}}
      assert_received {:reason, {:instance, instance_reason}}
      assert {exception, error_stacktrace} = receiver_reason
      assert %RuntimeError{} = exception

      assert "expected listener to accept socket, got: " <> accept_reason =
               Exception.message(exception)

      assert accept_reason =~ ":badarg"
      assert [{TestServer.UDP.Server, :accept_loop, 2, _} | _] = error_stacktrace
      assert instance_reason == {:shutdown, receiver_reason}

      expected_error_message =
        """
        ** (RuntimeError) expected #{TestServer.format_instance(instance)} to be running, but it exited

        ** (RuntimeError) #{Exception.message(exception)}
        """

      expected_trace = "TestServer.UDP.Server.accept_loop/2"

      expected_message =
        ~r/\A#{Regex.escape(expected_error_message)}.*#{Regex.escape(expected_trace)}/s

      assert_test_failure_io io, expected_message

      assert_stacktrace stacktrace,
                        [
                          {TestServer.UDP, :start, 1, _},
                          {TestServer.UDP, :start!, 1, _},
                          ^start_stacktrace_entry
                        ]
    end

    test "when peer process exits" do
      defmodule StartPeerProcessCrashTest do
        use ExUnit.Case

        test "fails" do
          {instance, start_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.UDP.start!()
            end

          {TestServer.UDP, instance_pid} = instance
          monitor = Process.monitor(instance_pid)
          :ok = TestServer.UDP.handle()
          {:ok, socket} = UDPClient.open()
          :ok = UDPClient.send(socket, TestServer.UDP.address(), "ping")
          {:ok, "ping"} = UDPClient.receive_data(socket)
          [%{owner: owner_pid}] = TestServer.UDP.Instance.peers(instance)

          assert Process.exit(owner_pid, :kill)
          assert_receive {:DOWN, ^monitor, :process, ^instance_pid, _reason}

          send(__MODULE__, {:instance, instance})
          send(__MODULE__, {:start, start_stacktrace_entry})
        end
      end

      Process.register(self(), StartPeerProcessCrashTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:instance, instance}
      assert_received {:start, start_stacktrace_entry}

      assert_test_failure_io io,
                             """
                             ** (RuntimeError) expected #{TestServer.format_instance(instance)} to be running, but it exited

                             shutdown: :killed
                             """

      assert_stacktrace stacktrace,
                        [
                          {TestServer.UDP, :start, 1, _},
                          {TestServer.UDP, :start!, 1, _},
                          ^start_stacktrace_entry
                        ]
    end

    test "with `transport: :dtls` option when peer process exits" do
      defmodule StartWithDTLSPeerProcessCrashTest do
        use ExUnit.Case

        test "fails" do
          {instance, start_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.UDP.start!(transport: :dtls)
            end

          {TestServer.UDP, instance_pid} = instance
          monitor = Process.monitor(instance_pid)
          peer = TestServer.UDP.peer()
          tls_options = unquote(__MODULE__).tls_options()
          {:ok, socket} = DTLSClient.connect(TestServer.UDP.address(), tls_options)
          :ok = TestServer.UDP.send(peer)
          {:ok, "ping"} = DTLSClient.receive_data(socket)
          [%{owner: owner_pid}] = TestServer.UDP.Instance.peers(instance)

          assert Process.exit(owner_pid, :kill)
          assert_receive {:DOWN, ^monitor, :process, ^instance_pid, _reason}

          send(__MODULE__, {:instance, instance})
          send(__MODULE__, {:start, start_stacktrace_entry})
        end
      end

      Process.register(self(), StartWithDTLSPeerProcessCrashTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:instance, instance}
      assert_received {:start, start_stacktrace_entry}

      assert_test_failure_io io,
                             """
                             ** (RuntimeError) expected #{TestServer.format_instance(instance)} to be running, but it exited

                             shutdown: :killed
                             """

      assert_stacktrace stacktrace,
                        [
                          {TestServer.UDP, :start, 1, _},
                          {TestServer.UDP, :start!, 1, _},
                          ^start_stacktrace_entry
                        ]
    end
  end

  describe "start!/1" do
    test "returns instance" do
      assert {TestServer.UDP, instance_pid} = TestServer.UDP.start!()
      assert is_pid(instance_pid)
    end

    test "when start fails due to server option validation" do
      assert_raise_at_call ArgumentError do
        TestServer.UDP.start!(port: :invalid)
      end
    end

    for {ip, text, text_port} <- [
          {:any, "", " on port "},
          {:loopback, " on localhost", " on localhost:"},
          {{127, 0, 0, 1}, " on 127.0.0.1", " on 127.0.0.1:"},
          {{0, 0, 0, 0, 0, 0, 0, 1}, " on [::1]", " on [::1]:"}
        ] do
      test "when start fails with `ip: #{inspect(ip)}`" do
        assert_raise_at_call RuntimeError,
                             """
                             expected TestServer.UDP instance#{unquote(text)} to start

                             :badarg
                             """ do
          TestServer.UDP.start!(ip: unquote(Macro.escape(ip)), listen: [invalid: 1])
        end
      end

      test "when start fails with `ip: #{inspect(ip)}` and `:port`" do
        instance = TestServer.UDP.start!(ip: unquote(Macro.escape(ip)))
        port = instance |> TestServer.UDP.Instance.options() |> Keyword.fetch!(:port)

        assert_raise_at_call RuntimeError,
                             """
                             expected TestServer.UDP instance#{unquote(text_port)}#{port} to start

                             :eaddrinuse
                             """ do
          TestServer.UDP.start!(port: port, ip: unquote(Macro.escape(ip)))
        end
      end
    end
  end

  describe "stop/1" do
    test "when no instance running" do
      assert_raise_at_call RuntimeError,
                           "expected TestServer.UDP.Instance to be running" do
        TestServer.UDP.stop()
      end
    end

    test "with stopped instance" do
      instance = TestServer.UDP.start!()

      {:ok, stop_stacktrace_entry} =
        with_call_stacktrace_entry do
          TestServer.UDP.stop()
        end

      assert_raise_at_call RuntimeError,
                           """
                           expected #{TestServer.format_instance(instance)} to be running, but it was stopped

                           Stopped at #{format_stacktrace_entry(stop_stacktrace_entry)}
                           """ do
        TestServer.UDP.stop(instance)
      end
    end

    test "when multiple instances are running" do
      {{:ok, instance_1}, start_stacktrace_entry_1} =
        with_call_stacktrace_entry do
          TestServer.UDP.start()
        end

      {{:ok, instance_2}, start_stacktrace_entry_2} =
        with_call_stacktrace_entry do
          TestServer.UDP.start()
        end

      assert_raise_at_call RuntimeError,
                           """
                           expected exactly one instance to be running, got 2

                           Pass the instance to #{format_mfa(TestServer.UDP, :stop, 1)} when running multiple instances.

                           The following instances are currently running:

                             #1: #{TestServer.format_instance(instance_1)}
                                 started at #{format_stacktrace_entry(start_stacktrace_entry_1)}

                             #2: #{TestServer.format_instance(instance_2)}
                                 started at #{format_stacktrace_entry(start_stacktrace_entry_2)}
                           """ do
        TestServer.UDP.stop()
      end

      assert TestServer.UDP.stop(instance_1) == :ok
      assert TestServer.UDP.stop() == :ok
    end

    test "when started with `transport: :udp` option" do
      instance = TestServer.UDP.start!(transport: :udp)
      {TestServer.UDP, instance_pid} = instance
      peer = TestServer.UDP.peer()
      :ok = TestServer.UDP.handle(peer, to: fn _data, state -> {:ok, state} end)
      address = TestServer.UDP.address()
      {:ok, socket} = UDPClient.open()
      :ok = UDPClient.send(socket, address, "ping")
      :ok = TestServer.UDP.send(peer)
      {:ok, "ping"} = UDPClient.receive_data(socket)
      [%{owner: owner_pid}] = TestServer.UDP.Instance.peers(instance)
      monitor = Process.monitor(owner_pid)
      {:monitored_by, monitorers} = Process.info(owner_pid, :monitored_by)
      true = self() in monitorers
      options = TestServer.UDP.Instance.options(instance)
      receiver_pid = Keyword.fetch!(options, :receiver)

      assert TestServer.UDP.stop() == :ok

      assert_receive {:DOWN, ^monitor, :process, ^owner_pid, :shutdown}
      refute Process.alive?(instance_pid)
      refute Process.alive?(receiver_pid)
      assert UDPClient.send(socket, address, "ping") == :ok
      assert UDPClient.receive_data(socket, 10) == {:error, :timeout}
    end

    test "when started with `transport: :dtls` option" do
      instance = TestServer.UDP.start!(transport: :dtls)
      {TestServer.UDP, instance_pid} = instance
      peer = TestServer.UDP.peer()
      address = TestServer.UDP.address()
      tls_options = tls_options()
      {:ok, socket} = DTLSClient.connect(address, tls_options)
      :ok = TestServer.UDP.send(peer)
      {:ok, "ping"} = DTLSClient.receive_data(socket)
      [%{owner: owner_pid}] = TestServer.UDP.Instance.peers(instance)
      monitor = Process.monitor(owner_pid)
      {:monitored_by, monitorers} = Process.info(owner_pid, :monitored_by)
      true = self() in monitorers
      options = TestServer.UDP.Instance.options(instance)
      receiver_pid = Keyword.fetch!(options, :receiver)

      assert TestServer.UDP.stop() == :ok

      assert_receive {:DOWN, ^monitor, :process, ^owner_pid, :shutdown}
      refute Process.alive?(instance_pid)
      refute Process.alive?(receiver_pid)
      assert {:error, :timeout} = DTLSClient.connect(address, tls_options, 10)
      assert {:error, :closed} = DTLSClient.receive_data(socket)
    end
  end

  describe "address/2" do
    test "when no instance running" do
      assert_raise_at_call RuntimeError,
                           "expected TestServer.UDP.Instance to be running" do
        TestServer.UDP.address()
      end
    end

    test "with stopped instance" do
      instance = TestServer.UDP.start!()

      {:ok, stop_stacktrace_entry} =
        with_call_stacktrace_entry do
          TestServer.UDP.stop()
        end

      assert_raise_at_call RuntimeError,
                           """
                           expected #{TestServer.format_instance(instance)} to be running, but it was stopped

                           Stopped at #{format_stacktrace_entry(stop_stacktrace_entry)}
                           """ do
        TestServer.UDP.address(instance)
      end
    end

    test "when multiple instances are running" do
      {instance_1, start_stacktrace_entry_1} =
        with_call_stacktrace_entry do
          TestServer.UDP.start!()
        end

      {instance_2, start_stacktrace_entry_2} =
        with_call_stacktrace_entry do
          TestServer.UDP.start!()
        end

      assert_raise_at_call RuntimeError,
                           """
                           expected exactly one instance to be running, got 2

                           Pass the instance to #{format_mfa(TestServer.UDP, :address, 2)} when running multiple instances.

                           The following instances are currently running:

                             #1: #{TestServer.format_instance(instance_1)}
                                 started at #{format_stacktrace_entry(start_stacktrace_entry_1)}

                             #2: #{TestServer.format_instance(instance_2)}
                                 started at #{format_stacktrace_entry(start_stacktrace_entry_2)}
                           """ do
        TestServer.UDP.address()
      end

      refute TestServer.UDP.address(instance_1) == TestServer.UDP.address(instance_2)
    end

    test "with invalid options" do
      TestServer.UDP.start!()

      assert_raise_at_call ArgumentError,
                           ~r/unknown keys \[:ip\] in \[ip: \{127, 0, 0, 2\}\]/ do
        TestServer.UDP.address(ip: {127, 0, 0, 2})
      end
    end

    test "with invalid `:host` option" do
      TestServer.UDP.start!()

      assert_raise_at_call ArgumentError,
                           "expected :host to be a binary, got: :invalid" do
        TestServer.UDP.address(host: :invalid)
      end
    end

    test "returns" do
      instance = TestServer.UDP.start!()
      port = instance |> TestServer.UDP.Instance.options() |> Keyword.fetch!(:port)

      assert TestServer.UDP.address() == {"localhost", port}
    end

    private_inet_ip = Application.compile_env(:test_server, :private_inet_ip)
    private_inet6_ip = Application.compile_env(:test_server, :private_inet6_ip)

    for {ip, bind_ip, host_ip, ipfamily} <- [
          {:loopback, {127, 0, 0, 1}, {127, 0, 0, 1}, :inet},
          {:any, {0, 0, 0, 0}, {127, 0, 0, 1}, :inet},
          {private_inet_ip, private_inet_ip, private_inet_ip, :inet},
          {private_inet6_ip, private_inet6_ip, private_inet6_ip, :inet6}
        ] do
      test "with `:host` option when started with `ip: #{inspect(ip)}` option when started with `ipfamily: #{inspect(ipfamily)}`" do
        options = [ip: unquote(Macro.escape(ip)), ipfamily: unquote(ipfamily)]
        instance = TestServer.UDP.start!(options)
        ip = instance |> TestServer.UDP.Instance.options() |> Keyword.fetch!(:ip)
        :ok = TestServer.UDP.handle()

        address = TestServer.UDP.address(host: "example.test")

        assert ip == unquote(Macro.escape(bind_ip))
        assert {host, port} = address
        assert host == "example.test"
        assert host = to_charlist(host)
        assert :inet.getaddr(host, unquote(ipfamily)) == {:ok, unquote(Macro.escape(host_ip))}
        assert {:ok, socket} = UDPClient.open(unquote(ipfamily))
        assert UDPClient.send(socket, address, "ping") == :ok
        assert {:ok, data} = UDPClient.receive_data(socket, :raw)
        assert data == {unquote(Macro.escape(host_ip)), port, "ping"}
      end
    end
  end

  describe "cacerts/1" do
    test "when no instance running" do
      assert_raise_at_call RuntimeError,
                           "expected TestServer.UDP.Instance to be running" do
        TestServer.UDP.cacerts()
      end
    end

    test "with stopped instance" do
      instance = TestServer.UDP.start!()

      {:ok, stop_stacktrace_entry} =
        with_call_stacktrace_entry do
          TestServer.UDP.stop()
        end

      assert_raise_at_call RuntimeError,
                           """
                           expected #{TestServer.format_instance(instance)} to be running, but it was stopped

                           Stopped at #{format_stacktrace_entry(stop_stacktrace_entry)}
                           """ do
        TestServer.UDP.cacerts(instance)
      end
    end

    test "when not started with `transport: :dtls` option" do
      instance = TestServer.UDP.start!()

      assert_raise_at_call RuntimeError,
                           "expected #{TestServer.format_instance(instance)} to be running with [transport: :dtls] option" do
        TestServer.UDP.cacerts()
      end
    end

    test "when started with a custom DTLS key without CA certificates" do
      tls_options =
        []
        |> TestServer.put_tls_options(key_type: {:ec, :secp256r1})
        |> Keyword.fetch!(:tls)
        |> Keyword.delete(:cacerts)

      instance = TestServer.UDP.start!(transport: :dtls, tls: tls_options)

      assert_raise_at_call RuntimeError,
                           "expected #{TestServer.format_instance(instance)} to have generated CA certificates, but it was started with custom DTLS key in `:tls` option" do
        TestServer.UDP.cacerts()
      end
    end
  end

  describe "peer/2" do
    test "with stopped instance" do
      instance = TestServer.UDP.start!()

      {:ok, stop_stacktrace_entry} =
        with_call_stacktrace_entry do
          TestServer.UDP.stop()
        end

      assert_raise_at_call RuntimeError,
                           """
                           expected #{TestServer.format_instance(instance)} to be running, but it was stopped

                           Stopped at #{format_stacktrace_entry(stop_stacktrace_entry)}
                           """ do
        TestServer.UDP.peer(instance)
      end
    end

    test "when multiple instances are running" do
      {{:ok, instance_1}, start_stacktrace_entry_1} =
        with_call_stacktrace_entry do
          TestServer.UDP.start()
        end

      {{:ok, instance_2}, start_stacktrace_entry_2} =
        with_call_stacktrace_entry do
          TestServer.UDP.start()
        end

      assert_raise_at_call RuntimeError,
                           """
                           expected exactly one instance to be running, got 2

                           Pass the instance to #{format_mfa(TestServer.UDP, :peer, 1)} when running multiple instances.

                           The following instances are currently running:

                             #1: #{TestServer.format_instance(instance_1)}
                                 started at #{format_stacktrace_entry(start_stacktrace_entry_1)}

                             #2: #{TestServer.format_instance(instance_2)}
                                 started at #{format_stacktrace_entry(start_stacktrace_entry_2)}
                           """ do
        TestServer.UDP.peer()
      end

      assert TestServer.UDP.peer(instance_1)

      :ok = TestServer.UDP.stop(instance_1)
    end

    test "when no datagram is received" do
      defmodule PeerNoDatagramReceivedTest do
        use ExUnit.Case

        test "fails" do
          {_peer, connection_stacktrace_entry_1} =
            with_call_stacktrace_entry do
              TestServer.UDP.peer()
            end

          {_peer, connection_stacktrace_entry_2} =
            with_call_stacktrace_entry do
              TestServer.UDP.peer()
            end

          send(__MODULE__, {:connection, connection_stacktrace_entry_1})
          send(__MODULE__, {:connection, connection_stacktrace_entry_2})
        end
      end

      Process.register(self(), PeerNoDatagramReceivedTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:connection, connection_stacktrace_entry_1}
      assert_received {:connection, connection_stacktrace_entry_2}

      assert_test_failure_io io,
                             """
                             ** (RuntimeError) expected all peers to be used before the test ended

                               #1: #{format_stacktrace_entry(connection_stacktrace_entry_1)}
                               #2: #{format_stacktrace_entry(connection_stacktrace_entry_2)}
                             """

      assert_stacktrace stacktrace,
                        [
                          {TestServer.UDP, :start, 1, _},
                          {TestServer.UDP, :start!, 1, _},
                          {TestServer.UDP, :peer, 0, _},
                          ^connection_stacktrace_entry_1
                        ]
    end

    test "when receiving an unexpected datagram" do
      defmodule PeerUnexpectedDatagramReceivedTest do
        use ExUnit.Case

        test "fails" do
          {_instance, start_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.UDP.start!(log: false)
            end

          assert {:ok, socket} = UDPClient.open()
          assert UDPClient.send(socket, TestServer.UDP.address(), "ping") == :ok
          assert {:ok, data} = UDPClient.receive_data(socket)

          send(__MODULE__, {:start, start_stacktrace_entry})
          send(__MODULE__, {:data, data})
        end
      end

      Process.register(self(), PeerUnexpectedDatagramReceivedTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:start, start_stacktrace_entry}
      assert_received {:data, data}

      expected_message =
        """
        ** (RuntimeError) expected an available peer

        The peer could not be assigned because there are no available peers.
        """

      assert_test_failure_io io, expected_message

      assert_stacktrace stacktrace,
                        [
                          {TestServer.UDP, :start, 1, _},
                          {TestServer.UDP, :start!, 1, _},
                          ^start_stacktrace_entry
                        ]

      assert data == expected_message
    end

    test "when receiving an unexpected peer after all peers are used" do
      defmodule PeerUnexpectedDatagramReceivedAfterUsedTest do
        use ExUnit.Case

        test "fails" do
          {_instance, start_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.UDP.start!(log: false)
            end

          {:ok, handle_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.UDP.handle()
            end

          assert {:ok, socket_1} = UDPClient.open()
          assert {:ok, socket_2} = UDPClient.open()
          assert UDPClient.send(socket_1, TestServer.UDP.address(), "ping") == :ok
          assert UDPClient.receive_data(socket_1) == {:ok, "ping"}
          assert UDPClient.send(socket_2, TestServer.UDP.address(), "ping") == :ok
          assert {:ok, data} = UDPClient.receive_data(socket_2)

          send(__MODULE__, {:start, start_stacktrace_entry})
          send(__MODULE__, {:handle, handle_stacktrace_entry})
          send(__MODULE__, {:data, data})
        end
      end

      Process.register(self(), PeerUnexpectedDatagramReceivedAfterUsedTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:start, start_stacktrace_entry}
      assert_received {:handle, handle_stacktrace_entry}
      assert_received {:data, data}

      expected_message =
        """
        ** (RuntimeError) expected an available peer

        The peer could not be assigned because there are no available peers. The following peers were registered:

          #1: #{format_stacktrace_entry(handle_stacktrace_entry)}
        """

      assert_test_failure_io io, expected_message

      assert_stacktrace stacktrace,
                        [
                          {TestServer.UDP, :start, 1, _},
                          {TestServer.UDP, :start!, 1, _},
                          ^start_stacktrace_entry
                        ]

      assert data == expected_message
    end

    test "with multiple peers" do
      peer_1 = TestServer.UDP.peer()
      peer_2 = TestServer.UDP.peer()

      TestServer.UDP.handle(peer_1, to: fn _, state -> {:reply, "peer 1", state} end)
      TestServer.UDP.handle(peer_2, to: fn _, state -> {:reply, "peer 2", state} end)

      assert {:ok, socket_1} = UDPClient.open()
      assert {:ok, socket_2} = UDPClient.open()
      assert UDPClient.send(socket_2, TestServer.UDP.address(), "ping") == :ok
      assert UDPClient.receive_data(socket_2) == {:ok, "peer 1"}
      assert UDPClient.send(socket_1, TestServer.UDP.address(), "ping") == :ok
      assert UDPClient.receive_data(socket_1) == {:ok, "peer 2"}
    end

    test "when a peer process has exited" do
      defmodule HandlePeerProcessCrashWithRaiseTest do
        use ExUnit.Case

        test "continues receiving" do
          instance = TestServer.UDP.start!(log: false)
          peer_1 = TestServer.UDP.peer(instance)
          peer_2 = TestServer.UDP.peer(instance)
          address = TestServer.UDP.address(instance)

          {to, to_stacktrace_entry} =
            with_call_stacktrace_entry do
              fn _data, _state -> raise "boom" end
            end

          TestServer.UDP.handle(peer_1, to: to)
          TestServer.UDP.handle(peer_2)

          assert {:ok, socket} = UDPClient.open()
          assert UDPClient.send(socket, address, "first") == :ok
          assert {:ok, data} = UDPClient.receive_data(socket)
          assert data == "** (RuntimeError) boom"
          assert [%{owner: owner_pid}, _peer] = TestServer.UDP.Instance.peers(instance)
          assert monitor = Process.monitor(owner_pid)
          assert_receive {:DOWN, ^monitor, :process, ^owner_pid, _reason}
          assert UDPClient.send(socket, address, "ping") == :ok
          assert {:ok, data} = UDPClient.receive_data(socket)

          assert {:ok, socket} = UDPClient.open()
          assert UDPClient.send(socket, address, "ping") == :ok
          assert UDPClient.receive_data(socket) == {:ok, "ping"}

          send(__MODULE__, {:to, to_stacktrace_entry})
          send(__MODULE__, {:data, data})
        end
      end

      Process.register(self(), HandlePeerProcessCrashWithRaiseTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:data, data}
      assert_received {:to, to_stacktrace_entry}
      assert_test_failure_io io, "** (RuntimeError) boom"
      assert_stacktrace stacktrace, [^to_stacktrace_entry | _full_stacktrace]
      assert data == "** (RuntimeError) expected peer process to be alive"
    end
  end

  describe "handle/2" do
    test "with stopped instance" do
      peer = TestServer.UDP.peer()
      {instance, _peer_ref} = peer

      {:ok, stop_stacktrace_entry} =
        with_call_stacktrace_entry do
          TestServer.UDP.stop()
        end

      assert_raise_at_call RuntimeError,
                           """
                           expected #{TestServer.format_instance(instance)} to be running, but it was stopped

                           Stopped at #{format_stacktrace_entry(stop_stacktrace_entry)}
                           """ do
        TestServer.UDP.handle(peer)
      end
    end

    test "when multiple instances are running" do
      {instance_1, start_stacktrace_entry_1} =
        with_call_stacktrace_entry do
          TestServer.UDP.start!()
        end

      {instance_2, start_stacktrace_entry_2} =
        with_call_stacktrace_entry do
          TestServer.UDP.start!()
        end

      assert_raise_at_call RuntimeError,
                           """
                           expected exactly one instance to be running, got 2

                           Pass the instance to #{format_mfa(TestServer.UDP, :handle, 2)} when running multiple instances.

                           The following instances are currently running:

                             #1: #{TestServer.format_instance(instance_1)}
                                 started at #{format_stacktrace_entry(start_stacktrace_entry_1)}

                             #2: #{TestServer.format_instance(instance_2)}
                                 started at #{format_stacktrace_entry(start_stacktrace_entry_2)}
                           """ do
        TestServer.UDP.handle()
      end
    end

    test "with multiple peers" do
      {_peer_1, peer_stacktrace_entry_1} =
        with_call_stacktrace_entry do
          TestServer.UDP.peer()
        end

      {_peer_2, peer_stacktrace_entry_2} =
        with_call_stacktrace_entry do
          TestServer.UDP.peer()
        end

      assert_raise_at_call RuntimeError,
                           """
                           expected exactly one peer to be registered, got 2

                           Pass the peer to TestServer.UDP.handle/2 when registering multiple peers.

                           The following peers are registered:

                             #1: #{format_stacktrace_entry(peer_stacktrace_entry_1)}
                             #2: #{format_stacktrace_entry(peer_stacktrace_entry_2)}
                           """ do
        TestServer.UDP.handle()
      end

      TestServer.UDP.stop()
    end

    test "when peer doesn't exist" do
      instance = TestServer.UDP.start!()
      peer_ref = make_ref()
      peer = {instance, peer_ref}

      assert_raise_at_call RuntimeError,
                           "expected #{TestServer.format_instance(instance)} to have a peer registered under #{inspect(peer_ref)}" do
        TestServer.UDP.handle(peer)
      end
    end

    test "with invalid options" do
      peer = TestServer.UDP.peer()

      assert_raise_at_call ArgumentError,
                           ~r/unknown keys \[:invalid\] in \[invalid: :option\]/ do
        TestServer.UDP.handle(peer, invalid: :option)
      end

      assert_raise_at_call ArgumentError,
                           "expected :match to be a 2-arity function, got: :invalid" do
        TestServer.UDP.handle(peer, match: :invalid)
      end

      match_fn = fn _state -> true end

      assert_raise_at_call ArgumentError,
                           "expected :match to be a 2-arity function, got: #{inspect(match_fn)}" do
        TestServer.UDP.handle(peer, match: match_fn)
      end

      assert_raise_at_call ArgumentError,
                           "expected :to to be a 2-arity function, got: :invalid" do
        TestServer.UDP.handle(peer, to: :invalid)
      end

      to_fn = fn state -> {:ok, state} end

      assert_raise_at_call ArgumentError,
                           "expected :to to be a 2-arity function, got: #{inspect(to_fn)}" do
        TestServer.UDP.handle(peer, to: to_fn)
      end

      TestServer.UDP.stop()
    end

    test "when no data received" do
      defmodule HandleNoDatagramReceivedTest do
        use ExUnit.Case

        test "fails" do
          {:ok, handle_stacktrace_entry_1} =
            with_call_stacktrace_entry do
              TestServer.UDP.handle()
            end

          {:ok, handle_stacktrace_entry_2} =
            with_call_stacktrace_entry do
              TestServer.UDP.handle()
            end

          send(__MODULE__, {:handle, handle_stacktrace_entry_1})
          send(__MODULE__, {:handle, handle_stacktrace_entry_2})
        end
      end

      Process.register(self(), HandleNoDatagramReceivedTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:handle, handle_stacktrace_entry_1}
      assert_received {:handle, handle_stacktrace_entry_2}

      assert_test_failure_io io,
                             """
                             ** (RuntimeError) expected to receive a datagram before the test ended

                             The following handlers are active:

                               #1: #{format_stacktrace_entry(handle_stacktrace_entry_1)}
                               #2: #{format_stacktrace_entry(handle_stacktrace_entry_2)}
                             """

      assert_stacktrace stacktrace,
                        [
                          {TestServer.UDP, :start, 1, _},
                          {TestServer.UDP, :start!, 1, _},
                          {TestServer.UDP, :peer, 0, _},
                          {TestServer.UDP, :handle, 1, _},
                          ^handle_stacktrace_entry_1
                        ]
    end

    test "when receiving unexpected datagram" do
      defmodule HandleUnexpectedDatagramReceivedTest do
        use ExUnit.Case

        test "fails" do
          TestServer.UDP.start!(log: false)

          {_peer, peer_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.UDP.peer()
            end

          # Other peer's handlers should not show up in the error
          :ok = TestServer.UDP.handle(TestServer.UDP.peer())

          assert {:ok, socket} = UDPClient.open()
          assert UDPClient.send(socket, TestServer.UDP.address(), "ping") == :ok
          assert {:ok, data} = UDPClient.receive_data(socket)

          send(__MODULE__, {:peer, peer_stacktrace_entry})
          send(__MODULE__, {:data, data})
        end
      end

      Process.register(self(), HandleUnexpectedDatagramReceivedTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:peer, peer_stacktrace_entry}
      assert_received {:data, data}

      expected_message =
        """
        ** (RuntimeError) expected a handler to match datagram "ping"

        There are no active handlers.
        """

      assert_test_failure_io io, expected_message
      assert_stacktrace stacktrace, [^peer_stacktrace_entry]
      assert data == expected_message
    end

    test "when receiving unexpected data before all handlers are processed" do
      defmodule HandleUnexpectedDatagramReceivedBeforeProcessedTest do
        use ExUnit.Case

        test "fails" do
          TestServer.UDP.start!(log: false)

          {:ok, handle_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.UDP.handle(match: fn _data, _state -> false end)
            end

          assert {:ok, socket} = UDPClient.open()
          assert UDPClient.send(socket, TestServer.UDP.address(), "ping") == :ok
          assert {:ok, data} = UDPClient.receive_data(socket)

          send(__MODULE__, {:handle, handle_stacktrace_entry})
          send(__MODULE__, {:data, data})
        end
      end

      Process.register(self(), HandleUnexpectedDatagramReceivedBeforeProcessedTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:handle, handle_stacktrace_entry}
      assert_received {:data, data}

      expected_message =
        """
        ** (RuntimeError) expected a handler to match datagram "ping"

        The following handlers are active:

          #1: #{format_stacktrace_entry(handle_stacktrace_entry)}
        """

      assert_test_failure_io io, expected_message
      assert_stacktrace stacktrace, [^handle_stacktrace_entry]
      assert data == expected_message
    end

    test "when receiving unexpected data after all handlers are processed" do
      defmodule HandleUnexpectedDatagramReceivedAfterProcessedTest do
        use ExUnit.Case

        test "fails" do
          TestServer.UDP.start!(log: false)

          {:ok, handle_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.UDP.handle()
            end

          assert {:ok, socket} = UDPClient.open()
          assert UDPClient.send(socket, TestServer.UDP.address(), "first") == :ok
          assert UDPClient.receive_data(socket) == {:ok, "first"}
          assert UDPClient.send(socket, TestServer.UDP.address(), "second") == :ok
          assert {:ok, data} = UDPClient.receive_data(socket)

          send(__MODULE__, {:handle, handle_stacktrace_entry})
          send(__MODULE__, {:data, data})
        end
      end

      Process.register(self(), HandleUnexpectedDatagramReceivedAfterProcessedTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:handle, handle_stacktrace_entry}
      assert_received {:data, data}

      expected_message =
        """
        ** (RuntimeError) expected a handler to match datagram "second"

        The following handlers have been processed:

          #1: #{format_stacktrace_entry(handle_stacktrace_entry)}
        """

      assert_test_failure_io io, expected_message
      assert_stacktrace stacktrace, [^handle_stacktrace_entry]
      assert data == expected_message
    end

    test "with no existing peer" do
      TestServer.UDP.handle()

      assert {:ok, socket} = UDPClient.open()
      assert UDPClient.send(socket, TestServer.UDP.address(), "ping") == :ok
      assert UDPClient.receive_data(socket) == {:ok, "ping"}
    end

    test "with existing peer" do
      TestServer.UDP.peer()
      TestServer.UDP.handle()

      assert {:ok, socket} = UDPClient.open()
      assert UDPClient.send(socket, TestServer.UDP.address(), "ping") == :ok
      assert UDPClient.receive_data(socket) == {:ok, "ping"}
    end

    # It's not possible to test actual SSL errors in a controlled manner so we
    # simulate it by sending a :ssl_error message to the owner process
    test "when receiving :ssl_error" do
      defmodule HandleSSLErrorTest do
        use ExUnit.Case

        test "fails" do
          instance = TestServer.UDP.start!(transport: :dtls, log: false)

          {peer, peer_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.UDP.peer()
            end

          assert {:ok, socket} =
                   DTLSClient.connect(TestServer.UDP.address(), unquote(__MODULE__).tls_options())

          assert TestServer.UDP.send(peer) == :ok
          assert DTLSClient.receive_data(socket) == {:ok, "ping"}

          assert [%{owner: owner_pid, socket: {:dtls, raw_socket}}] =
                   TestServer.UDP.Instance.peers(instance)

          send(owner_pid, {:ssl_error, raw_socket, :error})
          assert {:ok, data} = DTLSClient.receive_data(socket)

          send(__MODULE__, {:peer, peer_stacktrace_entry})
          send(__MODULE__, {:data, data})
        end
      end

      Process.register(self(), HandleSSLErrorTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:peer, peer_stacktrace_entry}
      assert_received {:data, data}

      expected_message = "** (RuntimeError) expected UDP data, got SSL error: :error"

      assert_test_failure_io io, expected_message
      assert_stacktrace stacktrace, [^peer_stacktrace_entry]
      assert data == expected_message
    end

    test "when `:match` function raises exception" do
      defmodule HandleMatchFunctionRaiseTest do
        use ExUnit.Case

        test "fails" do
          TestServer.UDP.start!(log: false)

          {match, match_stacktrace_entry} =
            with_call_stacktrace_entry do
              fn _data, _state -> raise "boom" end
            end

          TestServer.UDP.handle(match: match)

          assert {:ok, socket} = UDPClient.open()
          assert UDPClient.send(socket, TestServer.UDP.address(), "ping") == :ok
          assert {:ok, data} = UDPClient.receive_data(socket)
          assert UDPClient.receive_data(socket, 10) == {:error, :timeout}

          send(__MODULE__, {:match, match_stacktrace_entry})
          send(__MODULE__, {:data, data})
        end
      end

      Process.register(self(), HandleMatchFunctionRaiseTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:match, match_stacktrace_entry}
      assert_received {:data, data}

      expected_message = "** (RuntimeError) boom"

      assert_test_failure_io io, expected_message
      assert_stacktrace stacktrace, [^match_stacktrace_entry | _full_stacktrace]
      assert data == expected_message
    end

    test "with `:match` function" do
      TestServer.UDP.handle(
        match: fn data, _state -> data == "first" end,
        to: fn _data, state -> {:reply, "pong", state} end
      )

      TestServer.UDP.handle(to: fn _, state -> {:reply, "second", state} end)

      assert {:ok, socket} = UDPClient.open()
      assert UDPClient.send(socket, TestServer.UDP.address(), "second") == :ok
      assert UDPClient.receive_data(socket) == {:ok, "second"}
      assert UDPClient.send(socket, TestServer.UDP.address(), "first") == :ok
      assert UDPClient.receive_data(socket) == {:ok, "pong"}
    end

    test "when `:to` function raises exception" do
      defmodule HandleToFunctionRaiseTest do
        use ExUnit.Case

        test "fails" do
          TestServer.UDP.start!(log: false)

          {to, to_stacktrace_entry} =
            with_call_stacktrace_entry do
              fn _data, _state -> raise "boom" end
            end

          TestServer.UDP.handle(to: to)

          assert {:ok, socket} = UDPClient.open()
          assert UDPClient.send(socket, TestServer.UDP.address(), "ping") == :ok
          assert {:ok, data} = UDPClient.receive_data(socket)
          assert UDPClient.receive_data(socket, 10) == {:error, :timeout}

          send(__MODULE__, {:to, to_stacktrace_entry})
          send(__MODULE__, {:data, data})
        end
      end

      Process.register(self(), HandleToFunctionRaiseTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:to, to_stacktrace_entry}
      assert_received {:data, data}

      expected_message = "** (RuntimeError) boom"

      assert_test_failure_io io, expected_message
      assert_stacktrace stacktrace, [^to_stacktrace_entry | _full_stacktrace]
      assert Enum.any?(stacktrace, &match?({TestServer.UDP.Instance, :try_run_handler, 4, _}, &1))
      assert data == expected_message
    end

    test "when `:to` function returns an invalid response" do
      defmodule HandleToInvalidResponseTest do
        use ExUnit.Case

        test "fails" do
          TestServer.UDP.start!(log: false)

          {:ok, handle_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.UDP.handle(to: fn _data, _state -> :invalid end)
            end

          assert {:ok, socket} = UDPClient.open()
          assert UDPClient.send(socket, TestServer.UDP.address(), "ping") == :ok
          assert {:ok, data} = UDPClient.receive_data(socket)

          send(__MODULE__, {:handle, handle_stacktrace_entry})
          send(__MODULE__, {:data, data})
        end
      end

      Process.register(self(), HandleToInvalidResponseTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:handle, handle_stacktrace_entry}
      assert_received {:data, data}

      expected_message =
        """
        ** (RuntimeError) expected valid callback response, got: :invalid

        Expected one of:

          - {:reply, data :: iodata, state}
          - {:ok, state}
        """

      assert_test_failure_io io, expected_message
      assert_stacktrace stacktrace, [^handle_stacktrace_entry]
      assert data == expected_message
    end

    test "with `:to` function returning `{:reply, data, state}` with invalid data" do
      defmodule HandleToReplyResponseInvalidDataTest do
        use ExUnit.Case

        test "fails" do
          :ok = LogHandler.setup()
          _instance = TestServer.UDP.start!(log: false)

          {:ok, handle_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.UDP.handle(to: fn _data, state -> {:reply, :not_iodata, state} end)
            end

          assert {:ok, socket} = UDPClient.open()
          assert UDPClient.send(socket, TestServer.UDP.address(), "ping") == :ok
          assert {:ok, data} = UDPClient.receive_data(socket)

          # Wait for log to print
          assert_receive {:log, _msg}

          send(__MODULE__, {:handle, handle_stacktrace_entry})
          send(__MODULE__, {:data, data})
        end
      end

      Process.register(self(), HandleToReplyResponseInvalidDataTest)

      assert {{io, stacktrace}, log} = with_log(fn -> assert_test_run_failure() end)
      assert_received {:handle, handle_stacktrace_entry}
      assert_received {:data, data}

      expected_message = "** (RuntimeError) expected to send UDP data, got an error: :einval"

      assert_test_failure_io io, expected_message
      assert_stacktrace stacktrace, [^handle_stacktrace_entry]
      assert log =~ "Bad value on output port 'udp_inet'"
      assert data == expected_message
    end

    test "with `:to` function returning `{:reply, data, state}`" do
      TestServer.UDP.handle(to: fn _data, state -> {:reply, ["PO", [?N], "G"], state} end)

      assert {:ok, socket} = UDPClient.open()
      assert UDPClient.send(socket, TestServer.UDP.address(), "ping") == :ok
      assert UDPClient.receive_data(socket) == {:ok, "PONG"}
    end

    test "with `:to` function returning `{:ok, state}`" do
      TestServer.UDP.handle(to: fn _data, state -> {:ok, Map.put(state, :a, 1)} end)
      TestServer.UDP.handle(to: fn _data, state -> {:reply, inspect(state), state} end)

      assert {:ok, socket} = UDPClient.open()
      assert UDPClient.send(socket, TestServer.UDP.address(), "ping") == :ok
      assert UDPClient.send(socket, TestServer.UDP.address(), "ping") == :ok
      assert UDPClient.receive_data(socket) == {:ok, inspect(%{a: 1})}
    end
  end

  describe "send/2" do
    test "with stopped instance" do
      {TestServer.UDP, instance_pid} = TestServer.UDP.start!()
      peer = TestServer.UDP.peer()

      {:ok, stop_stacktrace_entry} =
        with_call_stacktrace_entry do
          TestServer.UDP.stop()
        end

      assert_raise_at_call RuntimeError,
                           """
                           expected TestServer.UDP.Instance #{inspect(instance_pid)} to be running, but it was stopped

                           Stopped at #{format_stacktrace_entry(stop_stacktrace_entry)}
                           """ do
        TestServer.UDP.send(peer)
      end
    end

    test "with invalid options" do
      peer = TestServer.UDP.peer()

      assert_raise_at_call ArgumentError,
                           ~r/unknown keys \[:invalid\] in \[invalid: :option\]/ do
        TestServer.UDP.send(peer, invalid: :option)
      end

      assert_raise_at_call ArgumentError,
                           "expected :to to be a 1-arity function, got: :invalid" do
        TestServer.UDP.send(peer, to: :invalid)
      end

      assert_raise_at_call ArgumentError,
                           ~r/expected :to to be a 1-arity function, got: #Function/ do
        TestServer.UDP.send(peer, to: fn _options, state -> {:ok, state} end)
      end

      assert_raise_at_call ArgumentError,
                           "expected :timeout to be a positive integer, got: :invalid" do
        TestServer.UDP.send(peer, timeout: :invalid)
      end

      assert_raise_at_call ArgumentError,
                           "expected :timeout to be a positive integer, got: 0" do
        TestServer.UDP.send(peer, timeout: 0)
      end

      assert_raise_at_call ArgumentError,
                           "expected :timeout to be a positive integer, got: -1" do
        TestServer.UDP.send(peer, timeout: -1)
      end

      TestServer.UDP.stop()
    end

    test "when peer doesn't exist" do
      instance = TestServer.UDP.start!()
      peer_ref = make_ref()
      peer = {instance, peer_ref}

      assert_raise_at_call RuntimeError,
                           "expected #{TestServer.format_instance(instance)} to have a peer registered under #{inspect(peer_ref)}" do
        TestServer.UDP.send(peer)
      end
    end

    test "when client has not sent a datagram" do
      peer = TestServer.UDP.peer()
      {instance, _peer_ref} = peer

      assert_raise_at_call RuntimeError,
                           "cannot send to peer on #{TestServer.format_instance(instance)} because no client has sent a datagram or established a DTLS connection" do
        TestServer.UDP.send(peer, timeout: 1)
      end

      TestServer.UDP.stop()
    end

    test "when started with `transport: :dtls` when client has disconnected" do
      instance = TestServer.UDP.start!(transport: :dtls)
      peer = TestServer.UDP.peer()

      assert {:ok, socket} = DTLSClient.connect(TestServer.UDP.address(), tls_options())
      assert TestServer.UDP.send(peer) == :ok
      assert DTLSClient.receive_data(socket) == {:ok, "ping"}
      assert [%{owner: owner_pid}] = TestServer.UDP.Instance.peers(instance)
      monitor = Process.monitor(owner_pid)
      {:monitored_by, monitorers} = Process.info(owner_pid, :monitored_by)
      true = self() in monitorers

      assert DTLSClient.close(socket) == :ok
      assert_receive {:DOWN, ^monitor, :process, ^owner_pid, _reason}

      assert_raise_at_call RuntimeError,
                           "cannot send to peer on #{TestServer.format_instance(instance)} because the client has disconnected" do
        TestServer.UDP.send(peer)
      end
    end

    test "when peer is not yet known" do
      instance = TestServer.UDP.start!()
      peer = TestServer.UDP.peer(instance)
      :ok = TestServer.UDP.handle(peer, to: fn _data, state -> {:ok, state} end)

      send_task =
        Task.async(fn ->
          TestServer.UDP.send(peer, to: fn state -> {:reply, "pong", state} end)
        end)

      wait_until(fn ->
        [%{subscribers: subscribers}] = TestServer.UDP.Instance.peers(instance)

        length(subscribers) == 1
      end)

      refute Task.yield(send_task, 0)
      assert {:ok, socket} = UDPClient.open()
      assert UDPClient.send(socket, TestServer.UDP.address(), "ping") == :ok
      assert Task.await(send_task) == :ok
      assert UDPClient.receive_data(socket) == {:ok, "pong"}
    end

    test "when a send timeout has no pending caller" do
      instance = TestServer.UDP.start!()
      {TestServer.UDP, instance_pid} = instance
      peer = TestServer.UDP.peer(instance)
      :ok = TestServer.UDP.handle(peer, to: fn _data, state -> {:ok, state} end)
      {:ok, socket} = UDPClient.open()
      :ok = UDPClient.send(socket, TestServer.UDP.address(instance), "connect")
      assert TestServer.UDP.send(peer, to: fn state -> {:ok, state} end) == :ok

      reply_tag = make_ref()
      from = {self(), reply_tag}
      send(instance_pid, {:timeout, from, {:send, 0}})

      assert [%{subscribers: []}] = TestServer.UDP.Instance.peers(instance)
      refute_received {^reply_tag, {:error, :enotconn}}
    end

    test "sends" do
      peer = TestServer.UDP.peer()
      TestServer.UDP.handle(peer, to: fn _data, state -> {:ok, state} end)
      {:ok, socket} = UDPClient.open()
      :ok = UDPClient.send(socket, TestServer.UDP.address(), "connect")

      TestServer.UDP.send(peer)

      assert UDPClient.receive_data(socket) == {:ok, "ping"}
    end

    test "when `:to` function raises exception" do
      defmodule SendToFunctionRaiseTest do
        use ExUnit.Case

        test "fails" do
          _instance = TestServer.UDP.start!(log: false)
          peer = TestServer.UDP.peer()
          :ok = TestServer.UDP.handle(peer, to: fn _data, state -> {:ok, state} end)
          {:ok, socket} = UDPClient.open()
          :ok = UDPClient.send(socket, TestServer.UDP.address(), "connect")

          {to, to_stacktrace_entry} =
            with_call_stacktrace_entry do
              fn _state -> raise "boom" end
            end

          TestServer.UDP.send(peer, to: to)

          assert {:ok, data} = UDPClient.receive_data(socket)
          assert UDPClient.receive_data(socket, 10) == {:error, :timeout}

          send(__MODULE__, {:to, to_stacktrace_entry})
          send(__MODULE__, {:data, data})
        end
      end

      Process.register(self(), SendToFunctionRaiseTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:to, to_stacktrace_entry}
      assert_received {:data, data}

      expected_message = "** (RuntimeError) boom"

      assert_test_failure_io io, expected_message
      assert_stacktrace stacktrace, [^to_stacktrace_entry | _full_stacktrace]
      assert data == expected_message
    end

    test "when `:to` function returns an invalid response" do
      defmodule SendToInvalidResponseTest do
        use ExUnit.Case

        test "fails" do
          _instance = TestServer.UDP.start!(log: false)
          peer = TestServer.UDP.peer()
          :ok = TestServer.UDP.handle(peer, to: fn _data, state -> {:ok, state} end)
          {:ok, socket} = UDPClient.open()
          :ok = UDPClient.send(socket, TestServer.UDP.address(), "connect")

          {:ok, send_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.UDP.send(peer, to: fn _state -> :invalid end)
            end

          assert {:ok, data} = UDPClient.receive_data(socket)

          send(__MODULE__, {:send, send_stacktrace_entry})
          send(__MODULE__, {:data, data})
        end
      end

      Process.register(self(), SendToInvalidResponseTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:send, send_stacktrace_entry}
      assert_received {:data, data}

      expected_message =
        """
        ** (RuntimeError) expected valid callback response, got: :invalid

        Expected one of:

          - {:reply, data :: iodata, state}
          - {:ok, state}
        """

      assert_test_failure_io io, expected_message
      assert_stacktrace stacktrace, [^send_stacktrace_entry]
      assert data == expected_message
    end

    test "when `:to` function returns `{:reply, data, state}` with invalid data" do
      defmodule SendToReplyResponseInvalidDataTest do
        use ExUnit.Case

        test "fails" do
          :ok = LogHandler.setup()
          _instance = TestServer.UDP.start!(log: false)
          peer = TestServer.UDP.peer()
          :ok = TestServer.UDP.handle(peer, to: fn _data, state -> {:ok, state} end)
          {:ok, socket} = UDPClient.open()
          :ok = UDPClient.send(socket, TestServer.UDP.address(), "connect")

          {:ok, send_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.UDP.send(peer, to: fn state -> {:reply, :not_iodata, state} end)
            end

          assert {:ok, data} = UDPClient.receive_data(socket)

          # Wait for log to print
          assert_receive {:log, _msg}

          send(__MODULE__, {:send, send_stacktrace_entry})
          send(__MODULE__, {:data, data})
        end
      end

      Process.register(self(), SendToReplyResponseInvalidDataTest)

      assert {{io, stacktrace}, log} = with_log(fn -> assert_test_run_failure() end)
      assert_received {:send, send_stacktrace_entry}
      assert_received {:data, data}

      expected_message = "** (RuntimeError) expected to send UDP data, got an error: :einval"

      assert_test_failure_io io, expected_message
      assert_stacktrace stacktrace, [^send_stacktrace_entry]
      assert log =~ "Bad value on output port 'udp_inet'"
      assert data == expected_message
    end

    test "when `:to` function returns `{:reply, data, state}`" do
      peer = TestServer.UDP.peer()
      :ok = TestServer.UDP.handle(peer, to: fn _data, state -> {:ok, state} end)
      {:ok, socket} = UDPClient.open()
      :ok = UDPClient.send(socket, TestServer.UDP.address(), "connect")

      TestServer.UDP.send(peer, to: fn state -> {:reply, ["PO", [?N], "G"], state} end)

      assert UDPClient.receive_data(socket) == {:ok, "PONG"}
    end

    test "when `:to` function returns `{:ok, state}`" do
      peer = TestServer.UDP.peer()
      :ok = TestServer.UDP.handle(peer, to: fn _data, state -> {:ok, state} end)
      {:ok, socket} = UDPClient.open()
      :ok = UDPClient.send(socket, TestServer.UDP.address(), "connect")

      TestServer.UDP.send(peer, to: fn state -> {:ok, Map.put(state, :a, 1)} end)
      TestServer.UDP.send(peer, to: fn state -> {:reply, inspect(state), state} end)

      assert UDPClient.receive_data(socket) == {:ok, inspect(%{a: 1})}
    end
  end

  defp wait_until(fun) do
    case fun.() do
      true ->
        :ok

      false ->
        :timer.sleep(1)
        wait_until(fun)
    end
  end

  def tls_options, do: tls_options(TestServer.UDP.cacerts())

  def tls_options(cacerts) do
    {host, _port} = TestServer.UDP.address()

    [
      protocol: :dtls,
      verify: :verify_peer,
      cacerts: cacerts,
      server_name_indication: String.to_charlist(host),
      log_level: :warning
    ]
  end

  defmodule UDPClient do
    def open(ipfamily \\ :inet) do
      :gen_udp.open(0, [ipfamily, :binary, active: false])
    end

    def send(socket, {host, port}, data) do
      :gen_udp.send(socket, String.to_charlist(host), port, data)
    end

    def receive_data(socket), do: receive_data(socket, :normal)

    def receive_data(socket, timeout) when is_integer(timeout),
      do: receive_data(socket, :normal, timeout)

    def receive_data(socket, type) when is_atom(type), do: receive_data(socket, type, 1_000)

    def receive_data(socket, type, timeout) do
      case :gen_udp.recv(socket, 0, timeout) do
        {:ok, {_address, _port, data}} when type == :normal -> {:ok, data}
        {:ok, data} when type == :raw -> {:ok, data}
        {:error, reason} -> {:error, reason}
      end
    end
  end

  defmodule DTLSClient do
    def connect({host, port}, options \\ [], timeout \\ 1_000) do
      :ssl.connect(
        String.to_charlist(host),
        port,
        [protocol: :dtls, mode: :binary, active: false] ++ options,
        timeout
      )
    end

    def send(socket, data) do
      :ssl.send(socket, data)
    end

    def receive_data(socket, timeout \\ 1_000) do
      :ssl.recv(socket, 0, timeout)
    end

    def close(socket) do
      :ssl.close(socket)
    end
  end

  defmodule LogHandler do
    @behaviour :logger_handler

    def setup do
      logger_id = __MODULE__
      formatter = Logger.default_formatter()
      :ok = :logger.add_handler(logger_id, __MODULE__, %{test_pid: self(), formatter: formatter})

      ExUnit.Callbacks.on_exit(fn ->
        :ok = :logger.remove_handler(logger_id)
      end)
    end

    @impl true
    def adding_handler(config), do: {:ok, config}

    @impl true
    def removing_handler(_config), do: :ok

    @impl true
    def changing_config(_set_or_update, _old, new), do: {:ok, new}

    @impl true
    def log(event, %{test_pid: test_pid, formatter: {mod, config}}) do
      message = mod.format(event, config)

      send(test_pid, {:log, to_string(message)})

      :ok
    end
  end
end
