defmodule TestServer.TCPTest do
  use ExUnit.Case
  doctest TestServer.TCP

  import TestServer.TestHelper
  import ExUnit.CaptureLog

  alias __MODULE__.{LogHandler, TCPClient, TLSClient, TLSTransport}

  describe "start/1" do
    test "with invalid options" do
      assert_raise_at_call ArgumentError,
                           ~r/unknown keys \[:invalid\] in \[invalid: :option\]/ do
        TestServer.TCP.start(invalid: :option)
      end
    end

    test "with invalid `:transport` option" do
      assert_raise_at_call ArgumentError,
                           "expected :transport to be :tcp, :tls, or a non-empty list of those values, got: :invalid" do
        TestServer.TCP.start(transport: :invalid)
      end

      assert_raise_at_call ArgumentError,
                           "expected :transport to be :tcp, :tls, or a non-empty list of those values, got: []" do
        TestServer.TCP.start(transport: [])
      end

      assert_raise_at_call ArgumentError,
                           "expected :transport to be :tcp, :tls, or a non-empty list of those values, got: [:tcp, :udp]" do
        TestServer.TCP.start(transport: [:tcp, :udp])
      end
    end

    test "with invalid `:port` option" do
      assert_raise_at_call ArgumentError,
                           "expected :port to be an integer from 0 to 65535, got: :invalid" do
        TestServer.TCP.start(port: :invalid)
      end
    end

    test "with invalid `:ip` option" do
      assert_raise_at_call ArgumentError,
                           "expected :ip to be an IP tuple, :any, or :loopback, got: :invalid" do
        TestServer.TCP.start(ip: :invalid)
      end
    end

    test "with invalid `:ipfamily` option" do
      assert_raise_at_call ArgumentError,
                           "expected :ipfamily to be one of :inet or :inet6, got: :invalid" do
        TestServer.TCP.start(ipfamily: :invalid)
      end
    end

    test "with start error" do
      instance = TestServer.TCP.start!()
      {_, port} = TestServer.TCP.address(instance)

      assert TestServer.TCP.start(port: port) == {:error, :eaddrinuse}
    end

    test "when multiple instances are running" do
      {:ok, instance_1} = TestServer.TCP.start()
      {:ok, instance_2} = TestServer.TCP.start()

      refute instance_1 == instance_2

      {_, port_1} = TestServer.TCP.address(instance_1)
      {_, port_2} = TestServer.TCP.address(instance_2)

      refute port_1 == port_2
    end

    test "with `transport: :tls` option" do
      instance = TestServer.TCP.start!(transport: :tls)
      valid_cacerts = TestServer.TCP.cacerts()
      %{cacerts: invalid_cacerts} = X509.Test.Suite.new()
      options = TestServer.TCP.Instance.options(instance)

      assert Keyword.has_key?(options, :cacerts)

      assert {:error, {:tls_alert, _}} =
               TLSClient.connect(
                 TestServer.TCP.address(),
                 tls_options(invalid_cacerts)
               )

      TestServer.TCP.handle()

      assert {:ok, socket} =
               TLSClient.connect(
                 TestServer.TCP.address(),
                 tls_options(valid_cacerts)
               )

      assert TLSClient.send(socket, "ping") == :ok
      assert TLSClient.receive_data(socket) == {:ok, "ping"}
    end

    test "with `transport: :tls` option with `:tls` option with custom TLS key" do
      options = TestServer.put_tls_options([])
      tls = Keyword.fetch!(options, :tls)
      cacerts = Keyword.fetch!(options, :cacerts)
      tls = Keyword.put(tls, :alpn_preferred_protocols, ["test"])
      instance = TestServer.TCP.start!(transport: :tls, tls: tls)
      options = TestServer.TCP.Instance.options(instance)

      refute Keyword.has_key?(options, :cacerts)

      TestServer.TCP.handle()

      tls_options = Keyword.put(tls_options(cacerts), :alpn_advertised_protocols, ["test"])

      assert {:ok, socket} = TLSClient.connect(TestServer.TCP.address(), tls_options)
      assert :ssl.negotiated_protocol(socket) == {:ok, "test"}
      assert TLSClient.send(socket, "ping") == :ok
      assert TLSClient.receive_data(socket) == {:ok, "ping"}
    end

    test "with `transport: :tls` option with `:tls` option with handshake extensions" do
      TestServer.TCP.start!(transport: :tls, tls: [handshake: :hello])
      TestServer.TCP.handle()

      assert {:ok, socket} = TLSClient.connect(TestServer.TCP.address(), tls_options())
      assert TLSClient.send(socket, "ping") == :ok
      assert TLSClient.receive_data(socket) == {:ok, "ping"}
    end

    test "with `:ip` option" do
      instance = TestServer.TCP.start!(ip: {0, 0, 0, 0})
      options = TestServer.TCP.Instance.options(instance)
      listener_socket = Keyword.fetch!(options, :listener)
      _connection = TestServer.TCP.connection(instance)

      assert {:ok, {{0, 0, 0, 0}, _port}} = :inet.sockname(listener_socket)
      assert {:ok, socket} = TCPClient.connect(TestServer.TCP.address())
      assert {:ok, {{127, 0, 0, 1}, _port}} = :inet.peername(socket)

      :ok = TestServer.TCP.handle()

      assert TCPClient.send(socket, "ping") == :ok
      assert TCPClient.receive_data(socket) == {:ok, "ping"}
    end

    test "with `ipfamily: :inet6` option" do
      instance = TestServer.TCP.start!(ipfamily: :inet6)
      options = TestServer.TCP.Instance.options(instance)
      listener_socket = Keyword.fetch!(options, :listener)
      _connection = TestServer.TCP.connection(instance)

      assert {:ok, {{0, 0, 0, 0, 0, 0, 0, 1}, _port}} = :inet.sockname(listener_socket)
      assert {:ok, socket} = TCPClient.connect(TestServer.TCP.address(), [:inet6])
      assert {:ok, {{0, 0, 0, 0, 0, 0, 0, 1}, _port}} = :inet.peername(socket)

      :ok = TestServer.TCP.handle()

      assert TCPClient.send(socket, "ping") == :ok
      assert TCPClient.receive_data(socket) == {:ok, "ping"}
    end

    test "with `:listen` option" do
      instance = TestServer.TCP.start!(listen: [:inet6, ip: {0, 0, 0, 0, 0, 0, 0, 0}])
      options = TestServer.TCP.Instance.options(instance)
      listener_socket = Keyword.fetch!(options, :listener)

      assert {:ok, {{0, 0, 0, 0, 0, 0, 0, 0}, _port}} = :inet.sockname(listener_socket)
    end

    test "when test ends" do
      defmodule StartEndTest do
        use ExUnit.Case

        test "succeeds" do
          instance = TestServer.TCP.start!()
          {TestServer.TCP, instance_pid} = instance
          options = TestServer.TCP.Instance.options(instance)
          acceptor_pid = Keyword.fetch!(options, :acceptor)
          listener_socket = Keyword.fetch!(options, :listener)

          assert {:ok, {ip, port}} = :inet.sockname(listener_socket)
          assert {:error, :eaddrinuse} = :gen_tcp.listen(port, ip: ip)

          send(__MODULE__, {:server, instance_pid, acceptor_pid, listener_socket})
        end
      end

      Process.register(self(), StartEndTest)

      assert_test_run_success()
      assert_received {:server, instance_pid, acceptor_pid, listener_socket}
      refute Process.alive?(instance_pid)
      refute Process.alive?(acceptor_pid)
      assert {:error, _reason} = :inet.sockname(listener_socket)
    end

    test "when instance exits" do
      defmodule StartInstanceCrashTest do
        use ExUnit.Case

        test "fails" do
          {instance, start_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.TCP.start!()
            end

          {TestServer.TCP, instance_pid} = instance
          options = TestServer.TCP.Instance.options(instance)
          acceptor_pid = Keyword.fetch!(options, :acceptor)
          monitor = Process.monitor(acceptor_pid)

          assert Process.exit(instance_pid, :shutdown)
          assert_receive {:DOWN, ^monitor, :process, ^acceptor_pid, _reason}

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
                          {TestServer.TCP, :start, 1, _},
                          {TestServer.TCP, :start!, 1, _},
                          ^start_stacktrace_entry
                        ]
    end

    test "when acceptor process exits" do
      defmodule StartAcceptorProcessCrashTest do
        use ExUnit.Case

        test "fails" do
          {instance, start_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.TCP.start!()
            end

          {TestServer.TCP, instance_pid} = instance
          monitor = Process.monitor(instance_pid)
          options = TestServer.TCP.Instance.options(instance)
          acceptor_pid = Keyword.fetch!(options, :acceptor)

          assert Process.exit(acceptor_pid, :kill)
          assert_receive {:DOWN, ^monitor, :process, ^instance_pid, reason}

          send(__MODULE__, {:instance, instance})
          send(__MODULE__, {:start, start_stacktrace_entry})
          send(__MODULE__, {:reason, reason})
        end
      end

      Process.register(self(), StartAcceptorProcessCrashTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:instance, instance}
      assert_received {:start, start_stacktrace_entry}
      assert_received {:reason, reason}

      assert_test_failure_io io,
                             """
                             ** (RuntimeError) expected #{TestServer.format_instance(instance)} to be running, but it exited

                             shutdown: :killed
                             """

      assert_stacktrace stacktrace,
                        [
                          {TestServer.TCP, :start, 1, _},
                          {TestServer.TCP, :start!, 1, _},
                          ^start_stacktrace_entry
                        ]

      assert reason == {:shutdown, :killed}
    end

    test "when socket process exits" do
      defmodule StartSocketProcessCrashTest do
        use ExUnit.Case

        test "fails" do
          {instance, start_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.TCP.start!()
            end

          {TestServer.TCP, instance_pid} = instance
          monitor = Process.monitor(instance_pid)
          connection = TestServer.TCP.connection()
          {:ok, socket} = TCPClient.connect(TestServer.TCP.address())
          :ok = TestServer.TCP.send(connection)
          {:ok, "ping"} = TCPClient.receive_data(socket)
          [%{owner: owner_pid}] = TestServer.TCP.Instance.connections(instance)

          assert Process.exit(owner_pid, :kill)
          assert_receive {:DOWN, ^monitor, :process, ^instance_pid, _reason}

          send(__MODULE__, {:instance, instance})
          send(__MODULE__, {:start, start_stacktrace_entry})
        end
      end

      Process.register(self(), StartSocketProcessCrashTest)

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
                          {TestServer.TCP, :start, 1, _},
                          {TestServer.TCP, :start!, 1, _},
                          ^start_stacktrace_entry
                        ]
    end

    @accept_tls [cb_info: {TLSTransport, :tcp, :tcp_closed, :tcp_error, :tcp_passive}]

    test "with `transport: :tls` option when transport accept returns an error" do
      defmodule StartTransportAcceptErrorTest do
        use ExUnit.Case

        @accept_tls unquote(Macro.escape(@accept_tls))

        test "fails" do
          true = Process.register(self(), TLSTransport)

          {instance, start_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.TCP.start!(transport: :tls, tls: @accept_tls)
            end

          {TestServer.TCP, instance_pid} = instance
          monitor_instance = Process.monitor(instance_pid)
          options = TestServer.TCP.Instance.options(instance)
          acceptor_pid = Keyword.fetch!(options, :acceptor)
          monitor_acceptor = Process.monitor(acceptor_pid)
          listener_socket = Keyword.fetch!(options, :listener)

          assert send(acceptor_pid, :before_accept)
          assert_receive {:paused, ^acceptor_pid}

          {{acceptor_reason, instance_reason}, log} =
            with_log(fn ->
              assert :ssl.close(listener_socket) == :ok
              assert Process.alive?(instance_pid)
              assert unquote(__MODULE__).wait_till_ssl_socket_down(listener_socket) == :ok
              assert send(acceptor_pid, :continue)

              assert_receive {:DOWN, ^monitor_acceptor, :process, ^acceptor_pid, acceptor_reason}
              assert_receive {:DOWN, ^monitor_instance, :process, ^instance_pid, instance_reason}

              {acceptor_reason, instance_reason}
            end)

          send(__MODULE__, {:instance, instance})
          send(__MODULE__, {:start, start_stacktrace_entry})
          send(__MODULE__, {:reason, {:acceptor, acceptor_reason}})
          send(__MODULE__, {:reason, {:instance, instance_reason}})
          send(__MODULE__, {:log, log})
        end
      end

      Process.register(self(), StartTransportAcceptErrorTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:instance, instance}
      assert_received {:start, start_stacktrace_entry}
      assert_received {:reason, {:acceptor, acceptor_reason}}
      assert_received {:reason, {:instance, instance_reason}}
      assert_received {:log, log}
      assert {exception, error_stacktrace} = acceptor_reason
      assert %RuntimeError{} = exception
      assert [{TestServer.TCP.Server, :accept_loop, 2, _} | _] = error_stacktrace
      assert Exception.message(exception) == "expected listener to accept socket, got: :einval"
      assert instance_reason == {:shutdown, acceptor_reason}

      expected_error_message =
        """
        ** (RuntimeError) expected #{TestServer.format_instance(instance)} to be running, but it exited

        ** (RuntimeError) #{Exception.message(exception)}
        """

      expected_trace = "TestServer.TCP.Server.accept_loop/2"

      expected_message =
        ~r/\A#{Regex.escape(expected_error_message)}.*#{Regex.escape(expected_trace)}/s

      expected_log = "** (RuntimeError) #{Exception.message(exception)}"

      assert_test_failure_io io, expected_message

      assert_stacktrace stacktrace,
                        [
                          {TestServer.TCP, :start, 1, _},
                          {TestServer.TCP, :start!, 1, _},
                          ^start_stacktrace_entry
                        ]

      assert log =~ expected_log
    end

    test "with `transport: :tls` option when transport accept returns an error after the instance exits" do
      defmodule StartTransportAcceptErrorInstanceDeadTest do
        use ExUnit.Case

        @accept_tls unquote(Macro.escape(@accept_tls))

        test "fails" do
          true = Process.register(self(), TLSTransport)

          {instance, start_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.TCP.start!(transport: :tls, tls: @accept_tls)
            end

          {TestServer.TCP, instance_pid} = instance
          monitor_instance = Process.monitor(instance_pid)
          options = TestServer.TCP.Instance.options(instance)
          acceptor_pid = Keyword.fetch!(options, :acceptor)
          monitor_acceptor = Process.monitor(acceptor_pid)
          listener_socket = Keyword.fetch!(options, :listener)

          assert send(acceptor_pid, :before_accept)
          assert_receive {:paused, ^acceptor_pid}
          assert Process.exit(instance_pid, :shutdown)
          assert_receive {:DOWN, ^monitor_instance, :process, ^instance_pid, _reason}
          assert unquote(__MODULE__).wait_till_ssl_socket_down(listener_socket) == :ok
          assert send(acceptor_pid, :continue)
          assert_receive {:result, result}
          assert_receive {:DOWN, ^monitor_acceptor, :process, ^acceptor_pid, reason}

          send(__MODULE__, {:instance, instance})
          send(__MODULE__, {:start, start_stacktrace_entry})
          send(__MODULE__, {:result, result})
          send(__MODULE__, {:reason, reason})
        end
      end

      Process.register(self(), StartTransportAcceptErrorInstanceDeadTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:instance, instance}
      assert_received {:start, start_stacktrace_entry}
      assert_received {:result, result}
      assert_received {:reason, reason}

      assert_test_failure_io io,
                             """
                             ** (RuntimeError) expected #{TestServer.format_instance(instance)} to be running, but it exited

                             shutdown
                             """

      assert_stacktrace stacktrace,
                        [
                          {TestServer.TCP, :start, 1, _},
                          {TestServer.TCP, :start!, 1, _},
                          ^start_stacktrace_entry
                        ]

      assert result == {:error, :einval}
      assert reason == {:shutdown, :closed}
    end

    test "with `transport: :tls` option when transport accept exits" do
      defmodule StartTransportAcceptExitTest do
        use ExUnit.Case

        @accept_tls unquote(Macro.escape(@accept_tls))

        test "fails" do
          true = Process.register(self(), TLSTransport)

          {instance, start_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.TCP.start!(transport: :tls, tls: @accept_tls)
            end

          {TestServer.TCP, instance_pid} = instance
          monitor_instance = Process.monitor(instance_pid)
          options = TestServer.TCP.Instance.options(instance)
          acceptor_pid = Keyword.fetch!(options, :acceptor)
          monitor_acceptor = Process.monitor(acceptor_pid)
          listener_socket = Keyword.fetch!(options, :listener)

          assert {:ok, _socket} = TCPClient.connect(TestServer.TCP.address(instance))
          assert send(acceptor_pid, :after_accept)
          assert_receive {:paused, ^acceptor_pid}

          {{acceptor_reason, instance_reason}, log} =
            with_log(fn ->
              assert :ok = :ssl.close(listener_socket)
              assert Process.alive?(instance_pid)
              assert unquote(__MODULE__).wait_till_ssl_socket_down(listener_socket) == :ok
              assert send(acceptor_pid, :continue)
              assert_receive {:DOWN, ^monitor_acceptor, :process, ^acceptor_pid, acceptor_reason}
              assert_receive {:DOWN, ^monitor_instance, :process, ^instance_pid, instance_reason}

              {acceptor_reason, instance_reason}
            end)

          send(__MODULE__, {:instance, instance})
          send(__MODULE__, {:start, start_stacktrace_entry})
          send(__MODULE__, {:reason, {:acceptor, acceptor_reason}})
          send(__MODULE__, {:reason, {:instance, instance_reason}})
          send(__MODULE__, {:log, log})
        end
      end

      Process.register(self(), StartTransportAcceptExitTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:instance, instance}
      assert_received {:start, start_stacktrace_entry}
      assert_received {:reason, {:acceptor, acceptor_reason}}
      assert_received {:reason, {:instance, instance_reason}}
      assert_received {:log, log}
      assert {:noproc, {:gen_server, :call, [_tracker, _request, :infinity]}} = acceptor_reason
      assert instance_reason == {:shutdown, acceptor_reason}

      assert_test_failure_io io,
                             """
                             ** (RuntimeError) expected #{TestServer.format_instance(instance)} to be running, but it exited

                             shutdown: #{inspect(acceptor_reason)}
                             """

      assert_stacktrace stacktrace,
                        [
                          {TestServer.TCP, :start, 1, _},
                          {TestServer.TCP, :start!, 1, _},
                          ^start_stacktrace_entry
                        ]

      assert log =~ "** (stop) exited in: :gen_server.call"
    end

    test "with `transport: :tls` option when transport accept exits after the instance exits" do
      defmodule StartTransportAcceptExitInstanceDeadTest do
        use ExUnit.Case

        @accept_tls unquote(Macro.escape(@accept_tls))

        test "fails" do
          true = Process.register(self(), TLSTransport)

          {instance, start_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.TCP.start!(transport: :tls, tls: @accept_tls)
            end

          {TestServer.TCP, instance_pid} = instance
          monitor_instance = Process.monitor(instance_pid)
          options = TestServer.TCP.Instance.options(instance)
          acceptor_pid = Keyword.fetch!(options, :acceptor)
          monitor_acceptor = Process.monitor(acceptor_pid)
          listener_socket = Keyword.fetch!(options, :listener)

          assert {:ok, _socket} = TCPClient.connect(TestServer.TCP.address(instance))
          assert send(acceptor_pid, :after_accept)
          assert_receive {:paused, ^acceptor_pid}
          assert Process.exit(instance_pid, :shutdown)
          assert_receive {:DOWN, ^monitor_instance, :process, ^instance_pid, _reason}
          assert unquote(__MODULE__).wait_till_ssl_socket_down(listener_socket) == :ok
          assert send(acceptor_pid, :continue)
          assert_receive {:DOWN, ^monitor_acceptor, :process, ^acceptor_pid, reason}

          send(__MODULE__, {:instance, instance})
          send(__MODULE__, {:start, start_stacktrace_entry})
          send(__MODULE__, {:reason, reason})
        end
      end

      Process.register(self(), StartTransportAcceptExitInstanceDeadTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:instance, instance}
      assert_received {:start, start_stacktrace_entry}
      assert_received {:reason, reason}

      assert_test_failure_io io,
                             """
                             ** (RuntimeError) expected #{TestServer.format_instance(instance)} to be running, but it exited

                             shutdown
                             """

      assert_stacktrace stacktrace,
                        [
                          {TestServer.TCP, :start, 1, _},
                          {TestServer.TCP, :start!, 1, _},
                          ^start_stacktrace_entry
                        ]

      assert reason == {:shutdown, :closed}
    end
  end

  describe "start!/1" do
    test "returns instance" do
      assert {TestServer.TCP, instance_pid} = TestServer.TCP.start!()
      assert is_pid(instance_pid)
    end

    test "when start fails due to server option validation" do
      assert_raise_at_call ArgumentError do
        TestServer.TCP.start!(port: :invalid)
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
                             expected TestServer.TCP instance#{unquote(text)} to start

                             :badarg
                             """ do
          TestServer.TCP.start!(ip: unquote(Macro.escape(ip)), listen: [invalid: 1])
        end
      end

      test "when start fails with `ip: #{inspect(ip)}` and `:port`" do
        instance = TestServer.TCP.start!(ip: unquote(Macro.escape(ip)))
        port = instance |> TestServer.TCP.Instance.options() |> Keyword.fetch!(:port)

        assert_raise_at_call RuntimeError,
                             """
                             expected TestServer.TCP instance#{unquote(text_port)}#{port} to start

                             :eaddrinuse
                             """ do
          TestServer.TCP.start!(port: port, ip: unquote(Macro.escape(ip)))
        end
      end
    end
  end

  describe "stop/1" do
    test "when no instance running" do
      assert_raise_at_call RuntimeError,
                           "expected TestServer.TCP.Instance to be running" do
        TestServer.TCP.stop()
      end
    end

    test "with stopped instance" do
      instance = TestServer.TCP.start!()

      {:ok, stop_stacktrace_entry} =
        with_call_stacktrace_entry do
          TestServer.TCP.stop()
        end

      assert_raise_at_call RuntimeError,
                           """
                           expected #{TestServer.format_instance(instance)} to be running, but it was stopped

                           Stopped at #{format_stacktrace_entry(stop_stacktrace_entry)}
                           """ do
        TestServer.TCP.stop(instance)
      end
    end

    test "when multiple instances are running" do
      {{:ok, instance_1}, start_stacktrace_entry_1} =
        with_call_stacktrace_entry do
          TestServer.TCP.start()
        end

      {{:ok, instance_2}, start_stacktrace_entry_2} =
        with_call_stacktrace_entry do
          TestServer.TCP.start()
        end

      assert_raise_at_call RuntimeError,
                           """
                           expected exactly one instance to be running, got 2

                           Pass the instance to #{format_mfa(TestServer.TCP, :stop, 1)} when running multiple instances.

                           The following instances are currently running:

                             #1: #{TestServer.format_instance(instance_1)}
                                 started at #{format_stacktrace_entry(start_stacktrace_entry_1)}

                             #2: #{TestServer.format_instance(instance_2)}
                                 started at #{format_stacktrace_entry(start_stacktrace_entry_2)}
                           """ do
        TestServer.TCP.stop()
      end

      assert TestServer.TCP.stop(instance_1) == :ok
      assert TestServer.TCP.stop() == :ok
    end

    test "when started with `transport: :tcp` option" do
      instance = TestServer.TCP.start!(transport: :tcp)
      {TestServer.TCP, instance_pid} = instance
      connection = TestServer.TCP.connection()
      address = TestServer.TCP.address()
      {:ok, socket} = TCPClient.connect(address)
      :ok = TestServer.TCP.send(connection)
      {:ok, "ping"} = TCPClient.receive_data(socket)
      [%{owner: owner_pid}] = TestServer.TCP.Instance.connections(instance)
      monitor = Process.monitor(owner_pid)
      {:monitored_by, monitorers} = Process.info(owner_pid, :monitored_by)
      true = self() in monitorers
      options = TestServer.TCP.Instance.options(instance)
      acceptor_pid = Keyword.fetch!(options, :acceptor)

      assert TestServer.TCP.stop() == :ok

      assert_receive {:DOWN, ^monitor, :process, ^owner_pid, {:shutdown, :closed}}
      refute Process.alive?(instance_pid)
      refute Process.alive?(acceptor_pid)
      assert {:error, reason} = TCPClient.connect(address)
      assert reason in [:econnrefused, :econnreset]
      assert {:error, :closed} = TCPClient.receive_data(socket, 0)
    end

    test "when started with `transport: :tls` option" do
      instance = TestServer.TCP.start!(transport: :tls)
      {TestServer.TCP, instance_pid} = instance
      connection = TestServer.TCP.connection()
      address = TestServer.TCP.address()
      tls_options = tls_options()
      {:ok, socket} = TLSClient.connect(address, tls_options)
      :ok = TestServer.TCP.send(connection)
      {:ok, "ping"} = TLSClient.receive_data(socket)
      [%{owner: owner_pid}] = TestServer.TCP.Instance.connections(instance)
      owner_monitor = Process.monitor(owner_pid)
      {:monitored_by, monitorers} = Process.info(owner_pid, :monitored_by)
      true = self() in monitorers
      options = TestServer.TCP.Instance.options(instance)
      acceptor_pid = Keyword.fetch!(options, :acceptor)
      acceptor_monitor = Process.monitor(acceptor_pid)

      assert TestServer.TCP.stop() == :ok

      assert_receive {:DOWN, ^owner_monitor, :process, ^owner_pid, {:shutdown, :closed}}
      assert_receive {:DOWN, ^acceptor_monitor, :process, ^acceptor_pid, {:shutdown, :closed}}
      refute Process.alive?(instance_pid)
      assert {:error, reason} = TLSClient.connect(address, tls_options)
      assert reason in [:econnrefused, :econnreset]
      assert {:error, :closed} = TLSClient.receive_data(socket)
    end
  end

  describe "address/2" do
    test "when no instance running" do
      assert_raise_at_call RuntimeError,
                           "expected TestServer.TCP.Instance to be running" do
        TestServer.TCP.address()
      end
    end

    test "with stopped instance" do
      instance = TestServer.TCP.start!()

      {:ok, stop_stacktrace_entry} =
        with_call_stacktrace_entry do
          TestServer.TCP.stop()
        end

      assert_raise_at_call RuntimeError,
                           """
                           expected #{TestServer.format_instance(instance)} to be running, but it was stopped

                           Stopped at #{format_stacktrace_entry(stop_stacktrace_entry)}
                           """ do
        TestServer.TCP.address(instance)
      end
    end

    test "when multiple instances are running" do
      {instance_1, start_stacktrace_entry_1} =
        with_call_stacktrace_entry do
          TestServer.TCP.start!()
        end

      {instance_2, start_stacktrace_entry_2} =
        with_call_stacktrace_entry do
          TestServer.TCP.start!()
        end

      assert_raise_at_call RuntimeError,
                           """
                           expected exactly one instance to be running, got 2

                           Pass the instance to #{format_mfa(TestServer.TCP, :address, 2)} when running multiple instances.

                           The following instances are currently running:

                             #1: #{TestServer.format_instance(instance_1)}
                                 started at #{format_stacktrace_entry(start_stacktrace_entry_1)}

                             #2: #{TestServer.format_instance(instance_2)}
                                 started at #{format_stacktrace_entry(start_stacktrace_entry_2)}
                           """ do
        TestServer.TCP.address()
      end

      refute TestServer.TCP.address(instance_1) == TestServer.TCP.address(instance_2)
    end

    test "with invalid options" do
      TestServer.TCP.start!()

      assert_raise_at_call ArgumentError,
                           ~r/unknown keys \[:ip\] in \[ip: \{127, 0, 0, 2\}\]/ do
        TestServer.TCP.address(ip: {127, 0, 0, 2})
      end
    end

    test "with invalid `:host` option" do
      TestServer.TCP.start!()

      assert_raise_at_call ArgumentError,
                           "expected :host to be a binary, got: :invalid" do
        TestServer.TCP.address(host: :invalid)
      end
    end

    test "returns" do
      instance = TestServer.TCP.start!()
      port = instance |> TestServer.TCP.Instance.options() |> Keyword.fetch!(:port)

      assert TestServer.TCP.address() == {"localhost", port}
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
        instance = TestServer.TCP.start!(options)
        :ok = TestServer.TCP.handle()
        ip = instance |> TestServer.TCP.Instance.options() |> Keyword.fetch!(:ip)

        address = TestServer.TCP.address(host: "example.test")

        assert ip == unquote(Macro.escape(bind_ip))
        assert {host, port} = address
        assert host == "example.test"
        assert host = to_charlist(host)
        assert :inet.getaddr(host, unquote(ipfamily)) == {:ok, unquote(Macro.escape(host_ip))}
        assert {:ok, socket} = TCPClient.connect(address, [unquote(ipfamily)])
        assert TCPClient.send(socket, "ping") == :ok
        assert TCPClient.receive_data(socket) == {:ok, "ping"}
        assert {:ok, peer_address} = :inet.peername(socket)
        assert peer_address == {unquote(Macro.escape(host_ip)), port}
      end
    end
  end

  describe "cacerts/1" do
    test "when no instance running" do
      assert_raise_at_call RuntimeError,
                           "expected TestServer.TCP.Instance to be running" do
        TestServer.TCP.cacerts()
      end
    end

    test "with stopped instance" do
      instance = TestServer.TCP.start!()

      {:ok, stop_stacktrace_entry} =
        with_call_stacktrace_entry do
          TestServer.TCP.stop()
        end

      assert_raise_at_call RuntimeError,
                           """
                           expected #{TestServer.format_instance(instance)} to be running, but it was stopped

                           Stopped at #{format_stacktrace_entry(stop_stacktrace_entry)}
                           """ do
        TestServer.TCP.cacerts(instance)
      end
    end

    test "when not started with `transport: :tls` option" do
      instance = TestServer.TCP.start!()

      assert_raise_at_call RuntimeError,
                           "expected #{TestServer.format_instance(instance)} to be running with [transport: :tls] or [transport: [:tcp, :tls]] option" do
        TestServer.TCP.cacerts()
      end
    end

    test "when started with `transport: :tls` option with `:tls` option with custom TLS key" do
      tls_options =
        [] |> TestServer.put_tls_options(key_type: {:ec, :secp256r1}) |> Keyword.fetch!(:tls)

      instance = TestServer.TCP.start!(transport: :tls, tls: tls_options)

      assert_raise_at_call RuntimeError,
                           "expected #{TestServer.format_instance(instance)} to have generated CA certificates, but it was started with custom TLS key in `:tls` option" do
        TestServer.TCP.cacerts()
      end
    end
  end

  describe "connection/2" do
    test "with stopped instance" do
      instance = TestServer.TCP.start!()

      {:ok, stop_stacktrace_entry} =
        with_call_stacktrace_entry do
          TestServer.TCP.stop()
        end

      assert_raise_at_call RuntimeError,
                           """
                           expected #{TestServer.format_instance(instance)} to be running, but it was stopped

                           Stopped at #{format_stacktrace_entry(stop_stacktrace_entry)}
                           """ do
        TestServer.TCP.connection(instance)
      end
    end

    test "when multiple instances are running" do
      {{:ok, instance_1}, start_stacktrace_entry_1} =
        with_call_stacktrace_entry do
          TestServer.TCP.start()
        end

      {{:ok, instance_2}, start_stacktrace_entry_2} =
        with_call_stacktrace_entry do
          TestServer.TCP.start()
        end

      assert_raise_at_call RuntimeError,
                           """
                           expected exactly one instance to be running, got 2

                           Pass the instance to #{format_mfa(TestServer.TCP, :connection, 1)} when running multiple instances.

                           The following instances are currently running:

                             #1: #{TestServer.format_instance(instance_1)}
                                 started at #{format_stacktrace_entry(start_stacktrace_entry_1)}

                             #2: #{TestServer.format_instance(instance_2)}
                                 started at #{format_stacktrace_entry(start_stacktrace_entry_2)}
                           """ do
        TestServer.TCP.connection()
      end

      assert TestServer.TCP.connection(instance_1)

      :ok = TestServer.TCP.stop(instance_1)
    end

    test "when no socket received" do
      defmodule ConnectionNoSocketReceivedTest do
        use ExUnit.Case

        test "fails" do
          {_connection, connection_stacktrace_entry_1} =
            with_call_stacktrace_entry do
              TestServer.TCP.connection()
            end

          {_connection, connection_stacktrace_entry_2} =
            with_call_stacktrace_entry do
              TestServer.TCP.connection()
            end

          send(__MODULE__, {:connection, connection_stacktrace_entry_1})
          send(__MODULE__, {:connection, connection_stacktrace_entry_2})
        end
      end

      Process.register(self(), ConnectionNoSocketReceivedTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:connection, connection_stacktrace_entry_1}
      assert_received {:connection, connection_stacktrace_entry_2}

      assert_test_failure_io io,
                             """
                             ** (RuntimeError) expected all connections to be used before the test ended

                               #1: #{format_stacktrace_entry(connection_stacktrace_entry_1)}
                               #2: #{format_stacktrace_entry(connection_stacktrace_entry_2)}
                             """

      assert_stacktrace stacktrace,
                        [
                          {TestServer.TCP, :start, 1, _},
                          {TestServer.TCP, :start!, 1, _},
                          {TestServer.TCP, :connection, 0, _},
                          ^connection_stacktrace_entry_1
                        ]
    end

    test "when receiving an unexpected socket" do
      defmodule ConnectionUnexpectedSocketReceivedTest do
        use ExUnit.Case

        test "fails" do
          {_instance, start_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.TCP.start!(log: false)
            end

          assert {:ok, socket} = TCPClient.connect(TestServer.TCP.address())
          assert {:ok, data} = TCPClient.receive_data(socket)

          send(__MODULE__, {:start, start_stacktrace_entry})
          send(__MODULE__, {:data, data})
        end
      end

      Process.register(self(), ConnectionUnexpectedSocketReceivedTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:start, start_stacktrace_entry}
      assert_received {:data, data}

      expected_message =
        """
        ** (RuntimeError) expected an available connection

        The socket was closed because there are no available connections.
        """

      assert_test_failure_io io, expected_message

      assert_stacktrace stacktrace,
                        [
                          {TestServer.TCP, :start, 1, _},
                          {TestServer.TCP, :start!, 1, _},
                          ^start_stacktrace_entry
                        ]

      assert data == expected_message
    end

    test "when receiving an unexpected socket after all connections are used" do
      defmodule ConnectionUnexpectedSocketReceivedAfterUsedTest do
        use ExUnit.Case

        test "fails" do
          {_instance, start_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.TCP.start!(log: false)
            end

          {_connection, connection_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.TCP.connection()
            end

          assert {:ok, _socket_1} = TCPClient.connect(TestServer.TCP.address())
          assert {:ok, socket_2} = TCPClient.connect(TestServer.TCP.address())
          assert {:ok, data} = TCPClient.receive_data(socket_2)

          send(__MODULE__, {:start, start_stacktrace_entry})
          send(__MODULE__, {:connection, connection_stacktrace_entry})
          send(__MODULE__, {:data, data})
        end
      end

      Process.register(self(), ConnectionUnexpectedSocketReceivedAfterUsedTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:start, start_stacktrace_entry}
      assert_received {:connection, connection_stacktrace_entry}
      assert_received {:data, data}

      expected_message =
        """
        ** (RuntimeError) expected an available connection

        The socket was closed because there are no available connections. The following connections were registered:

          #1: #{format_stacktrace_entry(connection_stacktrace_entry)}
        """

      assert_test_failure_io io, expected_message

      assert_stacktrace stacktrace,
                        [
                          {TestServer.TCP, :start, 1, _},
                          {TestServer.TCP, :start!, 1, _},
                          ^start_stacktrace_entry
                        ]

      assert data == expected_message
    end

    test "with multiple connections" do
      connection_1 = TestServer.TCP.connection()
      connection_2 = TestServer.TCP.connection()

      TestServer.TCP.handle(connection_1,
        to: fn _data, state -> {:reply, "connection 1", state} end
      )

      TestServer.TCP.handle(connection_2,
        to: fn _data, state -> {:reply, "connection 2", state} end
      )

      assert {:ok, socket_1} = TCPClient.connect(TestServer.TCP.address())
      assert {:ok, socket_2} = TCPClient.connect(TestServer.TCP.address())
      assert TCPClient.send(socket_2, "ping") == :ok
      assert TCPClient.send(socket_1, "ping") == :ok
      assert TCPClient.receive_data(socket_1) == {:ok, "connection 1"}
      assert TCPClient.receive_data(socket_2) == {:ok, "connection 2"}
    end
  end

  describe "handle/2" do
    test "with stopped instance" do
      instance = TestServer.TCP.start!()
      connection = TestServer.TCP.connection()

      {:ok, stop_stacktrace_entry} =
        with_call_stacktrace_entry do
          TestServer.TCP.stop()
        end

      assert_raise_at_call RuntimeError,
                           """
                           expected #{TestServer.format_instance(instance)} to be running, but it was stopped

                           Stopped at #{format_stacktrace_entry(stop_stacktrace_entry)}
                           """ do
        TestServer.TCP.handle(connection)
      end
    end

    test "when multiple instances are running" do
      {instance_1, start_stacktrace_entry_1} =
        with_call_stacktrace_entry do
          TestServer.TCP.start!()
        end

      {instance_2, start_stacktrace_entry_2} =
        with_call_stacktrace_entry do
          TestServer.TCP.start!()
        end

      assert_raise_at_call RuntimeError,
                           """
                           expected exactly one instance to be running, got 2

                           Pass the instance to #{format_mfa(TestServer.TCP, :handle, 2)} when running multiple instances.

                           The following instances are currently running:

                             #1: #{TestServer.format_instance(instance_1)}
                                 started at #{format_stacktrace_entry(start_stacktrace_entry_1)}

                             #2: #{TestServer.format_instance(instance_2)}
                                 started at #{format_stacktrace_entry(start_stacktrace_entry_2)}
                           """ do
        TestServer.TCP.handle()
      end
    end

    test "with multiple connections" do
      {_connection_1, connection_stacktrace_entry_1} =
        with_call_stacktrace_entry do
          TestServer.TCP.connection()
        end

      {_connection_2, connection_stacktrace_entry_2} =
        with_call_stacktrace_entry do
          TestServer.TCP.connection()
        end

      assert_raise_at_call RuntimeError,
                           """
                           expected exactly one connection to be registered, got 2

                           Pass the connection to TestServer.TCP.handle/2 when registering multiple connections.

                           The following connections are registered:

                             #1: #{format_stacktrace_entry(connection_stacktrace_entry_1)}
                             #2: #{format_stacktrace_entry(connection_stacktrace_entry_2)}
                           """ do
        TestServer.TCP.handle()
      end

      TestServer.TCP.stop()
    end

    test "when connection doesn't exist" do
      instance = TestServer.TCP.start!()
      connection_ref = make_ref()
      connection = {instance, connection_ref}

      assert_raise_at_call RuntimeError,
                           "expected #{TestServer.format_instance(instance)} to have a connection registered under #{inspect(connection_ref)}" do
        TestServer.TCP.handle(connection)
      end
    end

    test "with invalid options" do
      connection = TestServer.TCP.connection()

      assert_raise_at_call ArgumentError,
                           ~r/unknown keys \[:invalid\] in \[invalid: :option\]/ do
        TestServer.TCP.handle(connection, invalid: :option)
      end

      assert_raise_at_call ArgumentError,
                           "expected :match to be a 2-arity function, got: :invalid" do
        TestServer.TCP.handle(connection, match: :invalid)
      end

      match_fn = fn _state -> true end

      assert_raise_at_call ArgumentError,
                           "expected :match to be a 2-arity function, got: #{inspect(match_fn)}" do
        TestServer.TCP.handle(connection, match: match_fn)
      end

      assert_raise_at_call ArgumentError,
                           "expected :to to be a 2-arity function, got: :invalid" do
        TestServer.TCP.handle(connection, to: :invalid)
      end

      to_fn = fn state -> {:ok, state} end

      assert_raise_at_call ArgumentError,
                           "expected :to to be a 2-arity function, got: #{inspect(to_fn)}" do
        TestServer.TCP.handle(connection, to: to_fn)
      end

      TestServer.TCP.stop()
    end

    test "when no data received" do
      defmodule HandleNoDataReceivedTest do
        use ExUnit.Case

        test "fails" do
          {:ok, handle_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.TCP.handle()
            end

          assert {:ok, _socket} = TCPClient.connect(TestServer.TCP.address())

          send(__MODULE__, {:handle, handle_stacktrace_entry})
        end
      end

      Process.register(self(), HandleNoDataReceivedTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:handle, handle_stacktrace_entry}

      assert_test_failure_io io,
                             """
                             ** (RuntimeError) expected to receive data before the test ended

                             The following handlers are active:

                               #1: #{format_stacktrace_entry(handle_stacktrace_entry)}
                             """

      assert_stacktrace stacktrace,
                        [
                          {TestServer.TCP, :start, 1, _},
                          {TestServer.TCP, :start!, 1, _},
                          {TestServer.TCP, :connection, 0, _},
                          {TestServer.TCP, :handle, 1, _},
                          ^handle_stacktrace_entry
                        ]
    end

    test "when receiving unexpected data" do
      defmodule HandleUnexpectedDataReceivedTest do
        use ExUnit.Case

        test "fails" do
          TestServer.TCP.start!(log: false)

          {_connection, connection_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.TCP.connection()
            end

          # Other connection's handlers should not show up in the error
          :ok = TestServer.TCP.handle(TestServer.TCP.connection())

          assert {:ok, socket} = TCPClient.connect(TestServer.TCP.address())
          assert TCPClient.send(socket, "ping") == :ok
          assert {:ok, data} = TCPClient.receive_data(socket)

          send(__MODULE__, {:connection, connection_stacktrace_entry})
          send(__MODULE__, {:data, data})
        end
      end

      Process.register(self(), HandleUnexpectedDataReceivedTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:connection, connection_stacktrace_entry}
      assert_received {:data, data}

      expected_message =
        """
        ** (RuntimeError) expected a handler to match data "ping"

        There are no active handlers.
        """

      assert_test_failure_io io, expected_message
      assert_stacktrace stacktrace, [^connection_stacktrace_entry]
      assert data == expected_message
    end

    test "when receiving unexpected data before all handlers are processed" do
      defmodule HandleUnexpectedDataReceivedBeforeProcessedTest do
        use ExUnit.Case

        test "fails" do
          TestServer.TCP.start!(log: false)

          {:ok, handle_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.TCP.handle(match: fn _data, _state -> false end)
            end

          assert {:ok, socket} = TCPClient.connect(TestServer.TCP.address())
          assert TCPClient.send(socket, "ping") == :ok
          assert {:ok, data} = TCPClient.receive_data(socket)

          send(__MODULE__, {:handle, handle_stacktrace_entry})
          send(__MODULE__, {:data, data})
        end
      end

      Process.register(self(), HandleUnexpectedDataReceivedBeforeProcessedTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:handle, handle_stacktrace_entry}
      assert_received {:data, data}

      expected_message =
        """
        ** (RuntimeError) expected a handler to match data "ping"

        The following handlers are active:

          #1: #{format_stacktrace_entry(handle_stacktrace_entry)}
        """

      assert_test_failure_io io, expected_message
      assert_stacktrace stacktrace, [^handle_stacktrace_entry]
      assert data == expected_message
    end

    test "when receiving unexpected data after all handlers are processed" do
      defmodule HandleUnexpectedDataReceivedAfterProcessedTest do
        use ExUnit.Case

        test "fails" do
          TestServer.TCP.start!(log: false)

          {:ok, handle_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.TCP.handle()
            end

          assert {:ok, socket} = TCPClient.connect(TestServer.TCP.address())
          assert TCPClient.send(socket, "first") == :ok
          assert TCPClient.receive_data(socket) == {:ok, "first"}
          assert TCPClient.send(socket, "second") == :ok
          assert {:ok, data} = TCPClient.receive_data(socket)

          send(__MODULE__, {:handle, handle_stacktrace_entry})
          send(__MODULE__, {:data, data})
        end
      end

      Process.register(self(), HandleUnexpectedDataReceivedAfterProcessedTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:handle, handle_stacktrace_entry}
      assert_received {:data, data}

      expected_message =
        """
        ** (RuntimeError) expected a handler to match data "second"

        The following handlers have been processed:

          #1: #{format_stacktrace_entry(handle_stacktrace_entry)}
        """

      assert_test_failure_io io, expected_message
      assert_stacktrace stacktrace, [^handle_stacktrace_entry]
      assert data == expected_message
    end

    test "with no existing connection" do
      TestServer.TCP.handle()

      assert {:ok, socket} = TCPClient.connect(TestServer.TCP.address())
      assert TCPClient.send(socket, "ping") == :ok
      assert TCPClient.receive_data(socket) == {:ok, "ping"}
    end

    test "with existing connection" do
      TestServer.TCP.connection()
      TestServer.TCP.handle()

      assert {:ok, socket} = TCPClient.connect(TestServer.TCP.address())
      assert TCPClient.send(socket, "ping") == :ok
      assert TCPClient.receive_data(socket) == {:ok, "ping"}
    end

    # It's not possible to test actual TCP errors in a controlled manner so we
    # simulate it by sending a :tcp_error message to the owner process
    test "when receiving :tcp_error" do
      defmodule HandleTCPErrorTest do
        use ExUnit.Case

        test "fails" do
          instance = TestServer.TCP.start!(log: false)

          {connection, connection_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.TCP.connection()
            end

          assert {:ok, socket} = TCPClient.connect(TestServer.TCP.address())
          assert TestServer.TCP.send(connection) == :ok
          assert TCPClient.receive_data(socket) == {:ok, "ping"}

          assert [%{owner: owner_pid, socket: {:tcp, raw_socket}}] =
                   TestServer.TCP.Instance.connections(instance)

          send(owner_pid, {:tcp_error, raw_socket, :error})

          assert {:ok, data} = TCPClient.receive_data(socket)

          send(__MODULE__, {:connection, connection_stacktrace_entry})
          send(__MODULE__, {:data, data})
        end
      end

      Process.register(self(), HandleTCPErrorTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:connection, connection_stacktrace_entry}
      assert_received {:data, data}

      expected_message = "** (RuntimeError) expected TCP data, got TCP error: :error"

      assert_test_failure_io io, expected_message
      assert_stacktrace stacktrace, [^connection_stacktrace_entry]
      assert data == expected_message
    end

    # It's not possible to test actual SSL errors in a controlled manner so we
    # simulate it by sending a :ssl_error message to the owner process
    test "when receiving :ssl_error" do
      defmodule HandleSSLErrorTest do
        use ExUnit.Case

        test "fails" do
          instance = TestServer.TCP.start!(transport: :tls, log: false)

          {connection, connection_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.TCP.connection()
            end

          assert {:ok, socket} =
                   TLSClient.connect(TestServer.TCP.address(), unquote(__MODULE__).tls_options())

          assert TestServer.TCP.send(connection) == :ok
          assert TLSClient.receive_data(socket) == {:ok, "ping"}

          assert [%{owner: owner_pid, socket: {:tls, raw_socket}}] =
                   TestServer.TCP.Instance.connections(instance)

          send(owner_pid, {:ssl_error, raw_socket, :test})

          assert {:ok, data} = TLSClient.receive_data(socket)

          send(__MODULE__, {:connection, connection_stacktrace_entry})
          send(__MODULE__, {:data, data})
        end
      end

      Process.register(self(), HandleSSLErrorTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:connection, connection_stacktrace_entry}
      assert_received {:data, data}

      expected_message = "** (RuntimeError) expected TCP data, got SSL error: :test"

      assert_test_failure_io io, expected_message
      assert_stacktrace stacktrace, [^connection_stacktrace_entry]
      assert data == expected_message
    end

    test "when `:match` function raises exception" do
      defmodule HandleMatchFunctionRaiseTest do
        use ExUnit.Case

        test "fails" do
          TestServer.TCP.start!(log: false)

          {match, match_stacktrace_entry} =
            with_call_stacktrace_entry do
              fn _data, _state -> raise "boom" end
            end

          TestServer.TCP.handle(match: match)

          assert {:ok, socket} = TCPClient.connect(TestServer.TCP.address())
          assert TCPClient.send(socket, "ping") == :ok
          assert {:ok, data} = TCPClient.receive_data(socket)
          assert TCPClient.receive_data(socket) == {:error, :closed}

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
      TestServer.TCP.handle(
        match: fn data, _state -> data == "first" end,
        to: fn _data, state -> {:reply, "pong", state} end
      )

      TestServer.TCP.handle(to: fn _data, state -> {:reply, "second", state} end)

      assert {:ok, socket} = TCPClient.connect(TestServer.TCP.address())
      assert TCPClient.send(socket, "second") == :ok
      assert TCPClient.receive_data(socket) == {:ok, "second"}
      assert TCPClient.send(socket, "first") == :ok
      assert TCPClient.receive_data(socket) == {:ok, "pong"}
    end

    test "when `:to` function raises exception" do
      defmodule HandleToFunctionRaiseTest do
        use ExUnit.Case

        test "fails" do
          TestServer.TCP.start!(log: false)

          {to, to_stacktrace_entry} =
            with_call_stacktrace_entry do
              fn _data, _state -> raise "boom" end
            end

          TestServer.TCP.handle(to: to)

          assert {:ok, socket} = TCPClient.connect(TestServer.TCP.address())
          assert TCPClient.send(socket, "ping") == :ok
          assert {:ok, data} = TCPClient.receive_data(socket)
          assert TCPClient.receive_data(socket) == {:error, :closed}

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
      assert Enum.any?(stacktrace, &match?({TestServer.TCP.Instance, :try_run_handler, 4, _}, &1))
      assert data == expected_message
    end

    test "when `:to` function returns an invalid response" do
      defmodule HandleToInvalidResponseTest do
        use ExUnit.Case

        test "fails" do
          TestServer.TCP.start!(log: false)

          {:ok, handle_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.TCP.handle(to: fn _data, _state -> :invalid end)
            end

          assert {:ok, socket} = TCPClient.connect(TestServer.TCP.address())
          assert TCPClient.send(socket, "ping") == :ok
          assert {:ok, data} = TCPClient.receive_data(socket)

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
          - {:reply, {data :: iodata, options}, state}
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
          _instance = TestServer.TCP.start!(log: false)

          {:ok, handle_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.TCP.handle(to: fn _data, state -> {:reply, :not_iodata, state} end)
            end

          assert {:ok, socket} = TCPClient.connect(TestServer.TCP.address())
          assert TCPClient.send(socket, "ping") == :ok
          assert {:ok, data} = TCPClient.receive_data(socket)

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

      expected_message = "** (RuntimeError) expected to send TCP data, got an error: :einval"

      assert_test_failure_io io, expected_message
      assert_stacktrace stacktrace, [^handle_stacktrace_entry]
      assert log =~ "Bad value on output port 'tcp_inet'"
      assert data == expected_message
    end

    test "with `:to` function returning `{:reply, data, state}`" do
      TestServer.TCP.start!()
      TestServer.TCP.handle(to: fn _data, state -> {:reply, ["PO", [?N], "G"], state} end)

      assert {:ok, socket} = TCPClient.connect(TestServer.TCP.address())
      assert TCPClient.send(socket, "ping") == :ok
      assert TCPClient.receive_data(socket) == {:ok, "PONG"}
    end

    test "when `:to` function returns `{:reply, {data, options}, state}` with invalid reply options" do
      defmodule HandleToReplyResponseInvalidReplyOptionsTest do
        use ExUnit.Case

        test "fails" do
          TestServer.TCP.start!(log: false)

          {_, handle_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.TCP.handle(
                to: fn _data, state -> {:reply, {"pong", :invalid}, state} end
              )
            end

          assert {:ok, socket} = TCPClient.connect(TestServer.TCP.address())
          assert TCPClient.send(socket, "ping") == :ok
          assert {:ok, data} = TCPClient.receive_data(socket)
          assert TCPClient.receive_data(socket) == {:error, :closed}

          send(__MODULE__, {:handle, handle_stacktrace_entry})
          send(__MODULE__, {:data, data})
        end
      end

      Process.register(self(), HandleToReplyResponseInvalidReplyOptionsTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:handle, handle_stacktrace_entry}
      assert_received {:data, data}

      expected_message =
        """
        ** (RuntimeError) expected valid options in callback response, got: :invalid

        Valid options: [:upgrade]
        """

      assert_test_failure_io io, expected_message
      assert_stacktrace stacktrace, [^handle_stacktrace_entry]
      assert data == expected_message
    end

    test "when `:to` function returns `{:reply, {data, options}, state}` with invalid reply option keys" do
      defmodule HandleToReplyResponseInvalidReplyOptionKeysTest do
        use ExUnit.Case

        test "fails" do
          TestServer.TCP.start!(log: false)

          {_, handle_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.TCP.handle(
                to: fn _data, state -> {:reply, {"pong", invalid: true}, state} end
              )
            end

          assert {:ok, socket} = TCPClient.connect(TestServer.TCP.address())
          assert TCPClient.send(socket, "ping") == :ok
          assert {:ok, data} = TCPClient.receive_data(socket)
          assert TCPClient.receive_data(socket) == {:error, :closed}

          send(__MODULE__, {:handle, handle_stacktrace_entry})
          send(__MODULE__, {:data, data})
        end
      end

      Process.register(self(), HandleToReplyResponseInvalidReplyOptionKeysTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:handle, handle_stacktrace_entry}
      assert_received {:data, data}

      expected_message =
        """
        ** (RuntimeError) expected valid options in callback response, got: [invalid: true]

        Valid options: [:upgrade]
        """

      assert_test_failure_io io, expected_message
      assert_stacktrace stacktrace, [^handle_stacktrace_entry]
      assert data == expected_message
    end

    test "when `:to` function returns `{:reply, {data, options}, state}` with invalid upgrade options" do
      defmodule HandleToReplyResponseInvalidUpgradeOptionsTest do
        use ExUnit.Case

        test "fails" do
          TestServer.TCP.start!(log: false)

          {_, handle_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.TCP.handle(
                to: fn _data, state -> {:reply, {"pong", upgrade: :udp}, state} end
              )
            end

          assert {:ok, socket} = TCPClient.connect(TestServer.TCP.address())
          assert TCPClient.send(socket, "ping") == :ok
          assert {:ok, data} = TCPClient.receive_data(socket)
          assert TCPClient.receive_data(socket) == {:error, :closed}

          send(__MODULE__, {:handle, handle_stacktrace_entry})
          send(__MODULE__, {:data, data})
        end
      end

      Process.register(self(), HandleToReplyResponseInvalidUpgradeOptionsTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:handle, handle_stacktrace_entry}
      assert_received {:data, data}

      expected_message =
        "** (RuntimeError) expected TCP to TLS transport upgrade, got: TCP to UDP"

      assert_test_failure_io io, expected_message
      assert_stacktrace stacktrace, [^handle_stacktrace_entry]
      assert data == expected_message
    end

    test "when `:to` function returns `{:reply, {data, options}, state}` with reply option `upgrade: :tls` when no TLS transport" do
      defmodule HandleToReplyResponseNoTLSTest do
        use ExUnit.Case

        test "fails" do
          TestServer.TCP.start!(log: false, transport: :tcp)

          {_, handle_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.TCP.handle(
                to: fn _data, state -> {:reply, {"upgrade", upgrade: :tls}, state} end
              )
            end

          assert {:ok, socket} = TCPClient.connect(TestServer.TCP.address())
          assert TCPClient.send(socket, "upgrade") == :ok
          assert {:ok, data} = TCPClient.receive_data(socket)
          assert TCPClient.receive_data(socket) == {:error, :closed}

          send(__MODULE__, {:handle, handle_stacktrace_entry})
          send(__MODULE__, {:data, data})
        end
      end

      Process.register(self(), HandleToReplyResponseNoTLSTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:handle, handle_stacktrace_entry}
      assert_received {:data, data}

      expected_message =
        "** (RuntimeError) expected [transport: [:tcp, :tls]] in options to allow for TLS upgrade, got: [transport: [:tcp]]"

      assert_test_failure_io io, expected_message
      assert_stacktrace stacktrace, [^handle_stacktrace_entry]
      assert data == expected_message
    end

    test "when `:to` function returns `{:reply, {data, options}, state}` with reply option `upgrade: :tls` when invalid transport switch" do
      defmodule HandleToReplyResponseInvalidTransportSwitchTest do
        use ExUnit.Case

        test "fails" do
          TestServer.TCP.start!(transport: :tls, log: false)

          {_, handle_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.TCP.handle(
                to: fn _data, state -> {:reply, {"upgrade", upgrade: :tls}, state} end
              )
            end

          assert {:ok, socket} =
                   TLSClient.connect(TestServer.TCP.address(), unquote(__MODULE__).tls_options())

          assert TLSClient.send(socket, "upgrade") == :ok
          assert {:ok, data} = TLSClient.receive_data(socket)
          assert {:error, :closed} = TLSClient.receive_data(socket)

          send(__MODULE__, {:handle, handle_stacktrace_entry})
          send(__MODULE__, {:data, data})
        end
      end

      Process.register(self(), HandleToReplyResponseInvalidTransportSwitchTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:handle, handle_stacktrace_entry}
      assert_received {:data, data}

      expected_message =
        "** (RuntimeError) expected TCP to TLS transport upgrade, got: TLS to TLS"

      assert_test_failure_io io, expected_message
      assert_stacktrace stacktrace, [^handle_stacktrace_entry]
      assert data == expected_message
    end

    test "when `:to` function returns `{:reply, {data, options}, state}` with reply option `upgrade: :tls` when client disconnects during handshake" do
      defmodule HandleToReplyResponseHandshakeFailsTest do
        use ExUnit.Case

        test "fails" do
          instance = TestServer.TCP.start!(transport: [:tcp, :tls], log: false)

          {_, handle_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.TCP.handle(
                to: fn _data, state -> {:reply, {"upgrade", upgrade: :tls}, state} end
              )
            end

          assert {:ok, socket} = TCPClient.connect(TestServer.TCP.address())
          assert TCPClient.send(socket, "upgrade") == :ok
          assert TCPClient.receive_data(socket) == {:ok, "upgrade"}
          assert [%{owner: owner_pid}] = TestServer.TCP.Instance.connections(instance)
          assert monitor = Process.monitor(owner_pid)
          assert TCPClient.close(socket) == :ok
          assert_receive {:DOWN, ^monitor, :process, ^owner_pid, _reason}

          send(__MODULE__, {:handle, handle_stacktrace_entry})
        end
      end

      Process.register(self(), HandleToReplyResponseHandshakeFailsTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:handle, handle_stacktrace_entry}

      assert_test_failure_io io,
                             "** (RuntimeError) expected to upgrade TCP transport, got an error: :closed"

      assert_stacktrace stacktrace, [^handle_stacktrace_entry]
    end

    test "when `:to` function returns `{:reply, {data, options}, state}` with reply option `upgrade: :tls`" do
      # The transport is in reverse to ensure that order doesn't matter
      TestServer.TCP.start!(transport: [:tls, :tcp])

      TestServer.TCP.handle(
        to: fn "upgrade", state -> {:reply, {"upgrade", upgrade: :tls}, state} end
      )

      TestServer.TCP.handle()

      assert {:ok, socket} = TCPClient.connect(TestServer.TCP.address())
      assert TCPClient.send(socket, "upgrade") == :ok
      assert TCPClient.receive_data(socket) == {:ok, "upgrade"}
      assert {:ok, socket} = TLSClient.upgrade(socket, tls_options())
      assert TLSClient.send(socket, "ping") == :ok
      assert TLSClient.receive_data(socket) == {:ok, "ping"}
    end

    test "when `:to` function returns `{:reply, {data, options}, state}` with reply option `upgrade: :tls` with TLS handshake extensions" do
      TestServer.TCP.start!(transport: [:tcp, :tls], tls: [handshake: :hello])

      TestServer.TCP.handle(
        to: fn "upgrade", state -> {:reply, {"upgrade", upgrade: :tls}, state} end
      )

      TestServer.TCP.handle()

      assert {:ok, socket} = TCPClient.connect(TestServer.TCP.address())
      assert TCPClient.send(socket, "upgrade") == :ok
      assert TCPClient.receive_data(socket) == {:ok, "upgrade"}
      assert {:ok, socket} = TLSClient.upgrade(socket, tls_options())
      assert TLSClient.send(socket, "ping") == :ok
      assert TLSClient.receive_data(socket) == {:ok, "ping"}
    end

    test "with `:to` function returning `{:ok, state}`" do
      TestServer.TCP.start!(listen: [packet: :line])
      TestServer.TCP.handle(to: fn _data, state -> {:ok, Map.put(state, :a, 1)} end)
      TestServer.TCP.handle(to: fn _data, state -> {:reply, inspect(state), state} end)

      assert {:ok, socket} = TCPClient.connect(TestServer.TCP.address())
      assert TCPClient.send(socket, "ping\r\n") == :ok
      assert TCPClient.send(socket, "ping\r\n") == :ok
      assert TCPClient.receive_data(socket) == {:ok, inspect(%{a: 1})}
    end
  end

  describe "send/2" do
    test "with stopped instance" do
      connection = TestServer.TCP.connection()
      {instance, _connection_ref} = connection

      {:ok, stop_stacktrace_entry} =
        with_call_stacktrace_entry do
          TestServer.TCP.stop()
        end

      assert_raise_at_call RuntimeError,
                           """
                           expected #{TestServer.format_instance(instance)} to be running, but it was stopped

                           Stopped at #{format_stacktrace_entry(stop_stacktrace_entry)}
                           """ do
        TestServer.TCP.send(connection)
      end
    end

    test "with invalid options" do
      connection = TestServer.TCP.connection()

      assert_raise_at_call ArgumentError,
                           ~r/unknown keys \[:invalid\] in \[invalid: :option\]/ do
        TestServer.TCP.send(connection, invalid: :option)
      end

      assert_raise_at_call ArgumentError,
                           "expected :to to be a 1-arity function, got: :invalid" do
        TestServer.TCP.send(connection, to: :invalid)
      end

      assert_raise_at_call ArgumentError,
                           ~r/expected :to to be a 1-arity function, got: #Function/ do
        TestServer.TCP.send(connection, to: fn _options, state -> {:ok, state} end)
      end

      assert_raise_at_call ArgumentError,
                           "expected :timeout to be a positive integer, got: :invalid" do
        TestServer.TCP.send(connection, timeout: :invalid)
      end

      assert_raise_at_call ArgumentError,
                           "expected :timeout to be a positive integer, got: 0" do
        TestServer.TCP.send(connection, timeout: 0)
      end

      assert_raise_at_call ArgumentError,
                           "expected :timeout to be a positive integer, got: -1" do
        TestServer.TCP.send(connection, timeout: -1)
      end

      TestServer.TCP.stop()
    end

    test "when connection doesn't exist" do
      instance = TestServer.TCP.start!()
      connection_ref = make_ref()
      connection = {instance, connection_ref}

      assert_raise_at_call RuntimeError,
                           "expected #{TestServer.format_instance(instance)} to have a connection registered under #{inspect(connection_ref)}" do
        TestServer.TCP.send(connection)
      end
    end

    test "when client has not connected" do
      connection = TestServer.TCP.connection()
      {instance, _connection_ref} = connection

      assert_raise_at_call RuntimeError,
                           "cannot send to connection on #{TestServer.format_instance(instance)} because no client has connected to it" do
        TestServer.TCP.send(connection, timeout: 1)
      end

      TestServer.TCP.stop()
    end

    test "when client has disconnected" do
      instance = TestServer.TCP.start!()
      connection = TestServer.TCP.connection()
      :ok = TestServer.TCP.handle()

      assert {:ok, socket} = TCPClient.connect(TestServer.TCP.address())
      assert TCPClient.send(socket, "ping") == :ok
      assert TCPClient.receive_data(socket) == {:ok, "ping"}
      assert [%{owner: owner_pid}] = TestServer.TCP.Instance.connections(instance)
      assert monitor = Process.monitor(owner_pid)
      assert TCPClient.close(socket) == :ok
      assert_receive {:DOWN, ^monitor, :process, ^owner_pid, _reason}

      assert_raise_at_call RuntimeError,
                           "cannot send to connection on #{TestServer.format_instance(instance)} because the client has disconnected" do
        TestServer.TCP.send(connection)
      end
    end

    test "when started with `transport: :tls` when client has disconnected" do
      instance = TestServer.TCP.start!(transport: :tls)
      connection = TestServer.TCP.connection()
      :ok = TestServer.TCP.handle()

      assert {:ok, socket} = TLSClient.connect(TestServer.TCP.address(), tls_options())
      assert TLSClient.send(socket, "ping") == :ok
      assert TLSClient.receive_data(socket) == {:ok, "ping"}
      assert [%{owner: owner_pid}] = TestServer.TCP.Instance.connections(instance)
      assert monitor = Process.monitor(owner_pid)
      assert TLSClient.close(socket) == :ok
      assert_receive {:DOWN, ^monitor, :process, ^owner_pid, _reason}

      assert_raise_at_call RuntimeError,
                           "cannot send to connection on #{TestServer.format_instance(instance)} because the client has disconnected" do
        TestServer.TCP.send(connection)
      end
    end

    test "when connection is not yet accepted" do
      instance = TestServer.TCP.start!()
      connection = TestServer.TCP.connection(instance)

      send_task =
        Task.async(fn ->
          TestServer.TCP.send(connection, to: fn state -> {:reply, "pong", state} end)
        end)

      wait_until(fn ->
        [%{subscribers: subscribers}] = TestServer.TCP.Instance.connections(instance)

        length(subscribers) == 1
      end)

      refute Task.yield(send_task, 0)
      assert {:ok, socket} = TCPClient.connect(TestServer.TCP.address())
      assert Task.await(send_task) == :ok
      assert TCPClient.receive_data(socket, 0) == {:ok, "pong"}
    end

    test "when a send timeout has no pending caller" do
      instance = TestServer.TCP.start!()
      {TestServer.TCP, instance_pid} = instance
      connection = TestServer.TCP.connection(instance)
      {:ok, _socket} = TCPClient.connect(TestServer.TCP.address(instance))
      assert TestServer.TCP.send(connection, to: fn state -> {:ok, state} end) == :ok

      reply_tag = make_ref()
      from = {self(), reply_tag}
      send(instance_pid, {:timeout, from, {:send, 0}})

      assert [%{subscribers: []}] = TestServer.TCP.Instance.connections(instance)
      refute_received {^reply_tag, {:error, :enotconn}}
    end

    test "sends" do
      connection = TestServer.TCP.connection()
      {:ok, socket} = TCPClient.connect(TestServer.TCP.address())

      TestServer.TCP.send(connection)

      assert TCPClient.receive_data(socket) == {:ok, "ping"}
    end

    test "when `:to` function raises exception" do
      defmodule SendToFunctionRaiseTest do
        use ExUnit.Case

        test "fails" do
          _instance = TestServer.TCP.start!(log: false)
          connection = TestServer.TCP.connection()
          {:ok, socket} = TCPClient.connect(TestServer.TCP.address())

          {to, to_stacktrace_entry} =
            with_call_stacktrace_entry do
              fn _state -> raise "boom" end
            end

          TestServer.TCP.send(connection, to: to)

          assert {:ok, data} = TCPClient.receive_data(socket)
          assert TCPClient.receive_data(socket) == {:error, :closed}

          send(__MODULE__, {:to, to_stacktrace_entry})
          send(__MODULE__, {:data, data})
        end
      end

      Process.register(self(), SendToFunctionRaiseTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:data, data}
      assert_received {:to, to_stacktrace_entry}

      expected_message = "** (RuntimeError) boom"

      assert_test_failure_io io, expected_message
      assert_stacktrace stacktrace, [^to_stacktrace_entry | _full_stacktrace]
      assert data == expected_message
    end

    test "when `:to` function returns an invalid response" do
      defmodule SendToInvalidResponseTest do
        use ExUnit.Case

        test "fails" do
          _instance = TestServer.TCP.start!(log: false)
          connection = TestServer.TCP.connection()

          assert {:ok, socket} = TCPClient.connect(TestServer.TCP.address())

          {:ok, send_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.TCP.send(connection, to: fn _state -> :invalid end)
            end

          assert {:ok, data} = TCPClient.receive_data(socket)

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
          _instance = TestServer.TCP.start(log: false)
          connection = TestServer.TCP.connection()

          assert {:ok, socket} = TCPClient.connect(TestServer.TCP.address())

          {:ok, send_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.TCP.send(connection, to: fn state -> {:reply, :not_iodata, state} end)
            end

          assert {:ok, data} = TCPClient.receive_data(socket)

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

      expected_message = "** (RuntimeError) expected to send TCP data, got an error: :einval"

      assert_test_failure_io io, expected_message
      assert_stacktrace stacktrace, [^send_stacktrace_entry]
      assert log =~ "Bad value on output port 'tcp_inet'"
      assert data == expected_message
    end

    test "when `:to` function returns `{:reply, data, state}`" do
      connection = TestServer.TCP.connection()
      {:ok, socket} = TCPClient.connect(TestServer.TCP.address())

      TestServer.TCP.send(connection, to: fn state -> {:reply, ["PO", [?N], "G"], state} end)

      assert TCPClient.receive_data(socket) == {:ok, "PONG"}
    end

    test "when `:to` function returns `{:ok, state}`" do
      connection = TestServer.TCP.connection()
      {:ok, socket} = TCPClient.connect(TestServer.TCP.address())

      TestServer.TCP.send(connection, to: fn state -> {:ok, Map.put(state, :a, 1)} end)
      TestServer.TCP.send(connection, to: fn state -> {:reply, inspect(state), state} end)

      assert TCPClient.receive_data(socket) == {:ok, inspect(%{a: 1})}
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

  def tls_options, do: tls_options(TestServer.TCP.cacerts())

  def tls_options(cacerts) do
    {host, _port} = TestServer.TCP.address()

    [
      verify: :verify_peer,
      cacerts: cacerts,
      server_name_indication: String.to_charlist(host),
      log_level: :warning
    ]
  end

  def wait_till_ssl_socket_down(listener_socket) do
    wait_until(fn ->
      match?(
        {:error, {:options, {:socket_options, [:active], {:noproc, _}}}},
        :ssl.getopts(listener_socket, [:active])
      )
    end)
  end

  defmodule TCPClient do
    def connect({host, port}, options \\ []) do
      :gen_tcp.connect(String.to_charlist(host), port, [:binary, active: false] ++ options)
    end

    def send(socket, data) do
      :gen_tcp.send(socket, data)
    end

    def receive_data(socket, length \\ 0) do
      :gen_tcp.recv(socket, length)
    end

    def close(socket) do
      :gen_tcp.close(socket)
    end
  end

  defmodule TLSClient do
    def connect({host, port}, options) do
      :ssl.connect(String.to_charlist(host), port, [:binary, active: false] ++ options)
    end

    def send(socket, data) do
      :ssl.send(socket, data)
    end

    def receive_data(socket, length \\ 0) do
      :ssl.recv(socket, length)
    end

    def close(socket) do
      :ssl.close(socket)
    end

    def upgrade(tcp_socket, options) do
      :ssl.connect(tcp_socket, [:binary, active: false] ++ options)
    end
  end

  defmodule TLSTransport do
    defdelegate sockname(socket), to: :inet
    defdelegate close(socket), to: :gen_tcp

    def listen(port, options), do: :gen_tcp.listen(port, [{:inet_backend, :inet} | options])

    def accept(listener, timeout) do
      test_pid = Process.whereis(__MODULE__)
      monitor = Process.monitor(test_pid)

      receive do
        :before_accept ->
          {:ok, backend} = :inet_db.lookup_socket(listener)
          pause(test_pid, monitor)
          result = backend.accept(listener, timeout)
          send(test_pid, {:result, result})
          result

        :after_accept ->
          {:ok, socket} = :gen_tcp.accept(listener, timeout)
          pause(test_pid, monitor)
          {:ok, socket}

        {:DOWN, ^monitor, :process, ^test_pid, _reason} ->
          exit(:shutdown)
      end
    end

    defp pause(test_pid, monitor) do
      send(test_pid, {:paused, self()})

      receive do
        :continue -> :ok
        {:DOWN, ^monitor, :process, ^test_pid, _reason} -> exit(:shutdown)
      end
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
