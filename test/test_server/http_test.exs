defmodule TestServer.HTTPTest do
  use ExUnit.Case
  doctest TestServer.HTTP

  import TestServer.TestHelper
  import ExUnit.CaptureLog

  alias __MODULE__.{HTTPClient, WebSocketClient}

  describe "start/1" do
    test "with invalid options" do
      assert_raise_at_call ArgumentError,
                           ~r/unknown keys \[:invalid\] in \[invalid: :option\]/ do
        TestServer.HTTP.start(invalid: :option)
      end
    end

    test "with invalid `:scheme` option" do
      assert_raise_at_call ArgumentError,
                           "expected :scheme to be :http or :https, got: :invalid" do
        TestServer.HTTP.start(scheme: :invalid)
      end
    end

    test "with invalid `:port` option" do
      assert_raise_at_call ArgumentError,
                           "expected :port to be an integer from 0 to 65535, got: :invalid" do
        TestServer.HTTP.start(port: :invalid)
      end
    end

    test "with invalid `:ip` option" do
      assert_raise_at_call ArgumentError,
                           "expected :ip to be an IP tuple, :any, or :loopback, got: :invalid" do
        TestServer.HTTP.start(ip: :invalid)
      end
    end

    test "with invalid `:ipfamily` option" do
      assert_raise_at_call ArgumentError,
                           "expected :ipfamily to be one of :inet or :inet6, got: :invalid" do
        TestServer.HTTP.start(ipfamily: :invalid)
      end
    end

    test "with invalid `:http_server` option" do
      assert_raise_at_call ArgumentError,
                           "expected :http_server to be a {module, options} tuple, got: :invalid" do
        TestServer.HTTP.start(http_server: :invalid)
      end
    end

    test "with start error" do
      instance = TestServer.HTTP.start!()
      port = instance |> TestServer.HTTP.Instance.options() |> Keyword.fetch!(:port)

      {expected_reason, expected_log} =
        case Application.fetch_env!(:test_server, :http_server) do
          {TestServer.HTTP.Server.Bandit, []} ->
            {{:shutdown, {:failed_to_start_child, :listener, :eaddrinuse}}, "already in use"}

          {TestServer.HTTP.Server.Plug.Cowboy, []} ->
            {:eaddrinuse, "already in use"}

          {TestServer.HTTP.Server.Httpd, []} ->
            server = instance |> TestServer.HTTP.Instance.options() |> Keyword.fetch!(:server)

            {{:already_started, server}, nil}
        end

      log =
        capture_log(fn ->
          assert TestServer.HTTP.start(port: port) == {:error, expected_reason}
        end)

      case expected_log do
        nil -> assert log == ""
        expected_log -> assert log =~ expected_log
      end
    end

    test "when multiple instances are running" do
      {:ok, instance_1} = TestServer.HTTP.start()
      {:ok, instance_2} = TestServer.HTTP.start()

      refute instance_1 == instance_2

      options_1 = TestServer.HTTP.Instance.options(instance_1)
      options_2 = TestServer.HTTP.Instance.options(instance_2)

      refute options_1[:port] == options_2[:port]
    end

    test "with `scheme: :https` option" do
      instance = TestServer.HTTP.start!(scheme: :https)
      options = TestServer.HTTP.Instance.options(instance)

      assert Keyword.has_key?(options, :cacerts)

      valid_cacerts = TestServer.HTTP.cacerts()
      %{cacerts: invalid_cacerts} = X509.Test.Suite.new()

      assert {:error, {:failed_connect, _}} =
               HTTPClient.fetch(TestServer.HTTP.url(),
                 ssl: tls_options(invalid_cacerts)
               )

      TestServer.HTTP.handle()

      assert {:ok, _body} =
               HTTPClient.fetch(TestServer.HTTP.url(),
                 ssl: tls_options(valid_cacerts)
               )
    end

    test "with `scheme: :https` option with `:tls` option with custom TLS key" do
      options = TestServer.put_tls_options([])
      tls = Keyword.fetch!(options, :tls)
      cacerts = Keyword.fetch!(options, :cacerts)
      instance = TestServer.HTTP.start!(scheme: :https, tls: tls)
      options = TestServer.HTTP.Instance.options(instance)

      refute Keyword.has_key?(options, :cacerts)

      TestServer.HTTP.handle()

      assert {:ok, _body} =
               HTTPClient.fetch(TestServer.HTTP.url(), ssl: tls_options(cacerts))
    end

    test "with `:ip` option" do
      instance = TestServer.HTTP.start!(ip: {0, 0, 0, 0})
      ip = instance |> TestServer.HTTP.Instance.options() |> Keyword.fetch!(:ip)

      TestServer.HTTP.handle(
        to: fn conn ->
          assert %{address: address} = Plug.Conn.get_sock_data(conn)
          assert address == {127, 0, 0, 1}
          assert conn.remote_ip == {127, 0, 0, 1}

          Plug.Conn.resp(conn, 200, "OK")
        end
      )

      assert ip == {0, 0, 0, 0}
      assert HTTPClient.fetch(TestServer.HTTP.url()) == {:ok, "OK"}
    end

    test "with `ipfamily: :inet6` option" do
      instance = TestServer.HTTP.start!(ipfamily: :inet6)
      ip = instance |> TestServer.HTTP.Instance.options() |> Keyword.fetch!(:ip)

      TestServer.HTTP.handle(
        to: fn conn ->
          assert %{address: address} = Plug.Conn.get_sock_data(conn)
          assert address == {0, 0, 0, 0, 0, 0, 0, 1}
          assert conn.remote_ip == {0, 0, 0, 0, 0, 0, 0, 1}

          Plug.Conn.resp(conn, 200, "OK")
        end
      )

      assert ip == {0, 0, 0, 0, 0, 0, 0, 1}
      assert HTTPClient.fetch(TestServer.HTTP.url(), ipfamily: :inet6) == {:ok, "OK"}
    end

    test "with `:http_server` option" do
      http_server =
        case Application.get_env(:test_server, :http_server) do
          {TestServer.HTTP.Server.Bandit, []} ->
            {
              TestServer.HTTP.Server.Bandit,
              [
                thousand_island_options: [
                  transport_options: [:inet6, ip: {0, 0, 0, 0, 0, 0, 0, 0}]
                ]
              ]
            }

          {TestServer.HTTP.Server.Plug.Cowboy, []} ->
            {
              TestServer.HTTP.Server.Plug.Cowboy,
              [ip: {0, 0, 0, 0, 0, 0, 0, 0}, net: :inet6]
            }

          {TestServer.HTTP.Server.Httpd, []} ->
            {
              TestServer.HTTP.Server.Httpd,
              [bind_address: {0, 0, 0, 0, 0, 0, 0, 0}, ipfamily: :inet6]
            }
        end

      instance = TestServer.HTTP.start!(http_server: http_server)
      ip = instance |> TestServer.HTTP.Instance.options() |> Keyword.fetch!(:ip)

      TestServer.HTTP.handle(
        to: fn conn ->
          assert %{address: address} = Plug.Conn.get_sock_data(conn)
          assert address == {0, 0, 0, 0, 0, 0, 0, 1}
          assert conn.remote_ip == {0, 0, 0, 0, 0, 0, 0, 1}

          Plug.Conn.resp(conn, 200, "OK")
        end
      )

      assert ip == {0, 0, 0, 0, 0, 0, 0, 0}
      assert HTTPClient.fetch(TestServer.HTTP.url(), ipfamily: :inet6) == {:ok, "OK"}
    end

    test "when test ends" do
      defmodule StartEndTest do
        use ExUnit.Case

        test "succeeds" do
          instance = TestServer.HTTP.start!()
          {TestServer.HTTP, instance_pid} = instance
          options = TestServer.HTTP.Instance.options(instance)
          ip = Keyword.fetch!(options, :ip)
          port = Keyword.fetch!(options, :port)
          server_pid = Keyword.fetch!(options, :server)

          assert {:error, :eaddrinuse} = :gen_tcp.listen(port, ip: ip)

          send(__MODULE__, {:server, instance_pid, server_pid})
        end
      end

      Process.register(self(), StartEndTest)

      assert_test_run_success()
      assert_received {:server, instance_pid, server_pid}
      refute Process.alive?(instance_pid)
      refute Process.alive?(server_pid)
    end

    test "when instance exits" do
      defmodule StartInstanceCrashTest do
        use ExUnit.Case

        test "fails" do
          {instance, start_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.HTTP.start!()
            end

          {TestServer.HTTP, instance_pid} = instance
          options = TestServer.HTTP.Instance.options(instance)
          server_pid = Keyword.fetch!(options, :server)
          monitor = Process.monitor(server_pid)

          assert Process.exit(instance_pid, :shutdown)
          assert_receive {:DOWN, ^monitor, :process, ^server_pid, _reason}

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
                          {TestServer.HTTP, :start, 1, _},
                          {TestServer.HTTP, :start!, 1, _},
                          ^start_stacktrace_entry
                        ]
    end

    test "when server exits" do
      defmodule StartServerCrashTest do
        use ExUnit.Case

        test "fails" do
          {instance, start_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.HTTP.start!()
            end

          {TestServer.HTTP, instance_pid} = instance
          options = TestServer.HTTP.Instance.options(instance)
          server_pid = Keyword.fetch!(options, :server)

          monitors =
            options
            |> Keyword.fetch!(:http_server)
            |> case do
              {TestServer.HTTP.Server.Bandit, _} -> Supervisor.which_children(server_pid)
              {TestServer.HTTP.Server.Plug.Cowboy, _} -> Supervisor.which_children(server_pid)
              {TestServer.HTTP.Server.Httpd, _} -> []
            end
            |> Enum.map(fn {_id, pid, _type, _modules} -> pid end)
            |> Kernel.++([server_pid, instance_pid])
            |> Enum.map(fn pid -> {pid, Process.monitor(pid)} end)

          assert Process.exit(server_pid, :kill)

          Enum.each(monitors, fn {pid, monitor} ->
            assert_receive {:DOWN, ^monitor, :process, ^pid, _reason}, 1_000
          end)

          send(__MODULE__, {:instance, instance})
          send(__MODULE__, {:start, start_stacktrace_entry})
          send(__MODULE__, {:server, server_pid})
        end
      end

      Process.register(self(), StartServerCrashTest)

      assert {{io, stacktrace}, _log} =
               with_log(fn ->
                 failure = assert_test_run_failure()
                 assert_received {:server, server_pid}
                 assert_httpd_process_removed(server_pid)

                 failure
               end)

      assert_received {:instance, instance}
      assert_received {:start, start_stacktrace_entry}

      assert_test_failure_io io,
                             """
                             ** (RuntimeError) expected #{TestServer.format_instance(instance)} to be running, but it exited

                             shutdown: :killed
                             """

      assert_stacktrace stacktrace,
                        [
                          {TestServer.HTTP, :start, 1, _},
                          {TestServer.HTTP, :start!, 1, _},
                          ^start_stacktrace_entry
                        ]
    end
  end

  # Inets crash crashes the supervisor which can leak to other tests
  defp assert_httpd_process_removed(server_pid, attempts \\ 10)

  defp assert_httpd_process_removed(server_pid, 0) do
    flunk("expected httpd process #{inspect(server_pid)} to be removed")
  end

  defp assert_httpd_process_removed(server_pid, attempts) do
    :inets.services()
    |> case do
      {:error, :inets_not_started} ->
        {:ok, _started} = Application.ensure_all_started(:inets)

        []

      services ->
        services
    end
    |> Enum.filter(fn
      {:httpd, ^server_pid} -> true
      {:httpd, :restarting} -> true
      _ -> false
    end)
    |> Enum.map(fn {:httpd, pid} -> pid end)
    |> case do
      [] ->
        :ok

      _processes ->
        :timer.sleep(10)
        assert_httpd_process_removed(server_pid, attempts - 1)
    end
  end

  describe "start!/1" do
    test "returns instance" do
      assert {TestServer.HTTP, instance_pid} = TestServer.HTTP.start!()
      assert is_pid(instance_pid)
    end

    test "when start fails due to server option validation" do
      assert_raise_at_call ArgumentError do
        TestServer.HTTP.start!(port: :invalid)
      end
    end

    for {ip, text, text_port} <- [
          {:any, "", " on port "},
          {:loopback, " on localhost", " on localhost:"},
          {{127, 0, 0, 1}, " on 127.0.0.1", " on 127.0.0.1:"},
          {{0, 0, 0, 0, 0, 0, 0, 1}, " on [::1]", " on [::1]:"}
        ] do
      test "when start fails with `ip: #{inspect(ip)}`" do
        {http_server, []} = Application.fetch_env!(:test_server, :http_server)

        {invalid_options, expected_log} =
          case http_server do
            TestServer.HTTP.Server.Bandit ->
              {[invalid: 1], nil}

            TestServer.HTTP.Server.Plug.Cowboy ->
              {[invalid: 1], nil}

            TestServer.HTTP.Server.Httpd ->
              {[server_name: :invalid], "Failed initiating web server"}
          end

        http_server = {http_server, invalid_options}
        expected_io = "expected TestServer.HTTP instance#{unquote(text)} to start"

        log =
          capture_log(fn ->
            assert_raise_at_call RuntimeError,
                                 ~r/#{Regex.escape(expected_io)}/,
                                 stacktrace: [:call | _] do
              TestServer.HTTP.start!(ip: unquote(Macro.escape(ip)), http_server: http_server)
            end
          end)

        case expected_log do
          nil -> assert log == ""
          expected_log -> assert log =~ expected_log
        end
      end

      test "when start fails with `ip: #{inspect(ip)}` and `:port`" do
        instance = TestServer.HTTP.start!(ip: unquote(Macro.escape(ip)))
        port = instance |> TestServer.HTTP.Instance.options() |> Keyword.fetch!(:port)

        {expected_reason, expected_log} =
          case Application.fetch_env!(:test_server, :http_server) do
            {TestServer.HTTP.Server.Bandit, []} ->
              {"shutdown: failed to start child: :listener\n    ** (EXIT) :eaddrinuse",
               "already in use"}

            {TestServer.HTTP.Server.Plug.Cowboy, []} ->
              {":eaddrinuse", "already in use"}

            {TestServer.HTTP.Server.Httpd, []} ->
              server = instance |> TestServer.HTTP.Instance.options() |> Keyword.fetch!(:server)

              {"already started: #{inspect(server)}", nil}
          end

        log =
          capture_log(fn ->
            assert_raise_at_call RuntimeError,
                                 """
                                 expected TestServer.HTTP instance#{unquote(text_port)}#{port} to start

                                 #{expected_reason}
                                 """,
                                 stacktrace: [:call | _] do
              TestServer.HTTP.start!(ip: unquote(Macro.escape(ip)), port: port)
            end
          end)

        if expected_log, do: assert(log =~ expected_log)
      end
    end
  end

  describe "stop/1" do
    test "when no instance running" do
      assert_raise_at_call RuntimeError, "expected TestServer.HTTP.Instance to be running" do
        TestServer.HTTP.stop()
      end
    end

    test "with stopped instance" do
      instance = TestServer.HTTP.start!()

      {:ok, stop_stacktrace_entry} =
        with_call_stacktrace_entry do
          TestServer.HTTP.stop()
        end

      assert_raise_at_call RuntimeError,
                           """
                           expected #{TestServer.format_instance(instance)} to be running, but it was stopped

                           Stopped at #{format_stacktrace_entry(stop_stacktrace_entry)}
                           """ do
        TestServer.HTTP.stop(instance)
      end
    end

    test "when multiple instances are running" do
      {{:ok, instance_1}, start_stacktrace_entry_1} =
        with_call_stacktrace_entry do
          TestServer.HTTP.start()
        end

      {{:ok, instance_2}, start_stacktrace_entry_2} =
        with_call_stacktrace_entry do
          TestServer.HTTP.start()
        end

      assert_raise_at_call RuntimeError,
                           """
                           expected exactly one instance to be running, got 2

                           Pass the instance to #{format_mfa(TestServer.HTTP, :stop, 1)} when running multiple instances.

                           The following instances are currently running:

                             #1: #{TestServer.format_instance(instance_1)}
                                 started at #{format_stacktrace_entry(start_stacktrace_entry_1)}

                             #2: #{TestServer.format_instance(instance_2)}
                                 started at #{format_stacktrace_entry(start_stacktrace_entry_2)}
                           """ do
        TestServer.HTTP.stop()
      end

      assert TestServer.HTTP.stop(instance_1) == :ok
      assert TestServer.HTTP.stop() == :ok
    end

    test "stops" do
      {TestServer.HTTP, instance_pid} = TestServer.HTTP.start!()
      url = TestServer.HTTP.url()

      assert TestServer.HTTP.stop() == :ok
      refute Process.alive?(instance_pid)
      assert {:error, {:failed_connect, _}} = HTTPClient.fetch(url)
    end
  end

  describe "url/3" do
    test "when no instance running" do
      assert_raise_at_call RuntimeError, "expected TestServer.HTTP.Instance to be running" do
        TestServer.HTTP.url()
      end
    end

    test "with stopped instance" do
      instance = TestServer.HTTP.start!()

      {:ok, stop_stacktrace_entry} =
        with_call_stacktrace_entry do
          TestServer.HTTP.stop()
        end

      assert_raise_at_call RuntimeError,
                           """
                           expected #{TestServer.format_instance(instance)} to be running, but it was stopped

                           Stopped at #{format_stacktrace_entry(stop_stacktrace_entry)}
                           """ do
        TestServer.HTTP.url(instance)
      end
    end

    test "when multiple instances are running" do
      {instance_1, start_stacktrace_entry_1} =
        with_call_stacktrace_entry do
          TestServer.HTTP.start!()
        end

      {instance_2, start_stacktrace_entry_2} =
        with_call_stacktrace_entry do
          TestServer.HTTP.start!()
        end

      assert_raise_at_call RuntimeError,
                           """
                           expected exactly one instance to be running, got 2

                           Pass the instance to #{format_mfa(TestServer.HTTP, :url, 2)} when running multiple instances.

                           The following instances are currently running:

                             #1: #{TestServer.format_instance(instance_1)}
                                 started at #{format_stacktrace_entry(start_stacktrace_entry_1)}

                             #2: #{TestServer.format_instance(instance_2)}
                                 started at #{format_stacktrace_entry(start_stacktrace_entry_2)}
                           """ do
        TestServer.HTTP.url()
      end

      refute TestServer.HTTP.url(instance_1) == TestServer.HTTP.url(instance_2)
    end

    test "with invalid options" do
      TestServer.HTTP.start!()

      assert_raise_at_call ArgumentError,
                           ~r/unknown keys \[:ip\] in \[ip: \{127, 0, 0, 2\}\]/ do
        TestServer.HTTP.url(ip: {127, 0, 0, 2})
      end
    end

    test "with invalid `:host` option" do
      TestServer.HTTP.start!()

      assert_raise_at_call ArgumentError, "expected :host to be a binary, got: :invalid" do
        TestServer.HTTP.url(host: :invalid)
      end
    end

    test "with invalid path argument" do
      TestServer.HTTP.start!()

      assert_raise_at_call ArgumentError, "expected path to start with /, got: \"path\"" do
        TestServer.HTTP.url("path")
      end
    end

    test "returns" do
      instance = TestServer.HTTP.start!()
      port = instance |> TestServer.HTTP.Instance.options() |> Keyword.fetch!(:port)

      assert TestServer.HTTP.url() == "http://localhost:#{port}"
      assert TestServer.HTTP.url("/path") =~ "http://localhost:#{port}/path"
      assert TestServer.HTTP.url("?a=1") =~ "http://localhost:#{port}?a=1"
      assert TestServer.HTTP.url("#fragment") =~ "http://localhost:#{port}#fragment"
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
        instance = TestServer.HTTP.start!(options)
        ip = instance |> TestServer.HTTP.Instance.options() |> Keyword.fetch!(:ip)

        TestServer.HTTP.handle(
          to: fn conn ->
            assert %{address: address} = Plug.Conn.get_sock_data(conn)
            assert address == unquote(Macro.escape(host_ip))
            assert conn.remote_ip == unquote(Macro.escape(host_ip))
            assert conn.host == "example.test"

            Plug.Conn.resp(conn, 200, "OK")
          end
        )

        url = TestServer.HTTP.url(host: "example.test")

        assert ip == unquote(Macro.escape(bind_ip))
        assert %{host: host} = URI.parse(url)
        assert host = to_charlist(host)
        assert :inet.getaddr(host, unquote(ipfamily)) == {:ok, unquote(Macro.escape(host_ip))}
        assert {:ok, _} = HTTPClient.fetch(url, ipfamily: unquote(ipfamily))
      end
    end
  end

  describe "cacerts/1" do
    test "when no instance running" do
      assert_raise_at_call RuntimeError, "expected TestServer.HTTP.Instance to be running" do
        TestServer.HTTP.cacerts()
      end
    end

    test "with stopped instance" do
      instance = TestServer.HTTP.start!()

      {:ok, stop_stacktrace_entry} =
        with_call_stacktrace_entry do
          TestServer.HTTP.stop()
        end

      assert_raise_at_call RuntimeError,
                           """
                           expected #{TestServer.format_instance(instance)} to be running, but it was stopped

                           Stopped at #{format_stacktrace_entry(stop_stacktrace_entry)}
                           """ do
        TestServer.HTTP.cacerts(instance)
      end
    end

    test "when not started with `scheme: :https` option" do
      instance = TestServer.HTTP.start!()

      assert_raise_at_call RuntimeError,
                           "expected #{TestServer.format_instance(instance)} to be running with [scheme: :https] option" do
        TestServer.HTTP.cacerts()
      end
    end

    test "when started with `scheme: :https` option with `:tls` option with custom TLS key" do
      tls_options =
        []
        |> TestServer.put_tls_options(key_type: {:ec, :secp256r1})
        |> Keyword.fetch!(:tls)

      instance = TestServer.HTTP.start!(scheme: :https, tls: tls_options)

      assert_raise_at_call RuntimeError,
                           "expected #{TestServer.format_instance(instance)} to have generated CA certificates, but it was started with custom TLS key in `:tls` option" do
        TestServer.HTTP.cacerts()
      end
    end
  end

  describe "plug/2" do
    test "with stopped instance" do
      instance = TestServer.HTTP.start!()

      {:ok, stop_stacktrace_entry} =
        with_call_stacktrace_entry do
          TestServer.HTTP.stop()
        end

      assert_raise_at_call RuntimeError,
                           """
                           expected #{TestServer.format_instance(instance)} to be running, but it was stopped

                           Stopped at #{format_stacktrace_entry(stop_stacktrace_entry)}
                           """ do
        TestServer.HTTP.plug(instance, fn conn -> conn end)
      end
    end

    test "with invalid plug" do
      assert_raise_at_call ArgumentError,
                           "expected a 1-arity function, a Plug module, or a Plug module tuple, got: :invalid" do
        TestServer.HTTP.plug(:invalid)
      end

      defmodule InvalidPlug do
        def init(options), do: options
      end

      assert_raise_at_call ArgumentError,
                           "expected a 1-arity function, a Plug module, or a Plug module tuple, got: #{inspect(InvalidPlug)}" do
        TestServer.HTTP.plug(InvalidPlug)
      end

      plug_fn = fn conn -> conn end

      assert_raise_at_call ArgumentError,
                           "expected a 1-arity function, a Plug module, or a Plug module tuple, got: #{inspect({plug_fn, []})}" do
        TestServer.HTTP.plug({plug_fn, []})
      end
    end

    test "with plug function" do
      TestServer.HTTP.plug(fn conn ->
        assert {:ok, body, conn} = Plug.Conn.read_body(conn)

        %{conn | params: %{"plug" => "anonymous function", body: body}}
      end)

      TestServer.HTTP.handle(to: &Plug.Conn.resp(&1, 200, URI.encode_query(&1.params)))

      assert {:ok, query} = HTTPClient.fetch(TestServer.HTTP.url(), method: :post)
      assert URI.decode_query(query) == %{"plug" => "anonymous function", "body" => "OK"}
    end

    test "with plug module" do
      defmodule ModulePlug do
        def init(options), do: options

        def call(conn, options), do: %{conn | params: %{"plug" => inspect({__MODULE__, options})}}
      end

      TestServer.HTTP.plug(ModulePlug)
      TestServer.HTTP.handle(to: &Plug.Conn.resp(&1, 200, &1.params["plug"]))

      assert HTTPClient.fetch(TestServer.HTTP.url()) == {:ok, inspect({ModulePlug, []})}

      TestServer.HTTP.plug({ModulePlug, [a: 1]})
      TestServer.HTTP.handle(to: &Plug.Conn.resp(&1, 200, &1.params["plug"]))

      assert HTTPClient.fetch(TestServer.HTTP.url()) == {:ok, inspect({ModulePlug, [a: 1]})}
    end

    test "when plug function raises exception" do
      defmodule PlugFunctionRaiseTest do
        use ExUnit.Case

        alias unquote(__MODULE__).HTTPClient

        test "fails" do
          TestServer.HTTP.start!(log: false)

          {plug, plug_stacktrace_entry} =
            with_call_stacktrace_entry do
              fn _conn -> raise "boom" end
            end

          TestServer.HTTP.plug(plug)

          assert {:error, response} = HTTPClient.fetch(TestServer.HTTP.url())

          send(__MODULE__, {:plug, plug_stacktrace_entry})
          send(__MODULE__, {:response, response})
        end
      end

      Process.register(self(), PlugFunctionRaiseTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:plug, plug_stacktrace_entry}
      assert_received {:response, response}

      expected_message = "** (RuntimeError) boom"

      assert_test_failure_io io, expected_message
      assert_stacktrace stacktrace, [^plug_stacktrace_entry | _full_stacktrace]

      assert Enum.any?(
               stacktrace,
               &match?({TestServer.HTTP.Instance, :try_run_plug_handler, 3, _}, &1)
             )

      assert response.body == expected_message
    end

    test "when plug function returning invalid result" do
      defmodule PlugFunctionInvalidResultTest do
        use ExUnit.Case

        alias unquote(__MODULE__).HTTPClient

        test "fails" do
          TestServer.HTTP.start!(log: false)

          {:ok, plug_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.HTTP.plug(fn _conn -> :invalid end)
            end

          assert {:error, response} = HTTPClient.fetch(TestServer.HTTP.url())

          send(__MODULE__, {:plug, plug_stacktrace_entry})
          send(__MODULE__, {:response, response})
        end
      end

      Process.register(self(), PlugFunctionInvalidResultTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:plug, plug_stacktrace_entry}
      assert_received {:response, response}

      expected_message = "** (RuntimeError) expected %Plug.Conn{}, got: :invalid"

      assert_test_failure_io io, expected_message
      assert_stacktrace stacktrace, [^plug_stacktrace_entry]
      assert response.body == expected_message
    end

    test "when plug function returning halted conn" do
      defmodule PlugFunctionHaltedConnTest do
        use ExUnit.Case

        alias unquote(__MODULE__).HTTPClient

        test "fails" do
          TestServer.HTTP.start!(log: false)

          {:ok, plug_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.HTTP.plug(fn conn -> Plug.Conn.halt(conn) end)
            end

          assert {:error, response} = HTTPClient.fetch(TestServer.HTTP.url())

          send(__MODULE__, {:plug, plug_stacktrace_entry})
          send(__MODULE__, {:response, response})
        end
      end

      Process.register(self(), PlugFunctionHaltedConnTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:plug, plug_stacktrace_entry}
      assert_received {:response, response}

      expected_message =
        "** (RuntimeError) expected %Plug.Conn{halted: false}, got: %Plug.Conn{halted: true}"

      assert_test_failure_io io, expected_message
      assert_stacktrace stacktrace, [^plug_stacktrace_entry]
      assert response.body == expected_message
    end
  end

  describe "handle/3" do
    test "with stopped instance" do
      instance = TestServer.HTTP.start!()

      {:ok, stop_stacktrace_entry} =
        with_call_stacktrace_entry do
          TestServer.HTTP.stop()
        end

      assert_raise_at_call RuntimeError,
                           """
                           expected #{TestServer.format_instance(instance)} to be running, but it was stopped

                           Stopped at #{format_stacktrace_entry(stop_stacktrace_entry)}
                           """ do
        TestServer.HTTP.handle(instance)
      end
    end

    test "when multiple instances are running" do
      {instance_1, start_stacktrace_entry_1} =
        with_call_stacktrace_entry do
          TestServer.HTTP.start!()
        end

      {instance_2, start_stacktrace_entry_2} =
        with_call_stacktrace_entry do
          TestServer.HTTP.start!()
        end

      assert_raise_at_call RuntimeError,
                           """
                           expected exactly one instance to be running, got 2

                           Pass the instance to #{format_mfa(TestServer.HTTP, :handle, 2)} when running multiple instances.

                           The following instances are currently running:

                             #1: #{TestServer.format_instance(instance_1)}
                                 started at #{format_stacktrace_entry(start_stacktrace_entry_1)}

                             #2: #{TestServer.format_instance(instance_2)}
                                 started at #{format_stacktrace_entry(start_stacktrace_entry_2)}
                           """ do
        TestServer.HTTP.handle()
      end

      TestServer.HTTP.handle(instance_1)

      assert {:ok, _} = HTTPClient.fetch(TestServer.HTTP.url(instance_1))

      TestServer.HTTP.stop(instance_1)
    end

    test "with invalid options" do
      assert_raise_at_call ArgumentError, ~r/unknown keys \[:invalid\] in \[invalid: :option\]/ do
        TestServer.HTTP.handle(invalid: :option)
      end
    end

    test "with invalid `:path` option" do
      assert_raise_at_call ArgumentError,
                           "expected :path to be a binary, got: :invalid" do
        TestServer.HTTP.handle(path: :invalid)
      end
    end

    test "with invalid `:method` option" do
      assert_raise_at_call ArgumentError,
                           "expected :method to be an atom or list, got: %{}" do
        TestServer.HTTP.handle(method: %{})
      end
    end

    test "with invalid `:match` option" do
      assert_raise_at_call ArgumentError,
                           "expected :match to be a 1-arity function, got: :invalid" do
        TestServer.HTTP.handle(match: :invalid)
      end

      assert_raise_at_call ArgumentError,
                           ~r/expected :match to be a 1-arity function, got: #Function/ do
        TestServer.HTTP.handle(match: fn _conn, _opts -> true end)
      end
    end

    test "with invalid `:to` option" do
      assert_raise_at_call ArgumentError,
                           "expected :to to be a 1-arity function, a Plug module, or a Plug module tuple, got: :invalid" do
        TestServer.HTTP.handle(to: :invalid)
      end

      assert_raise_at_call ArgumentError,
                           ~r/expected :to to be a 1-arity function, a Plug module, or a Plug module tuple, got: #Function/ do
        TestServer.HTTP.handle(to: fn conn, _options -> conn end)
      end
    end

    test "when no requests received" do
      defmodule HandleNoRequestReceivedTest do
        use ExUnit.Case

        test "fails" do
          {:ok, handle_stacktrace_entry_1} =
            with_call_stacktrace_entry do
              TestServer.HTTP.handle()
            end

          {:ok, handle_stacktrace_entry_2} =
            with_call_stacktrace_entry do
              TestServer.HTTP.handle()
            end

          send(__MODULE__, {:handle, handle_stacktrace_entry_1})
          send(__MODULE__, {:handle, handle_stacktrace_entry_2})
        end
      end

      Process.register(self(), HandleNoRequestReceivedTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:handle, handle_stacktrace_entry_1}
      assert_received {:handle, handle_stacktrace_entry_2}

      assert_test_failure_io io,
                             """
                             ** (RuntimeError) expected to receive a request before the test ended

                             The following handlers are active:

                               #1: any method at any path
                                   #{format_stacktrace_entry(handle_stacktrace_entry_1)}

                               #2: any method at any path
                                   #{format_stacktrace_entry(handle_stacktrace_entry_2)}
                             """

      assert_stacktrace stacktrace,
                        [
                          {TestServer.HTTP, :start, 1, _},
                          {TestServer.HTTP, :start!, 1, _},
                          {TestServer.HTTP, :handle, 1, _},
                          ^handle_stacktrace_entry_1
                        ]
    end

    test "when receiving unexpected request" do
      defmodule HandleUnexpectedRequestReceivedTest do
        use ExUnit.Case

        alias unquote(__MODULE__).HTTPClient

        test "fails" do
          {_instance, start_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.HTTP.start!(log: false)
            end

          :ok = TestServer.HTTP.plug({Plug.Parsers, parsers: [:urlencoded]})

          assert {:error, response} =
                   HTTPClient.fetch(
                     TestServer.HTTP.url("/?a=1"),
                     method: :post,
                     headers: [{"content-type", "application/x-www-form-urlencoded"}],
                     body: URI.encode_query(%{b: 2}, :www_form)
                   )

          send(__MODULE__, {:start, start_stacktrace_entry})
          send(__MODULE__, {:response, response})
        end
      end

      Process.register(self(), HandleUnexpectedRequestReceivedTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:start, start_stacktrace_entry}
      assert_received {:response, response}

      expected_message =
        """
        ** (RuntimeError) expected a handler to match request on POST /

        There are no active handlers.

        Query params: %{"a" => "1"}
        Body params: %{"b" => "2"}
        """

      assert_test_failure_io io, expected_message

      assert_stacktrace stacktrace,
                        [
                          {TestServer.HTTP, :start, 1, _},
                          {TestServer.HTTP, :start!, 1, _},
                          ^start_stacktrace_entry
                        ]

      assert response.body == expected_message
    end

    test "when receiving unexpected request before all handlers are processed" do
      defmodule HandleUnexpectedRequestReceivedBeforeProcessedTest do
        use ExUnit.Case

        alias unquote(__MODULE__).HTTPClient

        test "fails" do
          {_instance, start_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.HTTP.start!(log: false)
            end

          {:ok, handle_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.HTTP.handle(match: fn _conn -> false end)
            end

          assert {:error, response} = HTTPClient.fetch(TestServer.HTTP.url())

          send(__MODULE__, {:start, start_stacktrace_entry})
          send(__MODULE__, {:handle, handle_stacktrace_entry})
          send(__MODULE__, {:response, response})
        end
      end

      Process.register(self(), HandleUnexpectedRequestReceivedBeforeProcessedTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:start, start_stacktrace_entry}
      assert_received {:handle, handle_stacktrace_entry}
      assert_received {:response, response}

      expected_message =
        """
        ** (RuntimeError) expected a handler to match request on GET /

        The following handlers are active:

          #1: any method at any path
              #{format_stacktrace_entry(handle_stacktrace_entry)}
        """

      assert_test_failure_io io, expected_message

      assert_stacktrace stacktrace,
                        [
                          {TestServer.HTTP, :start, 1, _},
                          {TestServer.HTTP, :start!, 1, _},
                          ^start_stacktrace_entry
                        ]

      assert response.body == expected_message
    end

    test "when receiving unexpected request after all handlers are processed" do
      defmodule HandleUnexpectedRequestReceivedAfterProcessedTest do
        use ExUnit.Case

        alias unquote(__MODULE__).HTTPClient

        test "fails" do
          {_instance, start_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.HTTP.start!(log: false)
            end

          {:ok, handle_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.HTTP.handle()
            end

          assert {:ok, _} = HTTPClient.fetch(TestServer.HTTP.url())
          assert {:error, response} = HTTPClient.fetch(TestServer.HTTP.url())

          send(__MODULE__, {:start, start_stacktrace_entry})
          send(__MODULE__, {:handle, handle_stacktrace_entry})
          send(__MODULE__, {:response, response})
        end
      end

      Process.register(self(), HandleUnexpectedRequestReceivedAfterProcessedTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:start, start_stacktrace_entry}
      assert_received {:handle, handle_stacktrace_entry}
      assert_received {:response, response}

      expected_message =
        """
        ** (RuntimeError) expected a handler to match request on GET /

        The following handlers have been processed:

          #1: any method at any path
              #{format_stacktrace_entry(handle_stacktrace_entry)}
        """

      assert_test_failure_io io, expected_message

      assert_stacktrace stacktrace,
                        [
                          {TestServer.HTTP, :start, 1, _},
                          {TestServer.HTTP, :start!, 1, _},
                          ^start_stacktrace_entry
                        ]

      assert response.body == expected_message
    end

    test "with path argument when path doesn't match" do
      defmodule HandlePathArgumentMismatchTest do
        use ExUnit.Case

        alias unquote(__MODULE__).HTTPClient

        test "fails" do
          {_instance, start_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.HTTP.start!(log: false)
            end

          {:ok, handle_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.HTTP.handle("/path")
            end

          assert {:error, response} = HTTPClient.fetch(TestServer.HTTP.url("/other-path"))

          send(__MODULE__, {:start, start_stacktrace_entry})
          send(__MODULE__, {:handle, handle_stacktrace_entry})
          send(__MODULE__, {:response, response})
        end
      end

      Process.register(self(), HandlePathArgumentMismatchTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:start, start_stacktrace_entry}
      assert_received {:handle, handle_stacktrace_entry}
      assert_received {:response, response}

      expected_message =
        """
        ** (RuntimeError) expected a handler to match request on GET /other-path

        The following handlers are active:

          #1: any method at /path
              #{format_stacktrace_entry(handle_stacktrace_entry)}
        """

      assert_test_failure_io io, expected_message

      assert_stacktrace stacktrace,
                        [
                          {TestServer.HTTP, :start, 1, _},
                          {TestServer.HTTP, :start!, 1, _},
                          ^start_stacktrace_entry
                        ]

      assert response.body == expected_message
    end

    test "with `:path` option when path doesn't match" do
      defmodule HandlePathOptionMismatchTest do
        use ExUnit.Case

        alias unquote(__MODULE__).HTTPClient

        test "fails" do
          {_instance, start_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.HTTP.start!(log: false)
            end

          {:ok, handle_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.HTTP.handle(path: "/path", method: [:get, :post])
            end

          assert {:error, response} = HTTPClient.fetch(TestServer.HTTP.url("/other-path"))

          send(__MODULE__, {:start, start_stacktrace_entry})
          send(__MODULE__, {:handle, handle_stacktrace_entry})
          send(__MODULE__, {:response, response})
        end
      end

      Process.register(self(), HandlePathOptionMismatchTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:start, start_stacktrace_entry}
      assert_received {:handle, handle_stacktrace_entry}
      assert_received {:response, response}

      expected_message =
        """
        ** (RuntimeError) expected a handler to match request on GET /other-path

        The following handlers are active:

          #1: GET | POST at /path
              #{format_stacktrace_entry(handle_stacktrace_entry)}
        """

      assert_test_failure_io io, expected_message

      assert_stacktrace stacktrace,
                        [
                          {TestServer.HTTP, :start, 1, _},
                          {TestServer.HTTP, :start!, 1, _},
                          ^start_stacktrace_entry
                        ]

      assert response.body == expected_message
    end

    test "with `:method` option when method doesn't match" do
      defmodule HandleMethodMismatchTest do
        use ExUnit.Case

        alias unquote(__MODULE__).HTTPClient

        test "fails" do
          {_instance, start_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.HTTP.start!(log: false)
            end

          {:ok, handle_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.HTTP.handle(method: :post)
            end

          assert {:error, response} = HTTPClient.fetch(TestServer.HTTP.url())

          send(__MODULE__, {:start, start_stacktrace_entry})
          send(__MODULE__, {:handle, handle_stacktrace_entry})
          send(__MODULE__, {:response, response})
        end
      end

      Process.register(self(), HandleMethodMismatchTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:start, start_stacktrace_entry}
      assert_received {:handle, handle_stacktrace_entry}
      assert_received {:response, response}

      expected_message =
        """
        ** (RuntimeError) expected a handler to match request on GET /

        The following handlers are active:

          #1: POST at any path
              #{format_stacktrace_entry(handle_stacktrace_entry)}
        """

      assert_test_failure_io io, expected_message

      assert_stacktrace stacktrace,
                        [
                          {TestServer.HTTP, :start, 1, _},
                          {TestServer.HTTP, :start!, 1, _},
                          ^start_stacktrace_entry
                        ]

      assert response.body == expected_message
    end

    test "with `method: []` option" do
      defmodule HandleMethodEmptyTest do
        use ExUnit.Case

        alias unquote(__MODULE__).HTTPClient

        test "fails" do
          {_instance, start_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.HTTP.start!(log: false)
            end

          {:ok, handle_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.HTTP.handle(method: [])
            end

          assert {:error, response} = HTTPClient.fetch(TestServer.HTTP.url())

          send(__MODULE__, {:start, start_stacktrace_entry})
          send(__MODULE__, {:handle, handle_stacktrace_entry})
          send(__MODULE__, {:response, response})
        end
      end

      Process.register(self(), HandleMethodEmptyTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:start, start_stacktrace_entry}
      assert_received {:handle, handle_stacktrace_entry}
      assert_received {:response, response}

      expected_message =
        """
        ** (RuntimeError) expected a handler to match request on GET /

        The following handlers are active:

          #1: no methods at any path
              #{format_stacktrace_entry(handle_stacktrace_entry)}
        """

      assert_test_failure_io io, expected_message

      assert_stacktrace stacktrace,
                        [
                          {TestServer.HTTP, :start, 1, _},
                          {TestServer.HTTP, :start!, 1, _},
                          ^start_stacktrace_entry
                        ]

      assert response.body == expected_message
    end

    test "with no path specified" do
      TestServer.HTTP.handle()

      assert {:ok, _} = HTTPClient.fetch(TestServer.HTTP.url("/path"))
    end

    test "with path argument" do
      TestServer.HTTP.handle("/1", to: &Plug.Conn.resp(&1, 200, "1"))
      TestServer.HTTP.handle("/2", to: &Plug.Conn.resp(&1, 200, "2"))

      assert HTTPClient.fetch(TestServer.HTTP.url("/2")) == {:ok, "2"}
      assert HTTPClient.fetch(TestServer.HTTP.url("/1")) == {:ok, "1"}
    end

    test "with instance and path argument" do
      instance = TestServer.HTTP.start!()
      :ok = TestServer.HTTP.handle(instance, "/path")

      assert {:ok, _} = HTTPClient.fetch(TestServer.HTTP.url(instance, "/path"))
    end

    test "with `:path` option" do
      TestServer.HTTP.handle(path: "/hi", to: &Plug.Conn.resp(&1, 200, "1"))
      TestServer.HTTP.handle(path: "/héllo-👋", to: &Plug.Conn.resp(&1, 200, "2"))

      assert HTTPClient.fetch(URI.encode(TestServer.HTTP.url("/héllo-👋"))) == {:ok, "2"}
      assert HTTPClient.fetch(TestServer.HTTP.url("/hi")) == {:ok, "1"}
    end

    test "with no `:method` option" do
      TestServer.HTTP.handle()

      assert {:ok, _} = HTTPClient.fetch(TestServer.HTTP.url(), method: :post)
    end

    test "with an empty `:method` option" do
      TestServer.HTTP.handle(
        method: [],
        to: fn _conn ->
          flunk("expected handler not to be called")
        end
      )

      TestServer.HTTP.handle(to: &Plug.Conn.resp(&1, 200, "second"))

      assert HTTPClient.fetch(TestServer.HTTP.url()) == {:ok, "second"}

      TestServer.HTTP.stop()
    end

    test "with `:method` option" do
      TestServer.HTTP.handle(method: :get, to: &Plug.Conn.resp(&1, 200, ":get"))
      TestServer.HTTP.handle(method: [:post, :get], to: &Plug.Conn.resp(&1, 200, "[:post, :get]"))
      TestServer.HTTP.handle(method: :post, to: &Plug.Conn.resp(&1, 200, ":post"))

      assert HTTPClient.fetch(TestServer.HTTP.url(), method: :post) == {:ok, "[:post, :get]"}
      assert HTTPClient.fetch(TestServer.HTTP.url()) == {:ok, ":get"}
      assert HTTPClient.fetch(TestServer.HTTP.url(), method: :post) == {:ok, ":post"}
    end

    test "when `:match` function raises exception" do
      defmodule HandleMatchFunctionRaiseTest do
        use ExUnit.Case

        alias unquote(__MODULE__).HTTPClient

        test "fails" do
          TestServer.HTTP.start!(log: false)

          {match, match_stacktrace_entry} =
            with_call_stacktrace_entry do
              fn _conn -> raise "boom" end
            end

          TestServer.HTTP.handle(match: match)

          assert {:error, response} = HTTPClient.fetch(TestServer.HTTP.url())

          send(__MODULE__, {:handle, match_stacktrace_entry})
          send(__MODULE__, {:response, response})
        end
      end

      Process.register(self(), HandleMatchFunctionRaiseTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:handle, match_stacktrace_entry}
      assert_received {:response, response}

      expected_message = "** (RuntimeError) boom"

      assert_test_failure_io io, expected_message
      assert_stacktrace stacktrace, [^match_stacktrace_entry | _full_stacktrace]
      assert response.body == expected_message
    end

    test "with `:match` function" do
      TestServer.HTTP.handle(
        match: fn
          %{params: %{"a" => "1"}} = _conn -> true
          _conn -> false
        end,
        to: &Plug.Conn.resp(&1, 200, "1")
      )

      TestServer.HTTP.handle(to: &Plug.Conn.resp(&1, 200, "2"))

      assert HTTPClient.fetch(TestServer.HTTP.url() <> "?a=2") == {:ok, "2"}
      assert HTTPClient.fetch(TestServer.HTTP.url() <> "?a=1") == {:ok, "1"}
    end

    test "with `:match` function with `:path` and `:method` options" do
      TestServer.HTTP.handle(
        path: "/path",
        method: :post,
        match: fn
          %{params: %{"a" => "1"}} = _conn -> true
          _conn -> false
        end,
        to: &Plug.Conn.resp(&1, 200, "1")
      )

      TestServer.HTTP.handle(to: &Plug.Conn.resp(&1, 200, "2"))

      assert HTTPClient.fetch(TestServer.HTTP.url("/path") <> "?a=1") == {:ok, "2"}
      assert HTTPClient.fetch(TestServer.HTTP.url("/path") <> "?a=1", method: :post) == {:ok, "1"}
    end

    test "with `:to` plug" do
      defmodule HandleToPlug do
        def init(options), do: options

        def call(conn, options), do: Plug.Conn.resp(conn, 200, inspect({__MODULE__, options}))
      end

      TestServer.HTTP.handle(to: HandleToPlug)
      TestServer.HTTP.handle(to: {HandleToPlug, [a: 1]})

      assert HTTPClient.fetch(TestServer.HTTP.url()) == {:ok, inspect({HandleToPlug, []})}
      assert HTTPClient.fetch(TestServer.HTTP.url()) == {:ok, inspect({HandleToPlug, [a: 1]})}
    end

    test "when `:to` function raises exception" do
      defmodule HandleToFunctionRaiseTest do
        use ExUnit.Case

        alias unquote(__MODULE__).HTTPClient

        test "fails" do
          TestServer.HTTP.start!(log: false)

          {to, to_stacktrace_entry} =
            with_call_stacktrace_entry do
              fn _conn -> raise "boom" end
            end

          TestServer.HTTP.handle(to: to)

          assert {:error, response} = HTTPClient.fetch(TestServer.HTTP.url())

          send(__MODULE__, {:to, to_stacktrace_entry})
          send(__MODULE__, {:response, response})
        end
      end

      Process.register(self(), HandleToFunctionRaiseTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:to, to_stacktrace_entry}
      assert_received {:response, response}

      expected_message = "** (RuntimeError) boom"

      assert_test_failure_io io, expected_message
      assert_stacktrace stacktrace, [^to_stacktrace_entry | _full_stacktrace]
      assert response.body == expected_message
    end

    test "with `:to` function returning invalid result" do
      defmodule HandleToFunctionInvalidResultTest do
        use ExUnit.Case

        alias unquote(__MODULE__).HTTPClient

        test "fails" do
          TestServer.HTTP.start!(log: false)

          {:ok, handle_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.HTTP.handle(to: fn _conn -> :invalid end)
            end

          assert {:error, response} = HTTPClient.fetch(TestServer.HTTP.url())

          send(__MODULE__, {:handle, handle_stacktrace_entry})
          send(__MODULE__, {:response, response})
        end
      end

      Process.register(self(), HandleToFunctionInvalidResultTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:handle, handle_stacktrace_entry}
      assert_received {:response, response}

      expected_message = "** (RuntimeError) expected %Plug.Conn{}, got: :invalid"

      assert_test_failure_io io, expected_message
      assert_stacktrace stacktrace, [^handle_stacktrace_entry]
      assert response.body == expected_message
    end

    test "with `:to` function returning halted conn" do
      defmodule HandleToFunctionHaltedConnTest do
        use ExUnit.Case

        test "fails" do
          TestServer.HTTP.start!(log: false)

          {:ok, handle_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.HTTP.handle(to: fn conn -> Plug.Conn.halt(conn) end)
            end

          assert {:error, response} = HTTPClient.fetch(TestServer.HTTP.url())

          send(__MODULE__, {:handle, handle_stacktrace_entry})
          send(__MODULE__, {:response, response})
        end
      end

      Process.register(self(), HandleToFunctionHaltedConnTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:handle, handle_stacktrace_entry}
      assert_received {:response, response}

      expected_message =
        "** (RuntimeError) expected %Plug.Conn{halted: false}, got: %Plug.Conn{halted: true}"

      assert_test_failure_io io, expected_message
      assert_stacktrace stacktrace, [^handle_stacktrace_entry]
      assert response.body == expected_message
    end

    test "with `:to` function" do
      TestServer.HTTP.handle(to: fn conn -> Plug.Conn.resp(conn, 200, "function called") end)

      assert HTTPClient.fetch(TestServer.HTTP.url()) == {:ok, "function called"}
    end

    # `:httpd` has no HTTP/2 support
    unless System.get_env("HTTP_SERVER") == "Httpd" do
      test "with HTTP/2" do
        TestServer.HTTP.start!(scheme: :https)
        TestServer.HTTP.handle()

        assert HTTPClient.fetch(TestServer.HTTP.url(), protocol: :http2) == {:ok, "HTTP/2"}
      end

      test "with HTTP/2 with `:to` function" do
        TestServer.HTTP.start!(scheme: :https)

        TestServer.HTTP.handle(
          to: fn conn ->
            assert Plug.Conn.get_http_protocol(conn) == :"HTTP/2"
            assert {:ok, body, conn} = Plug.Conn.read_body(conn)

            Plug.Conn.resp(conn, 200, body)
          end
        )

        assert HTTPClient.fetch(TestServer.HTTP.url(),
                 protocol: :http2,
                 method: :post,
                 body: "test"
               ) == {:ok, "test"}
      end
    end
  end

  # Httpd adapter has no WebSocket support
  if System.get_env("HTTP_SERVER") == "Httpd" do
    describe "websocket/3" do
      test "returns 501" do
        # Test with WebSockex client
        TestServer.HTTP.websocket()

        assert {:error, %WebSockex.RequestError{code: 501}} =
                 WebSocketClient.start_link(TestServer.HTTP.url())

        url = TestServer.HTTP.url()

        headers = [
          {"connection", "Upgrade"},
          {"upgrade", "websocket"},
          {"sec-websocket-version", "13"},
          {"sec-websocket-key", Base.encode64(:crypto.strong_rand_bytes(16))}
        ]

        # Test the body response
        TestServer.HTTP.websocket()

        assert {:error, response} = HTTPClient.fetch(url, headers: headers)
        assert response.status == 501
        assert response.body == "WebSocket is not supported with httpd!"
      end
    end

    describe "websocket_handle/2" do
      # No tests for `websocket_handle/2` as websocket endpoints always return
      # a 501 response, so no websocket is ever initialized to be handled.
    end

    describe "websocket_send/2" do
      # No tests for `websocket_send/2` as websocket endpoints always return a
      # 501 response, so no websocket is ever initialized to be handled.
    end
  else
    describe "websocket/3" do
      test "with stopped instance" do
        instance = TestServer.HTTP.start!()

        {:ok, stop_stacktrace_entry} =
          with_call_stacktrace_entry do
            TestServer.HTTP.stop()
          end

        assert_raise_at_call RuntimeError,
                             """
                             expected #{TestServer.format_instance(instance)} to be running, but it was stopped

                             Stopped at #{format_stacktrace_entry(stop_stacktrace_entry)}
                             """ do
          TestServer.HTTP.websocket(instance)
        end
      end

      test "when multiple instances are running" do
        {instance_1, start_stacktrace_entry_1} =
          with_call_stacktrace_entry do
            TestServer.HTTP.start!()
          end

        {instance_2, start_stacktrace_entry_2} =
          with_call_stacktrace_entry do
            TestServer.HTTP.start!()
          end

        assert_raise_at_call RuntimeError,
                             """
                             expected exactly one instance to be running, got 2

                             Pass the instance to #{format_mfa(TestServer.HTTP, :websocket, 2)} when running multiple instances.

                             The following instances are currently running:

                               #1: #{TestServer.format_instance(instance_1)}
                                   started at #{format_stacktrace_entry(start_stacktrace_entry_1)}

                               #2: #{TestServer.format_instance(instance_2)}
                                   started at #{format_stacktrace_entry(start_stacktrace_entry_2)}
                             """ do
          TestServer.HTTP.websocket()
        end

        assert TestServer.HTTP.websocket(instance_1, [])

        :ok = TestServer.HTTP.stop(instance_1)
      end

      test "with invalid options" do
        assert_raise_at_call ArgumentError,
                             ~r/unknown keys \[:invalid\] in \[invalid: :option\]/ do
          TestServer.HTTP.websocket(invalid: :option)
        end

        assert_raise_at_call ArgumentError,
                             "expected :match to be a 1-arity function, got: :invalid" do
          TestServer.HTTP.websocket(match: :invalid)
        end

        assert_raise_at_call ArgumentError,
                             ~r/expected :match to be a 1-arity function, got: #Function/ do
          TestServer.HTTP.websocket(match: fn _conn, _opts -> true end)
        end

        assert_raise_at_call ArgumentError,
                             "expected :to to be a 1-arity function, a Plug module, or a Plug module tuple, got: :invalid" do
          TestServer.HTTP.websocket(to: :invalid)
        end

        assert_raise_at_call ArgumentError,
                             ~r/expected :to to be a 1-arity function, a Plug module, or a Plug module tuple, got: #Function/ do
          TestServer.HTTP.websocket(to: fn conn, _options -> conn end)
        end
      end

      test "with path argument" do
        TestServer.HTTP.websocket("/ws")

        assert {:ok, client} = WebSocketClient.start_link(TestServer.HTTP.url("/ws"))
        assert WebSocketClient.close(client) == :ok
      end

      test "with instance and path argument" do
        instance = TestServer.HTTP.start!()
        _websocket = TestServer.HTTP.websocket(instance, "/ws")

        assert {:ok, client} = WebSocketClient.start_link(TestServer.HTTP.url("/ws"))
        assert WebSocketClient.close(client) == :ok
      end

      test "with `:to` function returning a set conn" do
        websocket =
          TestServer.HTTP.websocket(
            to: fn conn ->
              Plug.Conn.resp(conn, 403, "Forbidden")
            end
          )

        {instance, _websocket_ref} = websocket

        assert {:error, %WebSockex.RequestError{code: 403}} =
                 WebSocketClient.start_link(TestServer.HTTP.url())

        # Ensure that the websocket was not accepted
        assert_raise_at_call RuntimeError,
                             "cannot send to websocket on #{TestServer.format_instance(instance)} because no client has connected to it" do
          TestServer.HTTP.websocket_send(websocket)
        end
      end

      test "with `:to` function" do
        TestServer.HTTP.websocket(
          to: fn conn ->
            assert Plug.Conn.get_req_header(conn, "upgrade") == ["websocket"]

            conn
          end
        )

        assert {:ok, _client} = WebSocketClient.start_link(TestServer.HTTP.url())
      end

      test "when no request received" do
        defmodule WebsocketNoRequestTest do
          use ExUnit.Case

          test "fails" do
            {_websocket, websocket_stacktrace_entry} =
              with_call_stacktrace_entry do
                TestServer.HTTP.websocket()
              end

            send(__MODULE__, {:websocket, websocket_stacktrace_entry})
          end
        end

        Process.register(self(), WebsocketNoRequestTest)

        assert {io, stacktrace} = assert_test_run_failure()
        assert_received {:websocket, websocket_stacktrace_entry}

        assert_test_failure_io io,
                               """
                               ** (RuntimeError) expected to receive a request before the test ended

                               The following handlers are active:

                                 #1: any method at any path
                                     #{format_stacktrace_entry(websocket_stacktrace_entry)}
                               """

        assert_stacktrace stacktrace,
                          [
                            {TestServer.HTTP, :start, 1, _},
                            {TestServer.HTTP, :start!, 1, _},
                            {TestServer.HTTP, :websocket, 1, _},
                            ^websocket_stacktrace_entry
                          ]
      end
    end

    describe "websocket_handle/2" do
      test "when no instance running" do
        websocket = TestServer.HTTP.websocket()
        {instance, _websocket_ref} = websocket

        {:ok, stop_stacktrace_entry} =
          with_call_stacktrace_entry do
            TestServer.HTTP.stop()
          end

        assert_raise_at_call RuntimeError,
                             """
                             expected #{TestServer.format_instance(instance)} to be running, but it was stopped

                             Stopped at #{format_stacktrace_entry(stop_stacktrace_entry)}
                             """ do
          TestServer.HTTP.websocket_handle(websocket)
        end
      end

      test "when websocket doesn't exist" do
        instance = TestServer.HTTP.start!()
        websocket_ref = make_ref()
        websocket = {instance, websocket_ref}

        assert_raise_at_call RuntimeError,
                             "expected #{TestServer.format_instance(instance)} to have a websocket registered under #{inspect(websocket_ref)}" do
          TestServer.HTTP.websocket_handle(websocket)
        end
      end

      test "with invalid options" do
        websocket = TestServer.HTTP.websocket()

        assert_raise_at_call ArgumentError,
                             ~r/unknown keys \[:invalid\] in \[invalid: :option\]/ do
          TestServer.HTTP.websocket_handle(websocket, invalid: :option)
        end

        assert_raise_at_call ArgumentError,
                             "expected :match to be a 2-arity function, got: :invalid" do
          TestServer.HTTP.websocket_handle(websocket, match: :invalid)
        end

        match_fn = fn _frame, _state, _option -> true end

        assert_raise_at_call ArgumentError,
                             "expected :match to be a 2-arity function, got: #{inspect(match_fn)}" do
          TestServer.HTTP.websocket_handle(websocket, match: match_fn)
        end

        assert_raise_at_call ArgumentError,
                             "expected :to to be a 2-arity function, got: :invalid" do
          TestServer.HTTP.websocket_handle(websocket, to: :invalid)
        end

        to_fn = fn _frame, _option, state -> {:reply, {:text, "pong"}, state} end

        assert_raise_at_call ArgumentError,
                             "expected :to to be a 2-arity function, got: #{inspect(to_fn)}" do
          TestServer.HTTP.websocket_handle(websocket, to: to_fn)
        end

        TestServer.HTTP.stop()
      end

      test "when no frame received" do
        defmodule WebSocketHandleNoFrameReceivedTest do
          use ExUnit.Case

          test "fails" do
            {websocket, websocket_stacktrace_entry} =
              with_call_stacktrace_entry do
                TestServer.HTTP.websocket()
              end

            {:ok, websocket_handle_stacktrace_entry_1} =
              with_call_stacktrace_entry do
                TestServer.HTTP.websocket_handle(websocket)
              end

            {:ok, websocket_handle_stacktrace_entry_2} =
              with_call_stacktrace_entry do
                TestServer.HTTP.websocket_handle(websocket)
              end

            assert {:ok, _client} = WebSocketClient.start_link(TestServer.HTTP.url())

            send(__MODULE__, {:websocket, websocket_stacktrace_entry})
            send(__MODULE__, {:websocket_handle, websocket_handle_stacktrace_entry_1})
            send(__MODULE__, {:websocket_handle, websocket_handle_stacktrace_entry_2})
          end
        end

        Process.register(self(), WebSocketHandleNoFrameReceivedTest)

        assert {io, stacktrace} = assert_test_run_failure()
        assert_received {:websocket, websocket_stacktrace_entry}
        assert_received {:websocket_handle, websocket_handle_stacktrace_entry_1}
        assert_received {:websocket_handle, websocket_handle_stacktrace_entry_2}

        assert_test_failure_io io,
                               """
                               ** (RuntimeError) expected to receive a frame before the test ended

                               The following websocket handlers are active:

                                 #1: #{format_stacktrace_entry(websocket_handle_stacktrace_entry_1)}
                                 #2: #{format_stacktrace_entry(websocket_handle_stacktrace_entry_2)}
                               """

        assert_stacktrace stacktrace,
                          [
                            {TestServer.HTTP, :start, 1, _},
                            {TestServer.HTTP, :start!, 1, _},
                            {TestServer.HTTP, :websocket, 1, _},
                            ^websocket_stacktrace_entry
                          ]
      end

      test "when receiving unexpected frame" do
        defmodule WebSocketHandleUnexpectedFrameReceivedTest do
          use ExUnit.Case

          test "fails" do
            TestServer.HTTP.start!(log: false)

            {_websocket, websocket_stacktrace_entry} =
              with_call_stacktrace_entry do
                TestServer.HTTP.websocket()
              end

            # Other websocket's handlers should not show up in the error
            :ok = TestServer.HTTP.websocket_handle(TestServer.HTTP.websocket())

            assert {:ok, client} = WebSocketClient.start_link(TestServer.HTTP.url())
            assert WebSocketClient.send_frame(client, {:text, "ping"}) == :ok
            assert {:ok, frame} = WebSocketClient.receive_frame(client)

            send(__MODULE__, {:websocket, websocket_stacktrace_entry})
            send(__MODULE__, {:frame, frame})
          end
        end

        Process.register(self(), WebSocketHandleUnexpectedFrameReceivedTest)

        assert {io, stacktrace} = assert_test_run_failure()
        assert_received {:websocket, websocket_stacktrace_entry}
        assert_received {:frame, {:text, frame}}

        expected_message =
          """
          ** (RuntimeError) expected a websocket handler to match frame: {:text, "ping"}

          There are no active websocket handlers.
          """

        assert_test_failure_io io, expected_message
        assert_stacktrace stacktrace, [^websocket_stacktrace_entry]
        assert frame == expected_message
      end

      test "when receiving unexpected frame before all handlers are processed" do
        defmodule WebSocketHandleUnexpectedFrameReceivedBeforeProcessedTest do
          use ExUnit.Case

          test "fails" do
            TestServer.HTTP.start!(log: false)

            {websocket, websocket_stacktrace_entry} =
              with_call_stacktrace_entry do
                TestServer.HTTP.websocket()
              end

            {:ok, websocket_handle_stacktrace_entry} =
              with_call_stacktrace_entry do
                TestServer.HTTP.websocket_handle(websocket,
                  match: fn _frame, _state -> false end
                )
              end

            assert {:ok, client} = WebSocketClient.start_link(TestServer.HTTP.url())
            assert WebSocketClient.send_frame(client, {:text, "ping"}) == :ok
            assert {:ok, frame} = WebSocketClient.receive_frame(client)

            send(__MODULE__, {:websocket, websocket_stacktrace_entry})
            send(__MODULE__, {:websocket_handle, websocket_handle_stacktrace_entry})
            send(__MODULE__, {:frame, frame})
          end
        end

        Process.register(self(), WebSocketHandleUnexpectedFrameReceivedBeforeProcessedTest)

        assert {io, stacktrace} = assert_test_run_failure()
        assert_received {:websocket, websocket_stacktrace_entry}
        assert_received {:websocket_handle, websocket_handle_stacktrace_entry}
        assert_received {:frame, {:text, frame}}

        expected_message =
          """
          ** (RuntimeError) expected a websocket handler to match frame: {:text, "ping"}

          The following websocket handlers are active:

            #1: #{format_stacktrace_entry(websocket_handle_stacktrace_entry)}
          """

        assert_test_failure_io io, expected_message
        assert_stacktrace stacktrace, [^websocket_stacktrace_entry]
        assert frame == expected_message
      end

      test "when receiving unexpected frame after all handlers are processed" do
        defmodule WebSocketHandleUnexpectedFrameReceivedAfterProcessedTest do
          use ExUnit.Case

          test "fails" do
            TestServer.HTTP.start!(log: false)

            {websocket, websocket_stacktrace_entry} =
              with_call_stacktrace_entry do
                TestServer.HTTP.websocket()
              end

            {:ok, websocket_handle_stacktrace_entry} =
              with_call_stacktrace_entry do
                TestServer.HTTP.websocket_handle(websocket)
              end

            assert {:ok, client} = WebSocketClient.start_link(TestServer.HTTP.url())
            assert WebSocketClient.send_frame(client, {:text, "first"}) == :ok
            assert WebSocketClient.receive_frame(client) == {:ok, {:text, "first"}}
            assert WebSocketClient.send_frame(client, {:text, "second"}) == :ok
            assert {:ok, frame} = WebSocketClient.receive_frame(client)

            send(__MODULE__, {:websocket, websocket_stacktrace_entry})
            send(__MODULE__, {:websocket_handle, websocket_handle_stacktrace_entry})
            send(__MODULE__, {:frame, frame})
          end
        end

        Process.register(self(), WebSocketHandleUnexpectedFrameReceivedAfterProcessedTest)

        assert {io, stacktrace} = assert_test_run_failure()
        assert_received {:websocket, websocket_stacktrace_entry}
        assert_received {:websocket_handle, websocket_handle_stacktrace_entry}
        assert_received {:frame, {:text, frame}}

        expected_message =
          """
          ** (RuntimeError) expected a websocket handler to match frame: {:text, "second"}

          The following websocket handlers have been processed:

            #1: #{format_stacktrace_entry(websocket_handle_stacktrace_entry)}
          """

        assert_test_failure_io io, expected_message
        assert_stacktrace stacktrace, [^websocket_stacktrace_entry]
        assert frame == expected_message
      end

      test "when receiving control frame" do
        websocket = TestServer.HTTP.websocket()
        :ok = TestServer.HTTP.websocket_handle(websocket)

        assert {:ok, client} = WebSocketClient.start_link(TestServer.HTTP.url())
        assert WebSocketClient.send_frame(client, {:pong, "client-pong"}) == :ok
        assert WebSocketClient.send_frame(client, {:ping, "probe"}) == :ok
        assert WebSocketClient.receive_frame(client) == {:ok, {:pong, "probe"}}
        assert WebSocketClient.send_frame(client, {:text, "ping"}) == :ok
        assert WebSocketClient.receive_frame(client) == {:ok, {:text, "ping"}}
      end

      test "when `:match` function raises exception" do
        defmodule WebSocketHandleMatchFunctionRaiseTest do
          use ExUnit.Case

          test "fails" do
            {match, match_stacktrace_entry} =
              with_call_stacktrace_entry do
                fn _frame, _state -> raise "boom" end
              end

            _instance = TestServer.HTTP.start!(log: false)
            websocket = TestServer.HTTP.websocket()
            :ok = TestServer.HTTP.websocket_handle(websocket, match: match)

            assert {:ok, client} = WebSocketClient.start_link(TestServer.HTTP.url())
            assert WebSocketClient.send_frame(client, {:text, "ping"}) == :ok
            assert {:ok, frame} = WebSocketClient.receive_frame(client)

            send(__MODULE__, {:match, match_stacktrace_entry})
            send(__MODULE__, {:frame, frame})
          end
        end

        Process.register(self(), WebSocketHandleMatchFunctionRaiseTest)

        assert {io, stacktrace} = assert_test_run_failure()
        assert_received {:match, match_stacktrace_entry}
        assert_received {:frame, {:text, frame}}

        expected_message = "** (RuntimeError) boom"

        assert_test_failure_io io, expected_message
        assert_stacktrace stacktrace, [^match_stacktrace_entry | _full_stacktrace]
        assert frame == expected_message
      end

      test "with `:match` function" do
        websocket = TestServer.HTTP.websocket()

        TestServer.HTTP.websocket_handle(websocket,
          match: fn {:text, message}, _state -> message == "first" end,
          to: fn {:text, _any}, state -> {:reply, {:text, "pong"}, state} end
        )

        TestServer.HTTP.websocket_handle(websocket,
          match: fn {:text, message}, _state -> message == "second" end
        )

        assert {:ok, client} = WebSocketClient.start_link(TestServer.HTTP.url())
        assert WebSocketClient.send_frame(client, {:text, "second"}) == :ok
        assert WebSocketClient.receive_frame(client) == {:ok, {:text, "second"}}
        assert WebSocketClient.send_frame(client, {:text, "first"}) == :ok
        assert WebSocketClient.receive_frame(client) == {:ok, {:text, "pong"}}
      end

      test "when `:to` function raises exception" do
        defmodule WebSocketHandleToFunctionRaiseTest do
          use ExUnit.Case

          test "fails" do
            {to, to_stacktrace_entry} =
              with_call_stacktrace_entry do
                fn _frame, _state -> raise "boom" end
              end

            _instance = TestServer.HTTP.start!(log: false)
            websocket = TestServer.HTTP.websocket()
            :ok = TestServer.HTTP.websocket_handle(websocket, to: to)

            assert {:ok, client} = WebSocketClient.start_link(TestServer.HTTP.url())
            assert WebSocketClient.send_frame(client, {:text, "ping"}) == :ok
            assert {:ok, frame} = WebSocketClient.receive_frame(client)

            send(__MODULE__, {:to, to_stacktrace_entry})
            send(__MODULE__, {:frame, frame})
          end
        end

        Process.register(self(), WebSocketHandleToFunctionRaiseTest)

        assert {io, stacktrace} = assert_test_run_failure()
        assert_received {:to, to_stacktrace_entry}
        assert_received {:frame, {:text, frame}}

        expected_message = "** (RuntimeError) boom"

        assert_test_failure_io io, expected_message
        assert_stacktrace stacktrace, [^to_stacktrace_entry | _full_stacktrace]
        assert frame == expected_message
      end

      test "when `:to` function returns invalid response" do
        defmodule WebSocketHandleToFunctionInvalidResponseTest do
          use ExUnit.Case

          test "fails" do
            _instance = TestServer.HTTP.start!(log: false)
            websocket = TestServer.HTTP.websocket()

            {:ok, websocket_handle_stacktrace_entry} =
              with_call_stacktrace_entry do
                TestServer.HTTP.websocket_handle(websocket,
                  to: fn _frame, _state -> :invalid end
                )
              end

            assert {:ok, client} = WebSocketClient.start_link(TestServer.HTTP.url())
            assert WebSocketClient.send_frame(client, {:text, "ping"}) == :ok
            assert {:ok, frame} = WebSocketClient.receive_frame(client)

            send(__MODULE__, {:websocket_handle, websocket_handle_stacktrace_entry})
            send(__MODULE__, {:frame, frame})
          end
        end

        Process.register(self(), WebSocketHandleToFunctionInvalidResponseTest)

        assert {io, stacktrace} = assert_test_run_failure()
        assert_received {:websocket_handle, websocket_handle_stacktrace_entry}
        assert_received {:frame, {:text, frame}}

        expected_message =
          """
          ** (RuntimeError) expected valid callback response, got: :invalid

          Expected one of:

            - {:reply, {:text, iodata}, state}
            - {:reply, {:binary, iodata}, state}
            - {:ok, state}
          """

        assert_test_failure_io io, expected_message
        assert_stacktrace stacktrace, [^websocket_handle_stacktrace_entry]
        assert frame == expected_message
      end

      test "with `:to` function" do
        _instance = TestServer.HTTP.start!(log: false)
        websocket = TestServer.HTTP.websocket()

        TestServer.HTTP.websocket_handle(websocket,
          to: fn {:text, _any}, state -> {:reply, {:text, "function called"}, state} end
        )

        assert {:ok, client} = WebSocketClient.start_link(TestServer.HTTP.url())
        assert WebSocketClient.send_frame(client, {:text, "ping"}) == :ok
        assert {:ok, frame} = WebSocketClient.receive_frame(client)
        assert frame == {:text, "function called"}
      end
    end

    describe "websocket_send/2" do
      test "with stopped instance" do
        websocket = TestServer.HTTP.websocket()
        {instance, _websocket_ref} = websocket

        {:ok, stop_stacktrace_entry} =
          with_call_stacktrace_entry do
            TestServer.HTTP.stop()
          end

        assert_raise_at_call RuntimeError,
                             """
                             expected #{TestServer.format_instance(instance)} to be running, but it was stopped

                             Stopped at #{format_stacktrace_entry(stop_stacktrace_entry)}
                             """ do
          TestServer.HTTP.websocket_send(websocket)
        end
      end

      test "with invalid options" do
        websocket = TestServer.HTTP.websocket()

        assert {:ok, _client} = WebSocketClient.start_link(TestServer.HTTP.url())

        assert_raise_at_call ArgumentError,
                             ~r/unknown keys \[:invalid\] in \[invalid: :option\]/ do
          TestServer.HTTP.websocket_send(websocket, invalid: :option)
        end

        assert_raise_at_call ArgumentError,
                             "expected :to to be a 1-arity function, got: :invalid" do
          TestServer.HTTP.websocket_send(websocket, to: :invalid)
        end

        assert_raise_at_call ArgumentError,
                             ~r/expected :to to be a 1-arity function, got: #Function/ do
          TestServer.HTTP.websocket_send(websocket,
            to: fn _options, state -> {:ok, state} end
          )
        end
      end

      test "when client has not connected" do
        websocket = TestServer.HTTP.websocket()
        {instance, _websocket_ref} = websocket

        assert_raise_at_call RuntimeError,
                             "cannot send to websocket on #{TestServer.format_instance(instance)} because no client has connected to it" do
          TestServer.HTTP.websocket_send(websocket)
        end

        TestServer.HTTP.stop()
      end

      test "when websocket doesn't exist" do
        instance = TestServer.HTTP.start!()
        websocket_ref = make_ref()
        websocket = {instance, websocket_ref}

        assert_raise_at_call RuntimeError,
                             "expected #{TestServer.format_instance(instance)} to have a websocket registered under #{inspect(websocket_ref)}" do
          TestServer.HTTP.websocket_send(websocket)
        end
      end

      test "when client has disconnected" do
        websocket = TestServer.HTTP.websocket()
        {instance, _websocket_ref} = websocket

        assert {:ok, client} = WebSocketClient.start_link(TestServer.HTTP.url())
        assert [%{owner: owner_pid}] = TestServer.HTTP.Instance.websockets(instance)
        assert monitor = Process.monitor(owner_pid)
        assert WebSocketClient.close(client) == :ok
        assert_receive {:DOWN, ^monitor, :process, ^owner_pid, _reason}

        assert_raise_at_call RuntimeError,
                             "cannot send to websocket on #{TestServer.format_instance(instance)} because the client has disconnected" do
          TestServer.HTTP.websocket_send(websocket)
        end
      end

      test "sends" do
        websocket = TestServer.HTTP.websocket()

        assert {:ok, client} = WebSocketClient.start_link(TestServer.HTTP.url())

        TestServer.HTTP.websocket_send(websocket)

        assert WebSocketClient.receive_frame(client) == {:ok, {:text, "ping"}}
      end

      test "when `:to` function raises exception" do
        defmodule WebSocketSendToFunctionRaiseTest do
          use ExUnit.Case

          test "fails" do
            _instance = TestServer.HTTP.start!(log: false)
            websocket = TestServer.HTTP.websocket()

            assert {:ok, client} = WebSocketClient.start_link(TestServer.HTTP.url())

            {to, to_stacktrace_entry} =
              with_call_stacktrace_entry do
                fn _state -> raise "boom" end
              end

            TestServer.HTTP.websocket_send(websocket, to: to)

            assert {:ok, frame} = WebSocketClient.receive_frame(client)

            send(__MODULE__, {:to, to_stacktrace_entry})
            send(__MODULE__, {:frame, frame})
          end
        end

        Process.register(self(), WebSocketSendToFunctionRaiseTest)

        assert {io, stacktrace} = assert_test_run_failure()
        assert_received {:to, to_stacktrace_entry}
        assert_received {:frame, {:text, message}}

        expected_message = "** (RuntimeError) boom"

        assert_test_failure_io io, expected_message
        assert_stacktrace stacktrace, [^to_stacktrace_entry | _full_stacktrace]
        assert message == expected_message
      end

      test "when `:to` function returns an invalid response" do
        defmodule WebSocketSendToInvalidResponseTest do
          use ExUnit.Case

          test "fails" do
            _instance = TestServer.HTTP.start!(log: false)
            websocket = TestServer.HTTP.websocket()

            assert {:ok, client} = WebSocketClient.start_link(TestServer.HTTP.url())

            {:ok, websocket_send_stacktrace_entry} =
              with_call_stacktrace_entry do
                TestServer.HTTP.websocket_send(websocket, to: fn _state -> :invalid end)
              end

            assert {:ok, frame} = WebSocketClient.receive_frame(client)

            send(__MODULE__, {:websocket_send, websocket_send_stacktrace_entry})
            send(__MODULE__, {:frame, frame})
          end
        end

        Process.register(self(), WebSocketSendToInvalidResponseTest)

        assert {io, stacktrace} = assert_test_run_failure()
        assert_received {:websocket_send, websocket_send_stacktrace_entry}
        assert_received {:frame, {:text, frame}}

        expected_message =
          """
          ** (RuntimeError) expected valid callback response, got: :invalid

          Expected one of:

            - {:reply, {:text, iodata}, state}
            - {:reply, {:binary, iodata}, state}
            - {:ok, state}
          """

        assert_test_failure_io io, expected_message
        assert_stacktrace stacktrace, [^websocket_send_stacktrace_entry]
        assert frame == expected_message
      end

      test "when `:to` function returns `{:reply, frame, state}` with invalid frame" do
        defmodule WebSocketSendToInvalidFrameTest do
          use ExUnit.Case

          test "fails" do
            _instance = TestServer.HTTP.start!(log: false)
            websocket = TestServer.HTTP.websocket()

            assert {:ok, client} = WebSocketClient.start_link(TestServer.HTTP.url())

            {:ok, websocket_send_stacktrace_entry} =
              with_call_stacktrace_entry do
                TestServer.HTTP.websocket_send(websocket,
                  to: fn state -> {:reply, :invalid, state} end
                )
              end

            assert {:ok, frame} = WebSocketClient.receive_frame(client)

            send(__MODULE__, {:websocket_send, websocket_send_stacktrace_entry})
            send(__MODULE__, {:frame, frame})
          end
        end

        Process.register(self(), WebSocketSendToInvalidFrameTest)

        assert {io, stacktrace} = assert_test_run_failure()
        assert_received {:frame, {:text, frame}}
        assert_received {:websocket_send, websocket_send_stacktrace_entry}

        expected_message =
          """
          ** (RuntimeError) expected valid callback response, got: {:reply, :invalid, %{}}

          Expected one of:

            - {:reply, {:text, iodata}, state}
            - {:reply, {:binary, iodata}, state}
            - {:ok, state}
          """

        assert_test_failure_io io, expected_message
        assert_stacktrace stacktrace, [^websocket_send_stacktrace_entry]
        assert frame == expected_message
      end

      test "when `:to` function returns `{:reply, {:text, text}, state}`" do
        websocket = TestServer.HTTP.websocket()

        assert {:ok, client} = WebSocketClient.start_link(TestServer.HTTP.url())

        TestServer.HTTP.websocket_send(websocket,
          to: fn state ->
            {:reply, {:text, "pong"}, state}
          end
        )

        assert WebSocketClient.receive_frame(client) == {:ok, {:text, "pong"}}
      end

      test "when `:to` function returns `{:reply, {:binary, binary}, state}`" do
        websocket = TestServer.HTTP.websocket()

        assert {:ok, client} = WebSocketClient.start_link(TestServer.HTTP.url())

        TestServer.HTTP.websocket_send(websocket,
          to: fn state ->
            {:reply, {:binary, "pong"}, state}
          end
        )

        assert WebSocketClient.receive_frame(client) == {:ok, {:binary, "pong"}}
      end

      test "when `:to` function returns `{:ok, state}`" do
        websocket = TestServer.HTTP.websocket()

        assert {:ok, client} = WebSocketClient.start_link(TestServer.HTTP.url())

        TestServer.HTTP.websocket_send(websocket,
          to: fn state -> {:ok, Map.put(state, :a, 1)} end
        )

        TestServer.HTTP.websocket_send(websocket,
          to: fn state -> {:reply, {:text, inspect(state)}, state} end
        )

        assert WebSocketClient.receive_frame(client) == {:ok, {:text, inspect(%{a: 1})}}
      end
    end
  end

  defp tls_options(cacerts) do
    [
      verify: :verify_peer,
      cacerts: cacerts,
      customize_hostname_check: [
        match_fun: :public_key.pkix_verify_hostname_match_fun(:https)
      ],
      log_level: :warning
    ]
  end

  defmodule HTTPClient do
    def fetch(url, options \\ []) do
      protocol = Keyword.get(options, :protocol, :http1)
      options = Keyword.delete(options, :protocol)

      case protocol do
        :http2 -> do_http2_request(url, options)
        :http1 -> do_http1_request(url, options)
      end
    end

    defp do_http1_request(url, options) do
      url = String.to_charlist(url)

      headers =
        options
        |> Keyword.get(:headers, [])
        |> Enum.map(fn {name, value} ->
          {String.to_charlist(name), String.to_charlist(value)}
        end)

      content_type =
        Enum.find_value(headers, ~c"plain/text", fn
          {~c"content-type", value} -> value
          _ -> nil
        end)

      body = options |> Keyword.get(:body, "OK") |> String.to_charlist()

      options
      |> Keyword.get(:method, :get)
      |> case do
        :post -> {:post, {url, headers, content_type, body}}
        :get -> {:get, {url, headers}}
      end
      |> then(fn {method, request} ->
        httpc_options = Keyword.take(options, [:ssl])

        :httpc.set_options(ipfamily: Keyword.get(options, :ipfamily, :inet))
        :httpc.request(method, request, httpc_options, [])
      end)
      |> case do
        {:ok, {{_, 200, _}, _headers, body}} ->
          {:ok, IO.iodata_to_binary(body)}

        {:ok, {{_, status, _}, _headers, body}} ->
          {:error, %{status: status, body: IO.iodata_to_binary(body)}}

        {:error, reason} ->
          {:error, reason}
      end
    end

    if System.get_env("HTTP_SERVER") == "Httpd" do
      defp do_http2_request(_url, _options) do
        {:error, :http2_not_supported}
      end
    else
      defp do_http2_request(url, options) do
        pools = %{
          default: [
            protocols: [:http2],
            conn_opts: [transport_opts: [cacerts: TestServer.HTTP.cacerts()]]
          ]
        }

        unless Process.whereis(__MODULE__.Finch) do
          {:ok, _pid} = Finch.start_link(name: __MODULE__.Finch, pools: pools)
        end

        headers = Keyword.get(options, :headers, [])
        body = Keyword.get(options, :body, nil)

        options
        |> Keyword.get(:method, :get)
        |> Finch.build(url, headers, body)
        |> Finch.request(__MODULE__.Finch)
        |> case do
          {:ok, %{status: 200, body: body}} ->
            {:ok, body}

          {:ok, %{status: status, body: body}} ->
            {:error, %{status: status, body: body}}

          {:error, %Finch.Error{reason: :pool_not_available}} ->
            :timer.sleep(10)

            do_http2_request(url, options)

          {:error, reason} ->
            {:error, reason}
        end
      end
    end
  end

  defmodule WebSocketClient do
    use WebSockex

    def start_link(url) do
      WebSockex.start_link(url, __MODULE__, self())
    end

    def handle_connect(_conn, caller) do
      {:ok, caller}
    end

    def handle_frame(frame, caller) do
      send(caller, {__MODULE__, self(), frame})

      {:ok, caller}
    end

    def handle_cast(:close, state) do
      {:close, {1_000, "Bye"}, state}
    end

    def handle_pong(frame, caller) do
      send(caller, {__MODULE__, self(), frame})

      {:ok, caller}
    end

    def send_frame(client, frame) do
      WebSockex.send_frame(client, frame)
    end

    def receive_frame(client) do
      receive do
        {__MODULE__, ^client, frame} -> {:ok, frame}
      after
        100 -> {:error, :timeout}
      end
    end

    def close(client) do
      WebSockex.cast(client, :close)
    end
  end
end
