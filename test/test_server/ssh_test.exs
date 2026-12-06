defmodule TestServer.SSHTest do
  use ExUnit.Case

  # Remove when Elixir 1.15 is no longer supported.
  # Most of the tests rely on SSH startup without configured authentication.
  @moduletag :skip_on_otp_24

  doctest TestServer.SSH

  import TestServer.TestHelper
  import ExUnit.CaptureLog

  alias __MODULE__.SSHClient

  # Remove when Elixir 1.18 is required
  if Version.match?(System.version(), "< 1.18.0") do
    setup do
      {:ok, test_pid: self()}
    end
  end

  describe "start/1" do
    # Remove tag when Elixir 1.15 is no longer supported.
    @tag skip_on_otp_24: false
    test "with invalid options" do
      assert_raise_at_call ArgumentError,
                           ~r/unknown keys \[:invalid\] in \[invalid: :option\]/ do
        TestServer.SSH.start(invalid: :option)
      end
    end

    # Remove tag when Elixir 1.15 is no longer supported.
    @tag skip_on_otp_24: false
    test "with invalid `:port` option" do
      assert_raise_at_call ArgumentError,
                           "expected :port to be an integer from 0 to 65535, got: :invalid" do
        TestServer.SSH.start(port: :invalid)
      end
    end

    # Remove tag when Elixir 1.15 is no longer supported.
    @tag skip_on_otp_24: false
    test "with invalid `:ip` option" do
      assert_raise_at_call ArgumentError,
                           "expected :ip to be an IP tuple, :any, or :loopback, got: :invalid" do
        TestServer.SSH.start(ip: :invalid)
      end
    end

    # Remove tag when Elixir 1.15 is no longer supported.
    @tag skip_on_otp_24: false
    test "with invalid `:ipfamily` option" do
      assert_raise_at_call ArgumentError,
                           "expected :ipfamily to be one of :inet or :inet6, got: :invalid" do
        TestServer.SSH.start(ipfamily: :invalid)
      end
    end

    # Remove tag when Elixir 1.15 is no longer supported.
    @tag skip_on_otp_24: false
    test "with invalid `:host_keys` option" do
      assert_raise_at_call ArgumentError,
                           "expected :host_keys to be a 2-arity function or a list, got: :invalid" do
        TestServer.SSH.start(host_keys: :invalid)
      end

      host_keys_fn = fn _algorithm -> {:ok, ~c"host key"} end

      assert_raise_at_call ArgumentError,
                           "expected :host_keys to be a 2-arity function or a list, got: #{inspect(host_keys_fn)}" do
        TestServer.SSH.start(host_keys: host_keys_fn)
      end

      assert_raise_at_call ArgumentError,
                           "expected :host_keys to contain supported private keys, got: :invalid" do
        TestServer.SSH.start(host_keys: [:invalid])
      end
    end

    # Remove tag when Elixir 1.15 is no longer supported.
    @tag skip_on_otp_24: false
    test "with invalid `:auth_keys` option" do
      assert_raise_at_call ArgumentError,
                           "expected :auth_keys to be a 3-arity function or a list, got: :invalid" do
        TestServer.SSH.start(auth_keys: :invalid)
      end

      auth_keys_fn = fn _user, _algorithm -> {:ok, true} end

      assert_raise_at_call ArgumentError,
                           "expected :auth_keys to be a 3-arity function or a list, got: #{inspect(auth_keys_fn)}" do
        TestServer.SSH.start(auth_keys: auth_keys_fn)
      end
    end

    test "with invalid `:subsystems` option" do
      assert_raise_at_call ArgumentError,
                           "expected :subsystems to be a list, got: :invalid" do
        TestServer.SSH.start(subsystems: :invalid)
      end

      assert_raise_at_call ArgumentError,
                           "expected :subsystems to be a list of non-empty strings, got: [:invalid]" do
        TestServer.SSH.start(subsystems: [:invalid])
      end
    end

    # Remove tag when Elixir 1.15 is no longer supported.
    @tag skip_on_otp_24: false
    test "with invalid `daemon: [log_level: ...]` option" do
      assert_raise_at_call ArgumentError,
                           "expected :log_level in :daemon to be one of :emergency, :alert, :critical, :error, :warning, :notice, :info, :debug, :none, :all, got: :invalid" do
        TestServer.SSH.start(daemon: [log_level: :invalid])
      end
    end

    test "with start error" do
      instance = TestServer.SSH.start!()
      {_ip, port} = TestServer.SSH.address(instance)

      assert {:error, :eaddrinuse} = TestServer.SSH.start(port: port)
    end

    test "when multiple instances are running" do
      instance_1 = TestServer.SSH.start!()
      instance_2 = TestServer.SSH.start!()

      refute instance_1 == instance_2

      {_, port_1} = TestServer.SSH.address(instance_1)
      {_, port_2} = TestServer.SSH.address(instance_2)

      refute port_1 == port_2
    end

    test "with `:ip` option" do
      instance = TestServer.SSH.start!(ip: {0, 0, 0, 0})

      {:ok, conn} = SSHClient.connect(TestServer.SSH.address())
      assert daemon = instance |> TestServer.SSH.Instance.options() |> Keyword.fetch!(:daemon)
      assert {:ok, info} = :ssh.daemon_info(daemon)
      assert info[:ip] == {0, 0, 0, 0}
      assert {ip, _port} = SSHClient.sockname(conn)
      assert ip == {127, 0, 0, 1}
    end

    test "with `ipfamily: :inet6` option" do
      instance = TestServer.SSH.start!(ipfamily: :inet6)
      daemon = instance |> TestServer.SSH.Instance.options() |> Keyword.fetch!(:daemon)
      _channel = TestServer.SSH.channel(instance)
      {:ok, daemon_info} = :ssh.daemon_info(daemon)

      assert Keyword.fetch!(daemon_info, :ip) == {0, 0, 0, 0, 0, 0, 0, 1}
      assert {:ok, conn} = SSHClient.connect(TestServer.SSH.address(), inet6: true)
      assert {ip, _port} = SSHClient.sockname(conn)
      assert ip == {0, 0, 0, 0, 0, 0, 0, 1}

      :ok = TestServer.SSH.handle()

      assert {:ok, channel_id} = SSHClient.session_channel(conn)
      assert {:ok, conn, channel_id} = SSHClient.open_shell(conn, channel_id)
      assert SSHClient.send(conn, channel_id, "ping") == :ok
      assert SSHClient.receive_data(conn, channel_id) == {:ok, "ping"}
    end

    test "with `:host_keys` option list" do
      host_key_1 = :public_key.generate_key({:rsa, 2048, 65_537})
      host_key_2 = :public_key.generate_key({:namedCurve, :secp521r1})
      other_host_key = :public_key.generate_key({:rsa, 2048, 65_537})
      other_host_key_fingerprint = SSHClient.hostkey_fingerprint(other_host_key)

      TestServer.SSH.start!(host_keys: [host_key_1, host_key_2])

      [host_key_1_fingerprint, host_key_2_fingerprint] =
        Enum.map(TestServer.SSH.host_keys(), & &1.fingerprint)

      assert capture_log(fn ->
               assert SSHClient.connect(
                        TestServer.SSH.address(),
                        silently_accept_hosts: fn _peer, fingerprint ->
                          fingerprint == other_host_key_fingerprint
                        end
                      ) == {:error, "Key exchange failed"}
             end) =~ "Key exchange failed"

      assert {:ok, _conn} =
               SSHClient.connect(
                 TestServer.SSH.address(),
                 silently_accept_hosts: fn _peer, fingerprint ->
                   fingerprint == host_key_2_fingerprint
                 end
               )

      assert {:ok, _conn} =
               SSHClient.connect(
                 TestServer.SSH.address(),
                 silently_accept_hosts: fn _peer, fingerprint ->
                   fingerprint == host_key_1_fingerprint
                 end
               )
    end

    test "with `:host_keys` option function" do
      host_key = :public_key.generate_key({:rsa, 2_048, 65_537})
      hostkey_fingerprint = SSHClient.hostkey_fingerprint(host_key)

      other_host_key = :public_key.generate_key({:rsa, 2_048, 65_537})
      other_host_key_fingerprint = SSHClient.hostkey_fingerprint(other_host_key)

      TestServer.SSH.start!(
        host_keys: fn _algorithm, _daemon_options ->
          {:ok, host_key}
        end
      )

      assert capture_log(fn ->
               assert {:error, "Key exchange failed"} =
                        SSHClient.connect(TestServer.SSH.address(),
                          silently_accept_hosts: fn _peer, fingerprint ->
                            fingerprint == other_host_key_fingerprint
                          end
                        )
             end) =~ "Verify host key: {error,fingerprint_check_failed}"

      assert capture_log(fn ->
               assert {:error, "Key exchange failed"} =
                        SSHClient.connect(TestServer.SSH.address(),
                          preferred_algorithms: [public_key: [:"ecdsa-sha2-nistp521"]]
                        )
             end) =~ "No common key algorithm"

      assert {:ok, _conn} =
               SSHClient.connect(TestServer.SSH.address(),
                 silently_accept_hosts: fn _peer, fingerprint ->
                   fingerprint == hostkey_fingerprint
                 end
               )
    end

    for algorithm <- ~w(
        rsa-sha2-256
        rsa-sha2-512
        ecdsa-sha2-nistp256
        ecdsa-sha2-nistp384
        ecdsa-sha2-nistp521
        ssh-ed25519
        ssh-ed448
      )a do
      test "with default `:host_keys` option using #{algorithm} algorithm" do
        TestServer.SSH.start!()

        assert capture_log(fn ->
                 assert {:error, "Key exchange failed"} =
                          SSHClient.connect(
                            TestServer.SSH.address(),
                            preferred_algorithms: [public_key: [:"ssh-dss"]]
                          )
               end) =~ "Key exchange failed"

        {:ok, conn} =
          SSHClient.connect(
            TestServer.SSH.address(),
            preferred_algorithms: [public_key: [unquote(algorithm)]]
          )

        {:algorithms, algs} = :ssh.connection_info(conn, :algorithms)

        assert Keyword.fetch!(algs, :hkey) == unquote(algorithm)
      end
    end

    # Remove tag when Elixir 1.15 is no longer supported.
    @tag skip_on_otp_24: false
    test "with `:auth_keys` option list", context do
      {:RSAPrivateKey, _, mod, exp, _, _, _, _, _, _, _} =
        auth_key_1 = :public_key.generate_key({:rsa, 2048, 65_537})

      auth_key_1_public_key = {:RSAPublicKey, mod, exp}

      {:ECPrivateKey, _, _, oid, public_key, _} =
        auth_key_2 = :public_key.generate_key({:namedCurve, :secp256r1})

      auth_key_2_public_key = {{:ECPoint, public_key}, oid}
      user_dir = write_user_dir_pem!(context, auth_key_2)
      client_options = [user_dir: user_dir, auth_methods: "publickey"]

      TestServer.SSH.start!(
        auth_keys: [
          {nil, auth_key_1_public_key},
          {"user", auth_key_2_public_key}
        ]
      )

      assert capture_log(fn ->
               assert {:error, "Unable to connect using the available authentication methods"} =
                        SSHClient.connect(TestServer.SSH.address(),
                          user: "test",
                          password: "test",
                          auth_methods: "password"
                        )
             end) =~ "User auth failed for: \"test\""

      assert capture_log(fn ->
               assert {:error, "Unable to connect using the available authentication methods"} =
                        SSHClient.connect(
                          TestServer.SSH.address(),
                          Keyword.put(client_options, :user, "other")
                        )
             end) =~ "User auth failed for: \"other\""

      assert {:ok, _conn} =
               SSHClient.connect(
                 TestServer.SSH.address(),
                 Keyword.put(client_options, :user, "user")
               )

      write_user_dir_pem!(context, auth_key_1)

      assert {:ok, _conn} =
               SSHClient.connect(
                 TestServer.SSH.address(),
                 Keyword.put(client_options, :user, "other")
               )
    end

    # Remove tag when Elixir 1.15 is no longer supported.
    @tag skip_on_otp_24: false
    test "with `:auth_keys` option function", context do
      {:RSAPrivateKey, _, mod, exp, _, _, _, _, _, _, _} =
        auth_key = :public_key.generate_key({:rsa, 2048, 65_537})

      auth_key_public = {:RSAPublicKey, mod, exp}
      user_dir = write_user_dir_pem!(context, auth_key)
      client_options = [user_dir: user_dir, auth_methods: "publickey"]

      TestServer.SSH.start!(
        auth_keys: fn public_key, user, _daemon_options ->
          user == ~c"user" and public_key == auth_key_public
        end
      )

      assert capture_log(fn ->
               assert {:error, "Unable to connect using the available authentication methods"} =
                        SSHClient.connect(
                          TestServer.SSH.address(),
                          Keyword.put(client_options, :user, "other")
                        )
             end) =~ "User auth failed for: \"other\""

      assert {:ok, _conn} =
               SSHClient.connect(
                 TestServer.SSH.address(),
                 Keyword.put(client_options, :user, "user")
               )
    end

    # Remove tag when Elixir 1.15 is no longer supported.
    @tag skip_on_otp_24: false
    test "with `:user_passwords` option" do
      TestServer.SSH.start!(user_passwords: [{"user", "pass"}])

      assert capture_log(fn ->
               assert SSHClient.connect(
                        TestServer.SSH.address(),
                        user: "user",
                        password: "invalid"
                      ) ==
                        {:error, "Unable to connect using the available authentication methods"}
             end) =~ "Unable to connect using the available authentication methods"

      assert capture_log(fn ->
               assert SSHClient.connect(
                        TestServer.SSH.address(),
                        user: "other",
                        password: "pass"
                      ) ==
                        {:error, "Unable to connect using the available authentication methods"}
             end) =~ "Unable to connect using the available authentication methods"

      assert {:ok, _conn} =
               SSHClient.connect(
                 TestServer.SSH.address(),
                 user: "user",
                 password: "pass",
                 auth_methods: "password"
               )
    end

    test "with `:no_auth_needed` option" do
      TestServer.SSH.start!(no_auth_needed: true)

      assert {:ok, _conn} = SSHClient.connect(TestServer.SSH.address())
    end

    # Remove when Elixir 1.15 is no longer supported.
    if System.otp_release() == "24" do
      @tag skip_on_otp_24: false
      test "on OTP 24" do
        assert_raise_at_call ArgumentError,
                             """
                             expected :no_auth_needed to be false

                             OTP 24 requires SSH authentication. Configure :auth_keys or :user_passwords and omit :no_auth_needed.
                             """ do
          TestServer.SSH.start()
        end
      end
    end

    test "with `:subsystems` option" do
      TestServer.SSH.start!(subsystems: ["example"])
      TestServer.SSH.handle(to: fn _frame, state -> {:reply, state.subsystem, state} end)

      assert {:ok, conn} = SSHClient.connect(TestServer.SSH.address())
      assert SSHClient.subsystem(conn, "invalid") == {:error, :failure}
      assert {:ok, channel_id} = SSHClient.subsystem(conn, "example")
      assert SSHClient.send(conn, channel_id, "ping") == :ok
      assert SSHClient.receive_data(conn, channel_id) == {:ok, "example"}
      assert SSHClient.close(conn, channel_id) == :ok
    end

    test "with `:daemon` option" do
      instance =
        TestServer.SSH.start!(daemon: [:inet6, ip: {0, 0, 0, 0, 0, 0, 0, 0}, max_sessions: 2])

      assert daemon = instance |> TestServer.SSH.Instance.options() |> Keyword.fetch!(:daemon)
      assert {:ok, info} = :ssh.daemon_info(daemon)
      assert info[:ip] == {0, 0, 0, 0, 0, 0, 0, 0}
      assert {:ok, _conn} = SSHClient.connect(TestServer.SSH.address(), inet6: true)
      assert {:ok, _conn} = SSHClient.connect(TestServer.SSH.address(), inet6: true)

      assert {:error, "Connection closed"} =
               SSHClient.connect(TestServer.SSH.address(), inet6: true)
    end

    test "with `daemon: [log_level: :none]` option" do
      TestServer.SSH.start!(daemon: [log_level: :none])

      assert capture_log(fn ->
               assert {:ok, _conn} = SSHClient.connect(TestServer.SSH.address())
             end) == ""
    end

    test "with `daemon: [log_level: :all]` option" do
      TestServer.SSH.start!(daemon: [log_level: :all])

      assert capture_log(fn ->
               assert {:ok, _conn} = SSHClient.connect(TestServer.SSH.address())
             end) =~ "server will use strict KEX ordering"
    end

    test "with `daemon: [log_level: :debug]` option" do
      TestServer.SSH.start!(daemon: [log_level: :debug])

      assert capture_log(fn ->
               assert {:ok, _conn} = SSHClient.connect(TestServer.SSH.address())
             end) =~ "server will use strict KEX ordering"
    end

    test "with `daemon: [log_level: :info]` option" do
      TestServer.SSH.start!(daemon: [log_level: :info])

      assert capture_log(fn ->
               assert {:ok, _conn} = SSHClient.connect(TestServer.SSH.address())
             end) == ""
    end

    test "when test ends" do
      defmodule StartEndTest do
        use ExUnit.Case

        test "succeeds" do
          instance = TestServer.SSH.start!()
          {TestServer.SSH, instance_pid} = instance
          options = TestServer.SSH.Instance.options(instance)
          ip = Keyword.fetch!(options, :ip)
          port = Keyword.fetch!(options, :port)
          daemon_pid = Keyword.fetch!(options, :daemon)

          assert {:error, :eaddrinuse} = :gen_tcp.listen(port, ip: ip)

          send(__MODULE__, {:server, instance_pid, daemon_pid})
        end
      end

      Process.register(self(), StartEndTest)

      assert_test_run_success()
      assert_received {:server, instance_pid, daemon_pid}
      refute Process.alive?(instance_pid)
      refute Process.alive?(daemon_pid)
    end

    test "when instance exits" do
      defmodule StartInstanceCrashTest do
        use ExUnit.Case

        test "fails" do
          {instance, start_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.SSH.start!()
            end

          {TestServer.SSH, instance_pid} = instance
          options = TestServer.SSH.Instance.options(instance)
          daemon_pid = Keyword.fetch!(options, :daemon)
          monitor = Process.monitor(daemon_pid)

          assert Process.exit(instance_pid, :shutdown)
          assert_receive {:DOWN, ^monitor, :process, ^daemon_pid, _reason}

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
                          {TestServer.SSH, :start, 1, _},
                          {TestServer.SSH, :start!, 1, _},
                          ^start_stacktrace_entry
                        ]
    end

    test "when daemon exits" do
      defmodule StartDaemonCrashTest do
        use ExUnit.Case

        test "fails" do
          {instance, start_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.SSH.start!()
            end

          {TestServer.SSH, instance_pid} = instance
          monitor = Process.monitor(instance_pid)
          _ = Process.info(instance_pid, :monitored_by)
          options = TestServer.SSH.Instance.options(instance)
          daemon_pid = Keyword.fetch!(options, :daemon)

          assert Process.exit(daemon_pid, :kill)
          assert_receive {:DOWN, ^monitor, :process, ^instance_pid, _reason}

          send(__MODULE__, {:instance, instance})
          send(__MODULE__, {:start, start_stacktrace_entry})
        end
      end

      Process.register(self(), StartDaemonCrashTest)

      assert {{io, stacktrace}, _log} = with_log(fn -> assert_test_run_failure() end)
      assert_received {:instance, instance}
      assert_received {:start, start_stacktrace_entry}

      assert_test_failure_io io,
                             """
                             ** (RuntimeError) expected #{TestServer.format_instance(instance)} to be running, but it exited

                             shutdown: :killed
                             """

      assert_stacktrace stacktrace,
                        [
                          {TestServer.SSH, :start, 1, _},
                          {TestServer.SSH, :start!, 1, _},
                          ^start_stacktrace_entry
                        ]
    end
  end

  defp write_user_dir_pem!(context, key) do
    test_name =
      context.test
      |> to_string()
      |> String.replace(~r/[^a-zA-Z0-9_-]+/, "-")

    base_name =
      case key do
        {:RSAPrivateKey, _, _, _, _, _, _, _, _, _, _} -> "id_rsa"
        {:ECPrivateKey, _, _, _, _, _} -> "id_ecdsa"
      end

    path = Path.join([System.tmp_dir!(), to_string(context.module), test_name])

    File.rm_rf!(path)
    File.mkdir_p!(path)

    SSHClient.write_user_dir_pem!(key, base_name, path)
  end

  describe "start!/1" do
    test "returns instance" do
      assert {TestServer.SSH, instance_pid} = TestServer.SSH.start!()
      assert is_pid(instance_pid)
    end

    # Remove tag when Elixir 1.15 is no longer supported.
    @tag skip_on_otp_24: false
    test "when start fails due to server option validation" do
      assert_raise_at_call ArgumentError do
        TestServer.SSH.start!(port: :invalid)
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
                             expected TestServer.SSH instance#{unquote(text)} to start

                             :badarg
                             """ do
          TestServer.SSH.start!(ip: unquote(Macro.escape(ip)), daemon: [invalid: 1])
        end
      end

      test "when start fails with `ip: #{inspect(ip)}` and `:port`" do
        instance = TestServer.SSH.start!(ip: unquote(Macro.escape(ip)))
        port = instance |> TestServer.SSH.Instance.options() |> Keyword.fetch!(:port)

        assert_raise_at_call RuntimeError,
                             """
                             expected TestServer.SSH instance#{unquote(text_port)}#{port} to start

                             :eaddrinuse
                             """ do
          TestServer.SSH.start!(port: port, ip: unquote(Macro.escape(ip)))
        end
      end
    end
  end

  describe "stop/1" do
    # Remove tag when Elixir 1.15 is no longer supported.
    @tag skip_on_otp_24: false
    test "when no instance running" do
      assert_raise_at_call RuntimeError,
                           "expected TestServer.SSH.Instance to be running" do
        TestServer.SSH.stop()
      end
    end

    test "with stopped instance" do
      instance = TestServer.SSH.start!()

      {:ok, stop_stacktrace_entry} =
        with_call_stacktrace_entry do
          TestServer.SSH.stop()
        end

      assert_raise_at_call RuntimeError,
                           """
                           expected #{TestServer.format_instance(instance)} to be running, but it was stopped

                           Stopped at #{format_stacktrace_entry(stop_stacktrace_entry)}
                           """ do
        TestServer.SSH.stop(instance)
      end
    end

    test "when multiple instances are running" do
      {{:ok, instance_1}, start_stacktrace_entry_1} =
        with_call_stacktrace_entry do
          TestServer.SSH.start()
        end

      {{:ok, instance_2}, start_stacktrace_entry_2} =
        with_call_stacktrace_entry do
          TestServer.SSH.start()
        end

      assert_raise_at_call RuntimeError,
                           """
                           expected exactly one instance to be running, got 2

                           Pass the instance to #{format_mfa(TestServer.SSH, :stop, 1)} when running multiple instances.

                           The following instances are currently running:

                             #1: #{TestServer.format_instance(instance_1)}
                                 started at #{format_stacktrace_entry(start_stacktrace_entry_1)}

                             #2: #{TestServer.format_instance(instance_2)}
                                 started at #{format_stacktrace_entry(start_stacktrace_entry_2)}
                           """ do
        TestServer.SSH.stop()
      end

      assert TestServer.SSH.stop(instance_1) == :ok
      assert TestServer.SSH.stop() == :ok
    end

    test "stops" do
      instance = TestServer.SSH.start!()
      {TestServer.SSH, instance_pid} = instance
      address = TestServer.SSH.address()

      assert TestServer.SSH.stop() == :ok
      refute Process.alive?(instance_pid)
      assert {:error, reason} = SSHClient.connect(address)
      assert reason in [:econnrefused, :econnreset]
    end
  end

  describe "address/2" do
    # Remove tag when Elixir 1.15 is no longer supported.
    @tag skip_on_otp_24: false
    test "when no instance running" do
      assert_raise_at_call RuntimeError,
                           "expected TestServer.SSH.Instance to be running" do
        TestServer.SSH.address()
      end
    end

    test "with stopped instance" do
      instance = TestServer.SSH.start!()

      {:ok, stop_stacktrace_entry} =
        with_call_stacktrace_entry do
          TestServer.SSH.stop()
        end

      assert_raise_at_call RuntimeError,
                           """
                           expected #{TestServer.format_instance(instance)} to be running, but it was stopped

                           Stopped at #{format_stacktrace_entry(stop_stacktrace_entry)}
                           """ do
        TestServer.SSH.address(instance)
      end
    end

    test "when multiple instances are running" do
      {instance_1, start_stacktrace_entry_1} =
        with_call_stacktrace_entry do
          TestServer.SSH.start!()
        end

      {instance_2, start_stacktrace_entry_2} =
        with_call_stacktrace_entry do
          TestServer.SSH.start!()
        end

      assert_raise_at_call RuntimeError,
                           """
                           expected exactly one instance to be running, got 2

                           Pass the instance to #{format_mfa(TestServer.SSH, :address, 2)} when running multiple instances.

                           The following instances are currently running:

                             #1: #{TestServer.format_instance(instance_1)}
                                 started at #{format_stacktrace_entry(start_stacktrace_entry_1)}

                             #2: #{TestServer.format_instance(instance_2)}
                                 started at #{format_stacktrace_entry(start_stacktrace_entry_2)}
                           """ do
        TestServer.SSH.address()
      end

      refute TestServer.SSH.address(instance_1) == TestServer.SSH.address(instance_2)
    end

    test "with invalid options" do
      TestServer.SSH.start!()

      assert_raise_at_call ArgumentError,
                           ~r/unknown keys \[:ip\] in \[ip: \{127, 0, 0, 2\}\]/ do
        TestServer.SSH.address(ip: {127, 0, 0, 2})
      end
    end

    test "with invalid `:host` option" do
      TestServer.SSH.start!()

      assert_raise_at_call ArgumentError,
                           "expected :host to be a binary, got: :invalid" do
        TestServer.SSH.address(host: :invalid)
      end
    end

    test "returns" do
      instance = TestServer.SSH.start!()
      port = instance |> TestServer.SSH.Instance.options() |> Keyword.fetch!(:port)

      assert TestServer.SSH.address() == {"localhost", port}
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
        instance = TestServer.SSH.start!(options)
        :ok = TestServer.SSH.handle()
        ip = instance |> TestServer.SSH.Instance.options() |> Keyword.fetch!(:ip)

        address = TestServer.SSH.address(host: "example.test")

        assert ip == unquote(Macro.escape(bind_ip))
        assert {host, port} = address
        assert host == "example.test"
        assert host = to_charlist(host)
        assert :inet.getaddr(host, unquote(ipfamily)) == {:ok, unquote(Macro.escape(host_ip))}
        assert {:ok, conn} = SSHClient.connect(address, inet6: unquote(ipfamily) == :inet6)
        assert {:ok, channel_id} = SSHClient.session_channel(conn)
        assert SSHClient.exec(conn, channel_id, "ping") == :ok
        assert {:ok, %{data: "ping"}} = SSHClient.receive_until_closed(conn, channel_id)
        assert {_, peer_address} = SSHClient.peer(conn)
        assert peer_address == {unquote(Macro.escape(host_ip)), port}
      end
    end
  end

  describe "host_keys/1" do
    # Remove tag when Elixir 1.15 is no longer supported.
    @tag skip_on_otp_24: false
    test "when no instance running" do
      assert_raise_at_call RuntimeError,
                           "expected TestServer.SSH.Instance to be running" do
        TestServer.SSH.host_keys()
      end
    end

    test "with stopped instance" do
      instance = TestServer.SSH.start!()

      {:ok, stop_stacktrace_entry} =
        with_call_stacktrace_entry do
          TestServer.SSH.stop()
        end

      assert_raise_at_call RuntimeError,
                           """
                           expected #{TestServer.format_instance(instance)} to be running, but it was stopped

                           Stopped at #{format_stacktrace_entry(stop_stacktrace_entry)}
                           """ do
        TestServer.SSH.host_keys(instance)
      end
    end

    test "when instance running with `:host_keys` function" do
      {:ok, instance} =
        TestServer.SSH.start(
          host_keys: fn _algorithm, _daemon_options ->
            {:ok, :public_key.generate_key({:rsa, 2_048, 65_537})}
          end
        )

      assert_raise_at_call RuntimeError,
                           "expected #{TestServer.format_instance(instance)} to have host keys, but it was started with `:host_keys` option containing a function" do
        TestServer.SSH.host_keys()
      end
    end
  end

  describe "channel/2" do
    test "with stopped instance" do
      instance = TestServer.SSH.start!()

      {:ok, stop_stacktrace_entry} =
        with_call_stacktrace_entry do
          TestServer.SSH.stop()
        end

      assert_raise_at_call RuntimeError,
                           """
                           expected #{TestServer.format_instance(instance)} to be running, but it was stopped

                           Stopped at #{format_stacktrace_entry(stop_stacktrace_entry)}
                           """ do
        TestServer.SSH.channel(instance)
      end
    end

    test "when multiple instances are running" do
      {{:ok, instance_1}, start_stacktrace_entry_1} =
        with_call_stacktrace_entry do
          TestServer.SSH.start()
        end

      {{:ok, instance_2}, start_stacktrace_entry_2} =
        with_call_stacktrace_entry do
          TestServer.SSH.start()
        end

      assert_raise_at_call RuntimeError,
                           """
                           expected exactly one instance to be running, got 2

                           Pass the instance to #{format_mfa(TestServer.SSH, :channel, 2)} when running multiple instances.

                           The following instances are currently running:

                             #1: #{TestServer.format_instance(instance_1)}
                                 started at #{format_stacktrace_entry(start_stacktrace_entry_1)}

                             #2: #{TestServer.format_instance(instance_2)}
                                 started at #{format_stacktrace_entry(start_stacktrace_entry_2)}
                           """ do
        TestServer.SSH.channel()
      end

      assert TestServer.SSH.channel(instance_1, [])

      :ok = TestServer.SSH.stop(instance_1)
    end

    test "with invalid options" do
      assert_raise_at_call ArgumentError,
                           ~r/unknown keys \[:invalid\] in \[invalid: :option\]/ do
        TestServer.SSH.channel(invalid: :option)
      end

      assert_raise_at_call ArgumentError,
                           "expected :messages to be :all or a list, got: :invalid" do
        TestServer.SSH.channel(messages: :invalid)
      end

      assert_raise_at_call ArgumentError,
                           "expected :messages to contain only [:exec, :data, :env, :pty, :shell, :eof], got: [:invalid]" do
        TestServer.SSH.channel(messages: [:invalid])
      end
    end

    test "when no session channel received" do
      defmodule ChannelNoSessionChannelReceivedTest do
        use ExUnit.Case

        test "fails" do
          {_instance, start_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.SSH.start!(log: false)
            end

          {_channel, channel_stacktrace_entry_1} =
            with_call_stacktrace_entry do
              TestServer.SSH.channel()
            end

          {_channel, channel_stacktrace_entry_2} =
            with_call_stacktrace_entry do
              TestServer.SSH.channel()
            end

          assert {:ok, conn} = SSHClient.connect(TestServer.SSH.address())
          assert {:ok, _channel_id} = SSHClient.session_channel(conn)

          send(__MODULE__, {:start, start_stacktrace_entry})
          send(__MODULE__, {:channel, channel_stacktrace_entry_1})
          send(__MODULE__, {:channel, channel_stacktrace_entry_2})
        end
      end

      Process.register(self(), ChannelNoSessionChannelReceivedTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:start, start_stacktrace_entry}
      assert_received {:channel, channel_stacktrace_entry_1}
      assert_received {:channel, channel_stacktrace_entry_2}

      assert_test_failure_io io,
                             """
                             ** (RuntimeError) expected all channels to be used before the test ended

                               #1: #{format_stacktrace_entry(channel_stacktrace_entry_1)}
                               #2: #{format_stacktrace_entry(channel_stacktrace_entry_2)}
                             """

      assert_stacktrace stacktrace,
                        [
                          {TestServer.SSH, :start, 1, _},
                          {TestServer.SSH, :start!, 1, _},
                          ^start_stacktrace_entry
                        ]
    end

    test "when receiving an unexpected session channel" do
      defmodule ChannelUnexpectedSessionChannelReceivedTest do
        use ExUnit.Case

        test "fails" do
          {_instance, start_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.SSH.start!(log: false)
            end

          assert {:ok, conn} = SSHClient.connect(TestServer.SSH.address())
          assert {:ok, channel_id} = SSHClient.session_channel(conn)
          assert {:error, :closed} = SSHClient.exec(conn, channel_id, "ping")

          send(__MODULE__, {:start, start_stacktrace_entry})
        end
      end

      Process.register(self(), ChannelUnexpectedSessionChannelReceivedTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:start, start_stacktrace_entry}

      expected_message =
        """
        ** (RuntimeError) expected an available channel

        The session channel was closed because there are no available channels.
        """

      assert_test_failure_io io, expected_message

      assert_stacktrace stacktrace,
                        [
                          {TestServer.SSH, :start, 1, _},
                          {TestServer.SSH, :start!, 1, _},
                          ^start_stacktrace_entry
                        ]
    end

    test "when receiving an unexpected session channel after all channels are used" do
      defmodule ChannelUnexpectedSessionChannelReceivedAfterUsedTest do
        use ExUnit.Case

        test "fails" do
          {_instance, start_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.SSH.start!(log: false)
            end

          {:ok, handle_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.SSH.handle()
            end

          assert {:ok, conn} = SSHClient.connect(TestServer.SSH.address())
          assert {:ok, channel_id_1} = SSHClient.session_channel(conn)
          assert {:ok, channel_id_2} = SSHClient.session_channel(conn)
          assert SSHClient.exec(conn, channel_id_1, "ping") == :ok

          assert {:ok, %{data: "ping", exit_status: 0}} =
                   SSHClient.receive_until_closed(conn, channel_id_1)

          assert SSHClient.exec(conn, channel_id_2, "ping") == {:error, :closed}

          send(__MODULE__, {:start, start_stacktrace_entry})
          send(__MODULE__, {:handle, handle_stacktrace_entry})
        end
      end

      Process.register(self(), ChannelUnexpectedSessionChannelReceivedAfterUsedTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:start, start_stacktrace_entry}
      assert_received {:handle, handle_stacktrace_entry}

      assert_test_failure_io io,
                             """
                             ** (RuntimeError) expected an available channel

                             The session channel was closed because there are no available channels. The following channels were registered:

                               #1: #{format_stacktrace_entry(handle_stacktrace_entry)}
                             """

      assert_stacktrace stacktrace,
                        [
                          {TestServer.SSH, :start, 1, _},
                          {TestServer.SSH, :start!, 1, _},
                          ^start_stacktrace_entry
                        ]
    end

    test "with multiple channels" do
      channel_1 = TestServer.SSH.channel()
      channel_2 = TestServer.SSH.channel()

      TestServer.SSH.handle(channel_1, to: fn _data, state -> {:reply, "channel 1", state} end)
      TestServer.SSH.handle(channel_2, to: fn _data, state -> {:reply, "channel 2", state} end)

      assert {:ok, conn} = SSHClient.connect(TestServer.SSH.address())
      assert {:ok, channel_id_1} = SSHClient.session_channel(conn)
      assert {:ok, channel_id_2} = SSHClient.session_channel(conn)
      assert SSHClient.exec(conn, channel_id_2, "ping") == :ok
      assert SSHClient.exec(conn, channel_id_1, "ping") == :ok

      assert {:ok, %{data: "channel 2", exit_status: 0}} =
               SSHClient.receive_until_closed(conn, channel_id_1)

      assert {:ok, %{data: "channel 1", exit_status: 0}} =
               SSHClient.receive_until_closed(conn, channel_id_2)
    end

    test "with `messages: :all` option" do
      channel = TestServer.SSH.channel(messages: :all)

      TestServer.SSH.handle(channel,
        to: fn {:env, _channel_id, _want_reply, var, value}, state ->
          assert var == "FOO"
          assert value == "bar"

          {:ok, state}
        end
      )

      TestServer.SSH.handle(channel,
        to: fn {:shell, _channel_id, _want_reply}, state ->
          {:ok, state}
        end
      )

      TestServer.SSH.handle(channel,
        to: fn {:pty, _channel_id, _want_reply,
                {
                  terminal,
                  _char_width,
                  _row_height,
                  _pixel_width,
                  _pixel_height,
                  _terminal_modes
                }},
               state ->
          assert terminal == ~c"xterm-256color"

          {:ok, state}
        end
      )

      TestServer.SSH.handle(channel,
        to: fn {:eof, _channel_id}, state ->
          {:ok, state}
        end
      )

      TestServer.SSH.handle(channel,
        to: fn {:data, _channel_id, _want_reply, "ping"}, state ->
          {:reply, "pong", state}
        end
      )

      assert {:ok, conn} = SSHClient.connect(TestServer.SSH.address())
      assert {:ok, channel_id} = SSHClient.session_channel(conn)
      assert :ssh_connection.setenv(conn, channel_id, ~c"FOO", ~c"bar", 1_000) == :success
      assert {:ok, conn, channel_id} = SSHClient.open_shell(conn, channel_id)
      assert :ssh_connection.ptty_alloc(conn, channel_id, term: ~c"xterm-256color") == :success
      assert :ssh_connection.send_eof(conn, channel_id) == :ok
      assert SSHClient.send(conn, channel_id, "ping") == :ok
      assert SSHClient.receive_data(conn, channel_id) == {:ok, "pong"}
      assert SSHClient.close(conn, channel_id) == :ok
    end

    test "with `:messages` option" do
      channel = TestServer.SSH.channel(messages: [])

      TestServer.SSH.handle(channel,
        to: fn msg, _state ->
          flunk("expected handler to not be called for #{inspect(msg)}")
        end
      )

      assert {:ok, conn, channel_id} = ssh_shell()
      assert SSHClient.send(conn, channel_id, "ping") == :ok
      assert SSHClient.exec(conn, channel_id, "ping") == :ok

      assert {:ok, %{data: nil, exit_status: 0}} =
               SSHClient.receive_until_closed(conn, channel_id)

      assert SSHClient.close(conn, channel_id) == :ok

      TestServer.SSH.stop()
    end
  end

  describe "handle/2" do
    test "with stopped instance" do
      channel = TestServer.SSH.channel()
      {instance, _channel_ref} = channel

      {:ok, stop_stacktrace_entry} =
        with_call_stacktrace_entry do
          TestServer.SSH.stop()
        end

      assert_raise_at_call RuntimeError,
                           """
                           expected #{TestServer.format_instance(instance)} to be running, but it was stopped

                           Stopped at #{format_stacktrace_entry(stop_stacktrace_entry)}
                           """ do
        TestServer.SSH.handle(channel)
      end
    end

    test "when multiple instances are running" do
      {instance_1, start_stacktrace_entry_1} =
        with_call_stacktrace_entry do
          TestServer.SSH.start!()
        end

      {instance_2, start_stacktrace_entry_2} =
        with_call_stacktrace_entry do
          TestServer.SSH.start!()
        end

      assert_raise_at_call RuntimeError,
                           """
                           expected exactly one instance to be running, got 2

                           Pass the instance to #{format_mfa(TestServer.SSH, :handle, 2)} when running multiple instances.

                           The following instances are currently running:

                             #1: #{TestServer.format_instance(instance_1)}
                                 started at #{format_stacktrace_entry(start_stacktrace_entry_1)}

                             #2: #{TestServer.format_instance(instance_2)}
                                 started at #{format_stacktrace_entry(start_stacktrace_entry_2)}
                           """ do
        TestServer.SSH.handle()
      end
    end

    test "with multiple channels" do
      {_channel_1, channel_stacktrace_entry_1} =
        with_call_stacktrace_entry do
          TestServer.SSH.channel()
        end

      {_channel_2, channel_stacktrace_entry_2} =
        with_call_stacktrace_entry do
          TestServer.SSH.channel()
        end

      assert_raise_at_call RuntimeError,
                           """
                           expected exactly one channel to be registered, got 2

                           Pass the channel to TestServer.SSH.handle/2 when registering multiple channels.

                           The following channels are registered:

                             #1: #{format_stacktrace_entry(channel_stacktrace_entry_1)}
                             #2: #{format_stacktrace_entry(channel_stacktrace_entry_2)}
                           """ do
        TestServer.SSH.handle()
      end

      TestServer.SSH.stop()
    end

    test "when channel doesn't exist" do
      instance = TestServer.SSH.start!()
      channel_ref = make_ref()
      channel = {instance, channel_ref}

      assert_raise_at_call RuntimeError,
                           "expected #{TestServer.format_instance(instance)} to have a channel registered under #{inspect(channel_ref)}" do
        TestServer.SSH.handle(channel)
      end
    end

    test "with invalid options" do
      assert_raise_at_call ArgumentError,
                           ~r/unknown keys \[:invalid\] in \[invalid: :option\]/ do
        TestServer.SSH.handle(invalid: :option)
      end

      assert_raise_at_call ArgumentError,
                           "expected :match to be a 2-arity function, got: :invalid" do
        TestServer.SSH.handle(match: :invalid)
      end

      match_fn = fn _state -> true end

      assert_raise_at_call ArgumentError,
                           "expected :match to be a 2-arity function, got: #{inspect(match_fn)}" do
        TestServer.SSH.handle(match: match_fn)
      end

      assert_raise_at_call ArgumentError,
                           "expected :to to be a 2 or 3-arity function, got: :invalid" do
        TestServer.SSH.handle(to: :invalid)
      end

      to_fn = fn state -> {:ok, state} end

      assert_raise_at_call ArgumentError,
                           "expected :to to be a 2 or 3-arity function, got: #{inspect(to_fn)}" do
        TestServer.SSH.handle(to: to_fn)
      end

      TestServer.SSH.stop()
    end

    test "when no message received" do
      defmodule HandleNoMessageReceivedTest do
        use ExUnit.Case

        test "fails" do
          {_instance, handle_stacktrace_entry_1} =
            with_call_stacktrace_entry do
              TestServer.SSH.handle()
            end

          {_instance, handle_stacktrace_entry_2} =
            with_call_stacktrace_entry do
              TestServer.SSH.handle()
            end

          assert {:ok, conn} = SSHClient.connect(TestServer.SSH.address())
          assert {:ok, _channel_id} = SSHClient.session_channel(conn)

          send(__MODULE__, {:handle, handle_stacktrace_entry_1})
          send(__MODULE__, {:handle, handle_stacktrace_entry_2})
        end
      end

      Process.register(self(), HandleNoMessageReceivedTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:handle, handle_stacktrace_entry_1}
      assert_received {:handle, handle_stacktrace_entry_2}

      assert_test_failure_io io,
                             """
                             ** (RuntimeError) expected to receive a message before the test ended

                             The following handlers are active:

                               #1: #{format_stacktrace_entry(handle_stacktrace_entry_1)}
                               #2: #{format_stacktrace_entry(handle_stacktrace_entry_2)}
                             """

      assert_stacktrace stacktrace,
                        [
                          {TestServer.SSH, :start, 1, _},
                          {TestServer.SSH, :start!, 1, _},
                          {TestServer.SSH, :channel, 1, _},
                          {TestServer.SSH, :handle, 1, _},
                          ^handle_stacktrace_entry_1
                        ]
    end

    test "when receiving unexpected message" do
      defmodule HandleUnexpectedMessageReceivedTest do
        use ExUnit.Case

        test "fails" do
          TestServer.SSH.start!(log: false)

          {_channel, channel_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.SSH.channel()
            end

          # Other channel's handlers should not show up in the error
          :ok = TestServer.SSH.handle(TestServer.SSH.channel())

          assert {:ok, %{data: data, exit_status: 1}} = unquote(__MODULE__).ssh_exec("ping")

          send(__MODULE__, {:channel, channel_stacktrace_entry})
          send(__MODULE__, {:data, data})
        end
      end

      Process.register(self(), HandleUnexpectedMessageReceivedTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:channel, channel_stacktrace_entry}
      assert_received {:data, data}

      expected_message =
        """
        ** (RuntimeError) expected a handler to match message {:exec, 0, true, ~c"ping"}

        There are no active handlers.
        """

      assert_test_failure_io io, expected_message
      assert_stacktrace stacktrace, [^channel_stacktrace_entry]
      assert data == expected_message
    end

    test "when receiving unexpected message before all handlers are processed" do
      defmodule HandleUnexpectedMessageReceivedBeforeProcessedTest do
        use ExUnit.Case

        test "fails" do
          TestServer.SSH.start!(log: false)

          {:ok, handle_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.SSH.handle(match: fn _message, _state -> false end)
            end

          assert {:ok, %{data: data, exit_status: 1}} = unquote(__MODULE__).ssh_exec("ping")

          send(__MODULE__, {:handle, handle_stacktrace_entry})
          send(__MODULE__, {:data, data})
        end
      end

      Process.register(self(), HandleUnexpectedMessageReceivedBeforeProcessedTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:handle, handle_stacktrace_entry}
      assert_receive {:data, data}

      expected_message =
        """
        ** (RuntimeError) expected a handler to match message {:exec, 0, true, ~c"ping"}

        The following handlers are active:

          #1: #{format_stacktrace_entry(handle_stacktrace_entry)}
        """

      assert_test_failure_io io, expected_message
      assert_stacktrace stacktrace, [^handle_stacktrace_entry]
      assert data == expected_message
    end

    test "when receiving unexpected message after all handlers are processed" do
      defmodule HandleUnexpectedMessageReceivedAfterProcessedTest do
        use ExUnit.Case

        test "fails" do
          TestServer.SSH.start!(log: false)

          {:ok, handle_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.SSH.handle()
            end

          assert {:ok, conn, channel_id} = unquote(__MODULE__).ssh_shell()
          assert SSHClient.send(conn, channel_id, "first") == :ok
          assert SSHClient.send(conn, channel_id, "second") == :ok
          assert SSHClient.receive_data(conn, channel_id) == {:ok, "first"}

          assert {:ok, %{data: data, exit_status: 1}} =
                   SSHClient.receive_until_closed(conn, channel_id)

          send(__MODULE__, {:handle, handle_stacktrace_entry})
          send(__MODULE__, {:data, data})
        end
      end

      Process.register(self(), HandleUnexpectedMessageReceivedAfterProcessedTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:handle, handle_stacktrace_entry}
      assert_received {:data, data}

      expected_message =
        """
        ** (RuntimeError) expected a handler to match message {:data, 0, 0, "second"}

        The following handlers have been processed:

          #1: #{format_stacktrace_entry(handle_stacktrace_entry)}
        """

      assert_test_failure_io io, expected_message
      assert_stacktrace stacktrace, [^handle_stacktrace_entry]
      assert data == expected_message
    end

    test "when `:match` function raises exception" do
      defmodule HandleMatchFunctionRaiseTest do
        use ExUnit.Case

        test "fails" do
          TestServer.SSH.start!(log: false)

          {match, match_stacktrace_entry} =
            with_call_stacktrace_entry do
              fn {:exec, _channel_id, _want_reply, _command}, _state -> raise "boom" end
            end

          TestServer.SSH.handle(match: match)

          assert {:ok, %{data: data, exit_status: 1}} = unquote(__MODULE__).ssh_exec("ping")

          send(__MODULE__, {:match, match_stacktrace_entry})
          send(__MODULE__, {:data, data})
        end
      end

      Process.register(self(), HandleMatchFunctionRaiseTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:data, data}
      assert_received {:match, match_stacktrace_entry}

      expected_message = "** (RuntimeError) boom"

      assert_test_failure_io io, expected_message
      assert_stacktrace stacktrace, [^match_stacktrace_entry | _full_stacktrace]
      assert data == expected_message
    end

    test "with `:match` function" do
      TestServer.SSH.handle(
        match: fn {:data, _channel_id, _type, data}, _state -> data == "first" end,
        to: fn _frame, state -> {:reply, "pong", state} end
      )

      TestServer.SSH.handle(to: fn _frame, state -> {:reply, "second", state} end)

      assert {:ok, conn, channel_id} = ssh_shell()
      assert SSHClient.send(conn, channel_id, "second") == :ok
      assert SSHClient.receive_data(conn, channel_id) == {:ok, "second"}
      assert SSHClient.send(conn, channel_id, "first") == :ok
      assert SSHClient.receive_data(conn, channel_id) == {:ok, "pong"}
    end

    test "with `:to` 3-arity function raising exception" do
      defmodule HandleTo3ArityFunctionRaiseTest do
        use ExUnit.Case

        test "fails" do
          TestServer.SSH.start!(log: false)

          {to, to_stacktrace_entry} =
            with_call_stacktrace_entry do
              fn _msg, _connection, _state -> raise "boom" end
            end

          TestServer.SSH.handle(to: to)

          assert {:ok, %{data: data, exit_status: 1}} = unquote(__MODULE__).ssh_exec("ping")

          send(__MODULE__, {:to, to_stacktrace_entry})
          send(__MODULE__, {:data, data})
        end
      end

      Process.register(self(), HandleTo3ArityFunctionRaiseTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:to, to_stacktrace_entry}
      assert_received {:data, data}

      expected_message = "** (RuntimeError) boom"

      assert_test_failure_io io, expected_message
      assert_stacktrace stacktrace, [^to_stacktrace_entry | _full_stacktrace]
      assert Enum.any?(stacktrace, &match?({TestServer.SSH.Instance, :try_run_handler, 5, _}, &1))
      assert data == expected_message
    end

    test "with `:to` 3-arity function with invalid response" do
      defmodule HandleTo3ArityFunctionInvalidResponseTest do
        use ExUnit.Case

        test "fails" do
          TestServer.SSH.start!(log: false)

          {:ok, handle_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.SSH.handle(to: fn _msg, _connection, _state -> :invalid end)
            end

          assert {:ok, %{data: data, exit_status: 1}} = unquote(__MODULE__).ssh_exec("ping")

          send(__MODULE__, {:handle, handle_stacktrace_entry})
          send(__MODULE__, {:data, data})
        end
      end

      Process.register(self(), HandleTo3ArityFunctionInvalidResponseTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:handle, handle_stacktrace_entry}
      assert_received {:data, data}

      expected_message =
        """
        ** (RuntimeError) expected valid callback response, got: :invalid

        Expected one of:

          - {:ok, state}
          - {:stop, channel_id, state}
        """

      assert_test_failure_io io, expected_message
      assert_stacktrace stacktrace, [^handle_stacktrace_entry]
      assert data == expected_message
    end

    test "with `:to` 3-arity function returning `{:ok, state}` response" do
      TestServer.SSH.handle(
        to: fn {:data, channel_id, _want_reply, _data}, connection, state ->
          :ssh_connection.adjust_window(connection, channel_id, byte_size("first"))
          :ssh_connection.send(connection, channel_id, "first")
          :ssh_connection.adjust_window(connection, channel_id, byte_size("second"))
          :ssh_connection.send(connection, channel_id, 2, "second")

          {:ok, state}
        end
      )

      assert {:ok, conn, channel_id} = ssh_shell()
      assert SSHClient.send(conn, channel_id, "ping") == :ok
      assert SSHClient.receive_data(conn, channel_id, 0) == {:ok, "first"}
      assert SSHClient.receive_data(conn, channel_id, 2) == {:ok, "second"}
    end

    test "with `:to` 3-arity function returning `{:stop, channel_id, state}` response" do
      TestServer.SSH.handle(
        to: fn {:exec, channel_id, want_reply, _command}, connection, state ->
          :ssh_connection.reply_request(connection, want_reply, :success, channel_id)
          :ssh_connection.send(connection, channel_id, "first")
          :ssh_connection.send(connection, channel_id, 2, "second")
          :ssh_connection.close(connection, channel_id)

          {:stop, channel_id, state}
        end
      )

      assert {:ok,
              %{
                data: "firstsecond",
                messages: [
                  {:data, 0, 0, "first"},
                  {:data, 0, 2, "second"},
                  {:closed, 0}
                ],
                exit_status: nil
              }} = ssh_exec("ping")
    end

    test "with `:to` 2-arity function raising exception" do
      defmodule HandleTo2ArityFunctionRaiseTest do
        use ExUnit.Case

        test "fails" do
          TestServer.SSH.start!(log: false)

          {to, to_stacktrace_entry} =
            with_call_stacktrace_entry do
              fn _msg, _state -> raise "boom" end
            end

          TestServer.SSH.handle(to: to)

          assert {:ok, %{data: data, exit_status: 1}} = unquote(__MODULE__).ssh_exec("ping")

          send(__MODULE__, {:to, to_stacktrace_entry})
          send(__MODULE__, {:data, data})
        end
      end

      Process.register(self(), HandleTo2ArityFunctionRaiseTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:data, data}
      assert_received {:to, to_stacktrace_entry}

      expected_message = "** (RuntimeError) boom"

      assert_test_failure_io io, expected_message
      assert_stacktrace stacktrace, [^to_stacktrace_entry | _full_stacktrace]
      assert data == expected_message
    end

    test "with `:to` 2-arity function with invalid response" do
      defmodule HandleTo2ArityFunctionInvalidResponseTest do
        use ExUnit.Case

        test "fails" do
          TestServer.SSH.start!(log: false)

          {:ok, handle_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.SSH.handle(to: fn _msg, _state -> :invalid end)
            end

          assert {:ok, %{data: data, exit_status: 1}} = unquote(__MODULE__).ssh_exec("ping")

          send(__MODULE__, {:handle, handle_stacktrace_entry})
          send(__MODULE__, {:data, data})
        end
      end

      Process.register(self(), HandleTo2ArityFunctionInvalidResponseTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:handle, handle_stacktrace_entry}
      assert_received {:data, data}

      expected_message =
        """
        ** (RuntimeError) expected valid callback response, got: :invalid

        Expected one of:

          - {:reply, data, state}
          - {:reply, {data, options}, state}
          - {:ok, state}
          - {:ok, options, state}
        """

      assert_test_failure_io io, expected_message
      assert_stacktrace stacktrace, [^handle_stacktrace_entry]
      assert data == expected_message
    end

    test "with `:to` 2-arity function with `{:reply, data, state}` response" do
      TestServer.SSH.handle(
        to: fn _msg, state ->
          {:reply, "function called", state}
        end
      )

      assert {:ok, result} = ssh_exec("ping")
      assert result.data == "function called"
      assert result.exit_status == 0

      assert result.messages == [
               {:data, 0, 0, "function called"},
               {:exit_status, 0, 0},
               {:eof, 0},
               {:closed, 0}
             ]
    end

    test "with `:to` 2-arity function with `{:reply, {data, options}, state}` response", %{
      test_pid: test_pid
    } do
      TestServer.SSH.handle(
        to: fn _msg, state ->
          # This is to ensure we receive this message before we send close
          send(test_pid, :continue)

          {:reply, {"pong", exit_status: 127, data_type_code: 1}, state}
        end
      )

      assert {:ok, conn, channel_id} = ssh_shell()
      assert SSHClient.send(conn, channel_id, "ping") == :ok
      assert_receive :continue
      assert SSHClient.close(conn, channel_id) == :ok
      assert {:ok, result} = SSHClient.receive_until_closed(conn, channel_id)
      assert result.data == "pong"
      refute result.exit_status
      assert result.messages == [{:data, 0, 1, "pong"}, {:closed, 0}]

      # Exec handling
      exec_channel = TestServer.SSH.channel()

      TestServer.SSH.handle(exec_channel,
        to: fn _msg, state ->
          {:reply, {"pong", exit_status: 0xFFFF_FFFF, data_type_code: 0xFFFF_FFFF}, state}
        end
      )

      assert {:ok, result} = ssh_exec("ping")
      assert result.data == "pong"
      assert result.exit_status == 0xFFFF_FFFF

      assert result.messages == [
               {:data, 0, 0xFFFF_FFFF, "pong"},
               {:exit_status, 0, 0xFFFF_FFFF},
               {:eof, 0},
               {:closed, 0}
             ]
    end

    test "with `:to` 2-arity function with `{:reply, {data, options}, state}` response with invalid options" do
      defmodule HandleTo2ArityFunctionInvalidOptionsTest do
        use ExUnit.Case

        test "fails" do
          TestServer.SSH.start!(log: false)

          {:ok, handle_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.SSH.handle(
                to: fn _msg, state ->
                  {:reply, {"pong", :invalid}, state}
                end
              )
            end

          assert {:ok, %{data: data, exit_status: 1}} = unquote(__MODULE__).ssh_exec("ping")

          send(__MODULE__, {:handle, handle_stacktrace_entry})
          send(__MODULE__, {:data, data})
        end
      end

      Process.register(self(), HandleTo2ArityFunctionInvalidOptionsTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:handle, handle_stacktrace_entry}
      assert_received {:data, data}

      expected_message =
        """
        ** (RuntimeError) expected valid options in callback response, got: :invalid

        Valid options: [:exit_status, :data_type_code, :close]
        """

      assert_test_failure_io io, expected_message
      assert_stacktrace stacktrace, [^handle_stacktrace_entry]
      assert data == expected_message
    end

    test "with `:to` 2-arity function with `{:reply, {data, options}, state}` response with invalid option keys" do
      defmodule HandleTo2ArityFunctionInvalidOptionKeysTest do
        use ExUnit.Case

        test "fails" do
          TestServer.SSH.start!(log: false)

          {:ok, handle_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.SSH.handle(
                to: fn _msg, state ->
                  {:reply, {"pong", invalid: :option}, state}
                end
              )
            end

          assert {:ok, %{data: data, exit_status: 1}} = unquote(__MODULE__).ssh_exec("ping")

          send(__MODULE__, {:handle, handle_stacktrace_entry})
          send(__MODULE__, {:data, data})
        end
      end

      Process.register(self(), HandleTo2ArityFunctionInvalidOptionKeysTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:handle, handle_stacktrace_entry}
      assert_received {:data, data}

      expected_message =
        """
        ** (RuntimeError) expected valid options in callback response, got: [invalid: :option]

        Valid options: [:exit_status, :data_type_code, :close]
        """

      assert_test_failure_io io, expected_message
      assert_stacktrace stacktrace, [^handle_stacktrace_entry]
      assert data == expected_message
    end

    test "with `:to` 2-arity function with `{:reply, {data, options}, state}` response with invalid `:close` option" do
      defmodule HandleTo2ArityFunctionInvalidCloseOptionTest do
        use ExUnit.Case

        test "fails" do
          TestServer.SSH.start!(log: false)

          {:ok, handle_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.SSH.handle(
                to: fn _msg, state ->
                  {:reply, {"pong", close: :invalid}, state}
                end
              )
            end

          assert {:ok, %{data: data, exit_status: 1}} = unquote(__MODULE__).ssh_exec("ping")

          send(__MODULE__, {:handle, handle_stacktrace_entry})
          send(__MODULE__, {:data, data})
        end
      end

      Process.register(self(), HandleTo2ArityFunctionInvalidCloseOptionTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:handle, handle_stacktrace_entry}
      assert_received {:data, data}

      expected_message =
        """
        ** (RuntimeError) expected valid options in callback response, got: [close: :invalid]

        Valid options: [:exit_status, :data_type_code, :close]
        """

      assert_test_failure_io io, expected_message
      assert_stacktrace stacktrace, [^handle_stacktrace_entry]
      assert data == expected_message
    end

    test "with `:to` 2-arity function with `{:reply, {data, options}, state}` response with invalid `:exit_status` option" do
      defmodule HandleTo2ArityFunctionInvalidExitStatusOptionTest do
        use ExUnit.Case

        test "fails" do
          TestServer.SSH.start!(log: false)

          {:ok, handle_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.SSH.handle(
                to: fn _msg, state ->
                  {:reply, {"pong", exit_status: :invalid}, state}
                end
              )
            end

          assert {:ok, %{data: data, exit_status: 1}} = unquote(__MODULE__).ssh_exec("ping")

          send(__MODULE__, {:handle, handle_stacktrace_entry})
          send(__MODULE__, {:data, data})
        end
      end

      Process.register(self(), HandleTo2ArityFunctionInvalidExitStatusOptionTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:handle, handle_stacktrace_entry}
      assert_received {:data, data}

      expected_message =
        """
        ** (RuntimeError) expected valid options in callback response, got: [exit_status: :invalid]

        Valid options: [:exit_status, :data_type_code, :close]
        """

      assert_test_failure_io io, expected_message
      assert_stacktrace stacktrace, [^handle_stacktrace_entry]
      assert data == expected_message
    end

    test "with `:to` 2-arity function with `{:reply, {data, options}, state}` response with out of range `:exit_status` option" do
      defmodule HandleTo2ArityFunctionOutOfRangeExitStatusOptionTest do
        use ExUnit.Case

        test "fails" do
          TestServer.SSH.start!(log: false)

          {:ok, handle_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.SSH.handle(
                to: fn _msg, state ->
                  {:reply, {"pong", exit_status: 0xFFFF_FFFF + 1}, state}
                end
              )
            end

          assert {:ok, %{data: data, exit_status: 1}} = unquote(__MODULE__).ssh_exec("ping")

          send(__MODULE__, {:handle, handle_stacktrace_entry})
          send(__MODULE__, {:data, data})
        end
      end

      Process.register(self(), HandleTo2ArityFunctionOutOfRangeExitStatusOptionTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:handle, handle_stacktrace_entry}
      assert_received {:data, data}

      expected_message =
        """
        ** (RuntimeError) expected valid options in callback response, got: [exit_status: #{0xFFFF_FFFF + 1}]

        Valid options: [:exit_status, :data_type_code, :close]
        """

      assert_test_failure_io io, expected_message
      assert_stacktrace stacktrace, [^handle_stacktrace_entry]
      assert data == expected_message
    end

    test "with `:to` 2-arity function with `{:reply, {data, options}, state}` response with invalid `:data_type_code` option" do
      defmodule HandleTo2ArityFunctionInvalidDataTypeCodeOptionTest do
        use ExUnit.Case

        test "fails" do
          TestServer.SSH.start!(log: false)

          {:ok, handle_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.SSH.handle(
                to: fn _msg, state ->
                  {:reply, {"pong", data_type_code: :invalid}, state}
                end
              )
            end

          assert {:ok, %{data: data, exit_status: 1}} = unquote(__MODULE__).ssh_exec("ping")

          send(__MODULE__, {:handle, handle_stacktrace_entry})
          send(__MODULE__, {:data, data})
        end
      end

      Process.register(self(), HandleTo2ArityFunctionInvalidDataTypeCodeOptionTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:handle, handle_stacktrace_entry}
      assert_received {:data, data}

      expected_message =
        """
        ** (RuntimeError) expected valid options in callback response, got: [data_type_code: :invalid]

        Valid options: [:exit_status, :data_type_code, :close]
        """

      assert_test_failure_io io, expected_message
      assert_stacktrace stacktrace, [^handle_stacktrace_entry]
      assert data == expected_message
    end

    test "with `:to` 2-arity function with `{:reply, {data, options}, state}` response with out of range `:data_type_code` option" do
      defmodule HandleTo2ArityFunctionOutOfRangeDataTypeCodeOptionTest do
        use ExUnit.Case

        test "fails" do
          TestServer.SSH.start!(log: false)

          {:ok, handle_stacktrace_entry} =
            with_call_stacktrace_entry do
              TestServer.SSH.handle(
                to: fn _msg, state ->
                  {:reply, {"pong", data_type_code: 0xFFFF_FFFF + 1}, state}
                end
              )
            end

          assert {:ok, %{data: data, exit_status: 1}} = unquote(__MODULE__).ssh_exec("ping")

          send(__MODULE__, {:handle, handle_stacktrace_entry})
          send(__MODULE__, {:data, data})
        end
      end

      Process.register(self(), HandleTo2ArityFunctionOutOfRangeDataTypeCodeOptionTest)

      assert {io, stacktrace} = assert_test_run_failure()
      assert_received {:handle, handle_stacktrace_entry}
      assert_received {:data, data}

      expected_message =
        """
        ** (RuntimeError) expected valid options in callback response, got: [data_type_code: #{0xFFFF_FFFF + 1}]

        Valid options: [:exit_status, :data_type_code, :close]
        """

      assert_test_failure_io io, expected_message
      assert_stacktrace stacktrace, [^handle_stacktrace_entry]
      assert data == expected_message
    end

    test "with `:to` 2-arity function with `{:ok, state}` response" do
      TestServer.SSH.start!()
      TestServer.SSH.handle(to: fn _msg, state -> {:ok, Map.put(state, :key, "value")} end)
      TestServer.SSH.handle(to: fn _msg, state -> {:reply, Map.fetch!(state, :key), state} end)

      assert {:ok, conn, channel_id} = ssh_shell()
      assert SSHClient.send(conn, channel_id, "ping") == :ok
      assert SSHClient.send(conn, channel_id, "ping") == :ok
      assert SSHClient.receive_data(conn, channel_id) == {:ok, "value"}
    end

    test "with `:to` 2-arity function with `{:ok, options, state}` response" do
      TestServer.SSH.start!()

      TestServer.SSH.handle(
        to: fn _msg, state -> {:ok, [close: true, exit_status: 0xFFFF_FFFF], state} end
      )

      assert {:ok, conn, channel_id} = ssh_shell()
      assert SSHClient.send(conn, channel_id, "ping") == :ok

      assert {:ok, %{data: nil, exit_status: 0xFFFF_FFFF}} =
               SSHClient.receive_until_closed(conn, channel_id)
    end
  end

  def ssh_exec(command) do
    assert {:ok, conn} = SSHClient.connect(TestServer.SSH.address())
    assert {:ok, channel_id} = SSHClient.session_channel(conn)
    assert SSHClient.exec(conn, channel_id, command) == :ok

    SSHClient.receive_until_closed(conn, channel_id)
  end

  def ssh_shell do
    assert {:ok, conn} = SSHClient.connect(TestServer.SSH.address())
    assert {:ok, channel_id} = SSHClient.session_channel(conn)

    SSHClient.open_shell(conn, channel_id)
  end

  defmodule SSHClient do
    def write_user_dir_pem!(key, base_name, path) do
      type = elem(key, 0)
      pem_entry = :public_key.pem_entry_encode(type, key)
      pem = :public_key.pem_encode([pem_entry])
      File.write!(Path.join(path, "#{base_name}"), pem)

      path
    end

    def hostkey_fingerprint({:RSAPrivateKey, _, mod, exp, _, _, _, _, _, _, _}) do
      to_string(:ssh.hostkey_fingerprint({:RSAPublicKey, mod, exp}))
    end

    def sockname(conn) do
      {:sockname, res} = :ssh.connection_info(conn, :sockname)

      res
    end

    def peer(conn) do
      {:peer, res} = :ssh.connection_info(conn, :peer)

      res
    end

    def connect({host, port}, options \\ []) do
      options =
        [
          silently_accept_hosts: true,
          user_interaction: false
        ]
        |> Keyword.merge(options)
        |> Keyword.update!(:silently_accept_hosts, fn
          fun when is_function(fun, 2) ->
            fn peer, fingerprint ->
              fun.(peer, to_string(fingerprint))
            end

          boolean when is_boolean(boolean) ->
            boolean
        end)
        |> normalize_ssh_connect_options()

      suppress_ssh_log_messages()

      host
      |> to_charlist()
      |> :ssh.connect(port, options)
      |> handle_resp()
      |> case do
        {:ok, conn} ->
          on_exit(fn -> close(conn) end)

          {:ok, conn}

        {:error, reason} ->
          {:error, reason}
      end
    end

    defp suppress_ssh_log_messages do
      filter =
        {fn
           %{level: :debug, msg: {:string, ~c"client will use strict KEX ordering"}}, _extra ->
             :stop

           %{level: :notice, msg: {:report, %{report: msg}}}, _extra ->
             (to_string(msg) =~ "Ssh login attempt to" && :stop) || :ignore

           _event, _extra ->
             :ignore
         end, []}

      case :logger.add_primary_filter(__MODULE__, filter) do
        :ok ->
          on_exit(fn -> :logger.remove_primary_filter(__MODULE__) end)

        {:error, {:already_exist, __MODULE__}} ->
          :ok
      end
    end

    defp normalize_ssh_connect_options(options) do
      Enum.reduce(~w(user password auth_methods user_dir)a, options, fn key, options ->
        case Keyword.has_key?(options, key) do
          true -> Keyword.update!(options, key, &String.to_charlist/1)
          false -> options
        end
      end)
    end

    defp handle_resp({:ok, conn}), do: {:ok, conn}
    defp handle_resp({:error, reason}) when is_list(reason), do: {:error, to_string(reason)}
    defp handle_resp({:error, reason}), do: {:error, reason}

    def open_shell(conn, channel_id) do
      case :ssh_connection.shell(conn, channel_id) do
        :ok -> {:ok, conn, channel_id}
        :failure -> {:error, :failure}
        {:error, :timeout} -> {:error, :timeout}
      end
    end

    def session_channel(conn, timeout \\ 500) do
      conn
      |> :ssh_connection.session_channel(timeout)
      |> handle_resp()
    end

    def subsystem(conn, subsystem, timeout \\ 500) do
      subsystem = String.to_charlist(subsystem)

      case session_channel(conn) do
        {:ok, channel_id} ->
          case :ssh_connection.subsystem(conn, channel_id, subsystem, timeout) do
            :success ->
              {:ok, channel_id}

            :failure ->
              close(conn, channel_id)
              {:error, :failure}

            {:error, reason} ->
              close(conn, channel_id)
              {:error, reason}
          end

        {:error, reason} ->
          {:error, reason}
      end
    end

    def send(conn, channel_id, data) do
      case :ssh_connection.send(conn, channel_id, data) do
        :ok -> :ok
        {:error, reason} -> {:error, reason}
      end
    end

    def exec(conn, channel_id, command, timeout \\ 500) do
      case :ssh_connection.exec(conn, channel_id, command, timeout) do
        :success -> :ok
        :failure -> {:error, :failure}
        {:error, reason} -> {:error, reason}
      end
    end

    def receive_until_closed(
          conn,
          channel_id,
          state \\ %{data: nil, exit_status: nil, messages: []}
        ) do
      receive do
        {:ssh_cm, ^conn, {:exit_status, ^channel_id, status} = msg} ->
          receive_until_closed(conn, channel_id, %{
            state
            | exit_status: status,
              messages: state.messages ++ [msg]
          })

        {:ssh_cm, ^conn, {:data, ^channel_id, _want_reply, data} = msg} ->
          data = (state.data || "") <> data

          receive_until_closed(conn, channel_id, %{
            state
            | data: data,
              messages: state.messages ++ [msg]
          })

        {:ssh_cm, ^conn, {:eof, ^channel_id} = msg} ->
          receive_until_closed(conn, channel_id, %{state | messages: state.messages ++ [msg]})

        {:ssh_cm, ^conn, {:closed, ^channel_id} = msg} ->
          {:ok, %{state | messages: state.messages ++ [msg]}}
      after
        500 -> {:error, :timeout}
      end
    end

    def receive_data(conn, channel_id, type \\ 0) do
      assert_receive {:ssh_cm, ^conn, {:data, ^channel_id, ^type, data}}

      {:ok, to_string(data)}
    end

    def close(conn) do
      :ssh.close(conn)
    end

    def close(conn, channel_id) do
      :ssh_connection.close(conn, channel_id)
    end
  end
end
