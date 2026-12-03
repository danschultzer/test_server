defmodule TestServerTest do
  use ExUnit.Case
  doctest TestServer

  import TestServer.TestHelper
  import ExUnit.CaptureLog

  defmodule FakeProtocol do
    defmodule Instance do
      use GenServer

      @stacktrace_file __ENV__.file |> Path.relative_to_cwd() |> String.to_charlist()

      def start_link(options), do: GenServer.start_link(__MODULE__, options)

      def options({TestServerTest.FakeProtocol, instance}), do: GenServer.call(instance, :options)

      @impl true
      def init(options), do: Keyword.get(options, :init, fn -> {:ok, options} end).()

      @impl true
      def handle_call(:options, _from, options), do: {:reply, options, options}

      @impl true
      @handle_info_line __ENV__.line + 1
      def handle_info(:crash, _options), do: raise("boom")

      def handle_info({:stop, reason}, options), do: {:stop, reason, options}

      def handle_info_crash_stacktrace_entry do
        {__MODULE__, :handle_info, 2, [file: @stacktrace_file, line: @handle_info_line]}
      end
    end

    @stacktrace_file __ENV__.file |> Path.relative_to_cwd() |> String.to_charlist()

    @start_line __ENV__.line + 4
    def start(options \\ []) do
      Keyword.validate!(options, [:verify_instance, :init, :log])

      stacktrace = TestServer.capture_stacktrace()
      verify_instance_fn = Keyword.get(options, :verify_instance, fn _instance -> :ok end)

      TestServer.start_instance(__MODULE__, stacktrace, options, verify_instance_fn)
    end

    @start_bang_line __ENV__.line + 2
    def start!(options \\ []) do
      {:ok, instance} = start(options)

      instance
    end

    @raise_on_stop_line __ENV__.line + 5
    def stop(instance) do
      stacktrace = TestServer.capture_caller_stacktrace(__MODULE__)
      result = TestServer.stop_instance(instance, stacktrace)

      Process.get({unquote(__MODULE__), :raise_on_stop}) && raise "boom"

      result
    end

    def stop do
      instance =
        TestServer.fetch_protocol_instance!(
          __MODULE__,
          {:stop, 1},
          TestServer.capture_caller_stacktrace(__MODULE__)
        )

      stop(instance)
    end

    def assert_instance_alive!(instance) do
      stacktrace = TestServer.capture_caller_stacktrace(__MODULE__)

      TestServer.assert_instance_alive!(instance, stacktrace)
    end

    def start_stacktrace_entry do
      {__MODULE__, :start, 1, [file: @stacktrace_file, line: @start_line]}
    end

    def start_bang_stacktrace_entry do
      {__MODULE__, :start!, 1, [file: @stacktrace_file, line: @start_bang_line]}
    end

    def stop_raise_stacktrace_entry do
      {__MODULE__, :stop, 1, [file: @stacktrace_file, line: @raise_on_stop_line]}
    end

    def handle_info_crash_stacktrace_entry, do: Instance.handle_info_crash_stacktrace_entry()
  end

  @stacktrace_file __ENV__.file |> Path.relative_to_cwd() |> String.to_charlist()
  @dummy_stacktrace_entry {__MODULE__, :func, 1, [file: @stacktrace_file, line: 1]}

  describe "start_instance/4" do
    test "with concurrent async tests", %{test: test_name} do
      Process.register(self(), test_name)

      for name <- [StartInstanceAsyncOneTest, StartInstanceAsyncTwoTest] do
        defmodule Module.concat(__MODULE__, name) do
          use ExUnit.Case, async: true

          @test_name test_name

          test "uses its own current instance" do
            instance = FakeProtocol.start!()
            send(@test_name, {:ready, self(), instance})
            assert_receive :continue, 1_000

            assert TestServer.fetch_protocol_instance!(FakeProtocol, {:stop, 1}, []) == instance
            send(@test_name, {:done, self()})
            assert_receive :stop
          end
        end
      end

      config = ExUnit.configuration()

      ExUnit.CaptureIO.capture_io(fn ->
        try do
          ExUnit.configure(
            max_cases: 2,
            trace: false,
            repeat_until_failure: 0,
            include: [],
            exclude: [],
            only_test_ids: nil
          )

          run = ExUnit.async_run()

          try do
            assert_receive {:ready, first, first_instance}, 1_000
            assert_receive {:ready, second, second_instance}, 1_000
            refute first_instance == second_instance

            send(first, :continue)
            send(second, :continue)
            assert_receive {:done, ^first}
            assert_receive {:done, ^second}
            send(first, :stop)
            send(second, :stop)
          after
            assert %{total: 2, failures: 0} = ExUnit.await_run(run)
          end
        after
          ExUnit.configure(config)
        end
      end)
    end

    test "when not called from a test process" do
      task =
        Task.async(fn ->
          assert_raise_at_call ArgumentError,
                               "expected function to be called inside an ExUnit test process",
                               stacktrace: [:call | _] do
            FakeProtocol.start()
          end
        end)

      assert {%ArgumentError{}, _stacktrace} = Task.await(task)
    end

    test "when `:log` option is invalid" do
      options = [log: :invalid]

      assert_raise_at_call ArgumentError,
                           "expected :log to be one of :emergency, :alert, :critical, :error, :warning, :notice, :info, :debug, false, got: :invalid" do
        FakeProtocol.start(options)
      end
    end

    test "when `:log` option is invalid with nested start call" do
      assert_raise_at_call ArgumentError,
                           "expected :log to be one of :emergency, :alert, :critical, :error, :warning, :notice, :info, :debug, false, got: :invalid" do
        FakeProtocol.start!(log: :invalid)
      end
    end

    test "when instance fails to start" do
      options = [init: fn -> {:stop, {:shutdown, :boom}} end]

      assert {:error, {:shutdown, :boom}} = FakeProtocol.start(options)
    end

    test "when instance raises on start" do
      init_fn_line = __ENV__.line + 1
      init_fn = fn -> raise "boom" end
      {:name, name} = Function.info(init_fn, :name)

      assert_raise_at_call RuntimeError,
                           "boom",
                           stacktrace: [
                             {__MODULE__, ^name, 0, file: @stacktrace_file, line: ^init_fn_line}
                           ] do
        FakeProtocol.start(init: init_fn)
      end
    end

    test "when instance crashes during test" do
      defmodule StartInstanceInstanceCrashTest do
        use ExUnit.Case

        test "fails" do
          {:ok, instance} = FakeProtocol.start()
          {unquote(__MODULE__).FakeProtocol, instance_pid} = instance

          send(__MODULE__, {:instance, instance})
          send(__MODULE__, {:test_pid, self()})
          send(instance_pid, :crash)

          # We wait for the instance to crash the test process
          assert_receive :never, 1_000
        end
      end

      Process.register(self(), StartInstanceInstanceCrashTest)

      assert {io, log} = with_log(fn -> assert_test_run_failure() end)
      assert_received {:instance, {FakeProtocol, instance_pid} = instance}
      assert_received {:test_pid, test_pid}

      expected_io =
        """
        ** (EXIT from #{inspect(test_pid)}) an exception was raised:
            ** (RuntimeError) boom
                #{format_stacktrace_entry(FakeProtocol.handle_info_crash_stacktrace_entry())}
        """

      expected_log =
        """
        GenServer #{inspect(instance_pid)} terminating
        ** (RuntimeError) boom
            #{format_stacktrace_entry(FakeProtocol.handle_info_crash_stacktrace_entry())}
        """

      assert_test_failure_io io, ~r/#{Regex.escape(expected_io)}/
      assert log =~ expected_log
      assert %{active: 0} = DynamicSupervisor.count_children(TestServer.InstanceSupervisor)
      assert TestServer.InstanceManager.fetch_instance_entry(instance) == {:error, :not_found}
      refute Process.alive?(instance_pid)
    end

    test "when test ends when instance crashes" do
      defmodule StartInstanceTestEndInstanceCrashTest do
        use ExUnit.Case

        test "fails" do
          {{:ok, instance}, start_stacktrace_entry} =
            with_call_stacktrace_entry do
              FakeProtocol.start()
            end

          on_exit(fn ->
            {FakeProtocol, instance_pid} = instance
            monitor = Process.monitor(instance_pid)

            send(instance_pid, :crash)

            assert_receive {:DOWN, ^monitor, :process, ^instance_pid, reason}
            assert {%RuntimeError{message: "boom"}, _stacktrace} = reason
          end)

          send(__MODULE__, {:start, start_stacktrace_entry})
          send(__MODULE__, {:instance, instance})
        end
      end

      Process.register(self(), StartInstanceTestEndInstanceCrashTest)

      assert {io, log} = with_log(fn -> assert_test_run_failure() end)
      assert_received {:instance, {FakeProtocol, instance_pid} = instance}
      assert_received {:start, start_stacktrace_entry}

      expected_io =
        """
        ** (RuntimeError) expected #{TestServer.format_instance(instance)} to be running, but it exited

        an exception was raised:
            ** (RuntimeError) boom
                #{format_stacktrace_entry(FakeProtocol.handle_info_crash_stacktrace_entry())}
        """

      expected_log =
        """
        GenServer #{inspect(instance_pid)} terminating
        ** (RuntimeError) boom
            #{format_stacktrace_entry(FakeProtocol.handle_info_crash_stacktrace_entry())}
        """

      assert_test_failure_io io,
                             ~r/#{Regex.escape(expected_io)}/,
                             stacktrace: [
                               ^FakeProtocol.start_stacktrace_entry(),
                               ^{:test, start_stacktrace_entry}
                             ]

      assert log =~ expected_log
      assert %{active: 0} = DynamicSupervisor.count_children(TestServer.InstanceSupervisor)
      assert TestServer.InstanceManager.fetch_instance_entry(instance) == {:error, :not_found}
      refute Process.alive?(instance_pid)
    end

    test "when test ends when instance stopped" do
      defmodule StartInstanceTestEndInstanceStoppedTest do
        use ExUnit.Case

        test "succeeds" do
          verify_instance_fn = fn _instance -> raise "boom" end
          {:ok, instance} = FakeProtocol.start(verify_instance: verify_instance_fn)

          FakeProtocol.stop(instance)

          send(__MODULE__, {:instance, instance})
        end
      end

      Process.register(self(), StartInstanceTestEndInstanceStoppedTest)

      assert assert_test_run_success()
      assert_received {:instance, instance}
      assert TestServer.InstanceManager.fetch_instance_entry(instance) == {:error, :not_found}
    end

    test "when test ends when instance exited before verification with nested start call" do
      defmodule StartInstanceTestEndInstanceExitedBeforeVerifyTest do
        use ExUnit.Case

        test "fails" do
          {instance, start_stacktrace_entry} =
            with_call_stacktrace_entry do
              FakeProtocol.start!()
            end

          {unquote(__MODULE__).FakeProtocol, instance_pid} = instance
          monitor = Process.monitor(instance_pid)

          assert Process.exit(instance_pid, :shutdown)
          assert_receive {:DOWN, ^monitor, :process, ^instance_pid, :shutdown}

          send(__MODULE__, {:instance, instance})
          send(__MODULE__, {:start, start_stacktrace_entry})
        end
      end

      Process.register(self(), StartInstanceTestEndInstanceExitedBeforeVerifyTest)

      assert io = assert_test_run_failure()
      assert_received {:instance, instance}
      assert_received {:start, start_stacktrace_entry}

      assert_test_failure_io io,
                             """
                             ** (RuntimeError) expected #{TestServer.format_instance(instance)} to be running, but it exited

                             shutdown
                             """,
                             stacktrace: [
                               ^FakeProtocol.start_stacktrace_entry(),
                               ^FakeProtocol.start_bang_stacktrace_entry(),
                               ^{:test, start_stacktrace_entry}
                             ]

      assert TestServer.InstanceManager.fetch_instance_entry(instance) == {:error, :not_found}
    end

    test "when test ends when instance doesn't exist" do
      defmodule StartInstanceTestEndInstanceDoesNotExistTest do
        use ExUnit.Case

        test "fails" do
          {{:ok, instance}, start_stacktrace_entry} =
            with_call_stacktrace_entry do
              FakeProtocol.start()
            end

          {unquote(__MODULE__).FakeProtocol, instance_pid} = instance
          monitor = Process.monitor(instance_pid)

          assert Process.exit(instance_pid, :shutdown)
          assert_receive {:DOWN, ^monitor, :process, ^instance_pid, :shutdown}
          assert {:ok, _entry} = TestServer.InstanceManager.delete_instance_entry(instance)

          send(__MODULE__, {:instance, instance})
          send(__MODULE__, {:start, start_stacktrace_entry})
        end
      end

      Process.register(self(), StartInstanceTestEndInstanceDoesNotExistTest)

      assert io = assert_test_run_failure()
      assert_received {:instance, instance}
      assert_received {:start, start_stacktrace_entry}

      assert_test_failure_io io,
                             "** (RuntimeError) expected #{TestServer.format_instance(instance)} to be a TestServer-managed instance",
                             stacktrace: [
                               ^FakeProtocol.start_stacktrace_entry(),
                               ^{:test, start_stacktrace_entry}
                             ]
    end

    test "when test ends when verify_instance_fn raises exception" do
      defmodule StartInstanceTestEndVerifyInstanceFnFailsTest do
        use ExUnit.Case

        test "fails" do
          {verify_instance_fn, verify_instance_stacktrace_entry} =
            with_call_stacktrace_entry do
              fn _instance -> raise "boom" end
            end

          {:ok, instance} = FakeProtocol.start(verify_instance: verify_instance_fn)

          send(__MODULE__, {:verify_instance, verify_instance_stacktrace_entry})
          send(__MODULE__, {:instance, instance})
        end
      end

      Process.register(self(), StartInstanceTestEndVerifyInstanceFnFailsTest)

      assert io = assert_test_run_failure()
      assert_received {:verify_instance, verify_instance_stacktrace_entry}
      assert_received {:instance, {FakeProtocol, instance_pid} = instance}

      {_io, stacktrace} =
        assert_test_failure_io io,
                               "** (RuntimeError) boom",
                               stacktrace: [
                                 ^verify_instance_stacktrace_entry
                                 | _full_trace
                               ]

      assert String.ends_with?(
               List.last(stacktrace),
               "ExUnit.OnExitHandler.on_exit_runner_loop/0"
             )

      assert TestServer.InstanceManager.fetch_instance_entry(instance) == {:error, :not_found}
      refute Process.alive?(instance_pid)
    end

    test "when test ends when verify_instance_fn callback exits" do
      defmodule StartInstanceTestEndVerifyExitsTest do
        use ExUnit.Case

        test "fails" do
          {verify_instance_fn, verify_instance_stacktrace_entry} =
            with_call_stacktrace_entry do
              fn _instance -> exit(:boom) end
            end

          {:ok, instance} = FakeProtocol.start(verify_instance: verify_instance_fn)

          send(__MODULE__, {:verify_instance, verify_instance_stacktrace_entry})
          send(__MODULE__, {:instance, instance})
        end
      end

      Process.register(self(), StartInstanceTestEndVerifyExitsTest)

      assert io = assert_test_run_failure()
      assert_received {:verify_instance, verify_instance_stacktrace_entry}
      assert_received {:instance, {FakeProtocol, instance_pid} = instance}

      {_io, stacktrace} =
        assert_test_failure_io io,
                               "** (exit) :boom",
                               stacktrace: [
                                 ^verify_instance_stacktrace_entry
                                 | _full_trace
                               ]

      assert List.last(stacktrace) =~ "ExUnit.OnExitHandler"
      assert TestServer.InstanceManager.fetch_instance_entry(instance) == {:error, :not_found}
      refute Process.alive?(instance_pid)
    end

    test "when test ends when protocol module stop raises exception" do
      defmodule StartInstanceTestEndStoppingInstanceFailsTest do
        use ExUnit.Case

        test "fails" do
          {:ok, instance} =
            FakeProtocol.start(
              verify_instance: fn _instance ->
                Process.put({unquote(__MODULE__).FakeProtocol, :raise_on_stop}, true)

                :ok
              end
            )

          send(__MODULE__, {:instance, instance})
        end
      end

      Process.register(self(), StartInstanceTestEndStoppingInstanceFailsTest)

      assert io = assert_test_run_failure()
      assert_received {:instance, {FakeProtocol, instance_pid} = instance}

      {_io, stacktrace} =
        assert_test_failure_io io,
                               "** (RuntimeError) boom",
                               stacktrace: [
                                 ^FakeProtocol.stop_raise_stacktrace_entry()
                                 | _full_trace
                               ]

      assert List.last(stacktrace) =~ "ExUnit.OnExitHandler"
      assert TestServer.InstanceManager.fetch_instance_entry(instance) == {:error, :not_found}
      refute Process.alive?(instance_pid)
    end

    test "when test ends when there are multiple error reports" do
      defmodule StartInstanceTestEndVerifyManyErrorsTest do
        use ExUnit.Case

        test "fails" do
          {:ok, instance} = FakeProtocol.start()
          stacktrace = [unquote(Macro.escape(@dummy_stacktrace_entry))]
          error_1 = {RuntimeError.exception("exception 1"), stacktrace}
          _message_1 = TestServer.report_error(instance, error_1, log: false)
          error_2 = {RuntimeError.exception("exception 2"), stacktrace}
          _message_2 = TestServer.report_error(instance, error_2, log: false)

          send(__MODULE__, {:instance, instance})
          send(__MODULE__, {:error, error_1})
        end
      end

      Process.register(self(), StartInstanceTestEndVerifyManyErrorsTest)

      assert io = assert_test_run_failure()
      assert_received {:instance, {FakeProtocol, instance_pid} = instance}
      assert_received {:error, {error_1, _stacktrace}}

      assert_test_failure_io io,
                             "** (RuntimeError) #{Exception.message(error_1)}",
                             stacktrace: [@dummy_stacktrace_entry]

      assert TestServer.InstanceManager.fetch_instance_entry(instance) == {:error, :not_found}
      refute Process.alive?(instance_pid)
    end

    test "when test ends when error reported inside verification" do
      defmodule StartInstanceTestEndErrorDuringVerifyTest do
        use ExUnit.Case

        test "fails" do
          FakeProtocol.start(
            verify_instance: fn instance ->
              stacktrace = [unquote(Macro.escape(@dummy_stacktrace_entry))]
              error = {ArgumentError.exception("verification exception"), stacktrace}
              _message = TestServer.report_error(instance, error, log: false)

              :ok
            end
          )
        end
      end

      assert io = assert_test_run_failure()

      assert_test_failure_io io,
                             "** (ArgumentError) verification exception",
                             stacktrace: [@dummy_stacktrace_entry]
    end
  end

  describe "assert_instance_alive!/2" do
    test "when instance entry running when process is not alive" do
      {{:ok, instance}, start_stacktrace_entry} =
        with_call_stacktrace_entry do
          FakeProtocol.start()
        end

      :ok = delete_instance_entry_on_exit(instance)
      manager_pid = Process.whereis(TestServer.InstanceManager)
      {FakeProtocol, instance_pid} = instance
      monitor = Process.monitor(instance_pid)

      task =
        with_suspended_process(manager_pid, fn ->
          task =
            Task.async(fn ->
              assert_raise_at_call RuntimeError,
                                   """
                                   expected #{TestServer.format_instance(instance)} to be running, but it exited

                                   killed
                                   """,
                                   stacktrace: [
                                     ^FakeProtocol.start_stacktrace_entry(),
                                     ^start_stacktrace_entry
                                   ] do
                FakeProtocol.assert_instance_alive!(instance)
              end
            end)

          :ok = subscribe_message_inbox(manager_pid)

          assert_receive {^manager_pid, {:"$gen_call", _from, {:fetch_entry, ^instance}}}
          assert Process.exit(instance_pid, :kill)
          assert_receive {:DOWN, ^monitor, :process, ^instance_pid, :killed}

          task
        end)

      assert {exception, _stacktrace} = Task.await(task)

      assert Exception.message(exception) =~
               "expected #{TestServer.format_instance(instance)} to be running, but it exited"
    end

    test "when instance running" do
      {:ok, instance} = FakeProtocol.start()

      assert entry = FakeProtocol.assert_instance_alive!(instance)
      assert entry.status == :running
      assert entry.instance == instance
    end

    test "when instance stopped" do
      {:ok, instance} = FakeProtocol.start()

      {:ok, stop_stacktrace_entry} =
        with_call_stacktrace_entry do
          FakeProtocol.stop(instance)
        end

      assert_raise_at_call RuntimeError,
                           """
                           expected #{TestServer.format_instance(instance)} to be running, but it was stopped

                           Stopped at #{format_stacktrace_entry(stop_stacktrace_entry)}
                           """ do
        FakeProtocol.assert_instance_alive!(instance)
      end
    end

    test "when instance exited" do
      false = Process.flag(:trap_exit, true)

      {{:ok, instance}, start_stacktrace_entry} =
        with_call_stacktrace_entry do
          FakeProtocol.start()
        end

      {FakeProtocol, instance_pid} = instance
      monitor = Process.monitor(instance_pid)
      :ok = delete_instance_entry_on_exit(instance)

      assert Process.exit(instance_pid, :kill)
      assert_receive {:DOWN, ^monitor, :process, ^instance_pid, :killed}

      assert_raise_at_call RuntimeError,
                           """
                           expected #{TestServer.format_instance(instance)} to be running, but it exited

                           killed
                           """,
                           stacktrace: [
                             ^FakeProtocol.start_stacktrace_entry(),
                             ^start_stacktrace_entry
                           ] do
        FakeProtocol.assert_instance_alive!(instance)
      end
    end

    test "when instance doesn't exist" do
      instance = {FakeProtocol, self()}

      assert_raise_at_call RuntimeError,
                           "expected #{TestServer.format_instance(instance)} to be a TestServer-managed instance" do
        FakeProtocol.assert_instance_alive!(instance)
      end
    end
  end

  describe "fetch_protocol_instance!/3" do
    test "with multiple instances" do
      {{:ok, instance_1}, start_stacktrace_entry_1} =
        with_call_stacktrace_entry do
          FakeProtocol.start()
        end

      {instance_2, start_stacktrace_entry_2} = nested_fake_protocol_start_call()

      assert_raise_at_call RuntimeError,
                           """
                           expected exactly one instance to be running, got 2

                           Pass the instance to #{Exception.format_mfa(FakeProtocol, :stop, 1)} when running multiple instances.

                           The following instances are currently running:

                             #1: #{TestServer.format_instance(instance_1)}
                                 started at #{format_stacktrace_entry(start_stacktrace_entry_1)}

                             #2: #{TestServer.format_instance(instance_2)}
                                 started at #{format_stacktrace_entry(start_stacktrace_entry_2)}
                           """ do
        FakeProtocol.stop()
      end
    end

    defp nested_fake_protocol_start_call do
      with_call_stacktrace_entry do
        FakeProtocol.start!()
      end
    end

    test "with multiple instances when stacktrace is truncated by system" do
      {{:ok, instance_1}, start_stacktrace_entry} =
        with_call_stacktrace_entry do
          FakeProtocol.start()
        end

      previous_depth = :erlang.system_flag(:backtrace_depth, 4)

      instance_2 =
        try do
          FakeProtocol.start!()
        after
          :erlang.system_flag(:backtrace_depth, previous_depth)
        end

      assert_raise_at_call RuntimeError,
                           """
                           expected exactly one instance to be running, got 2

                           Pass the instance to #{Exception.format_mfa(FakeProtocol, :stop, 1)} when running multiple instances.

                           The following instances are currently running:

                             #1: #{TestServer.format_instance(instance_1)}
                                 started at #{format_stacktrace_entry(start_stacktrace_entry)}

                             #2: #{TestServer.format_instance(instance_2)}
                                 started at #{format_stacktrace_entry(FakeProtocol.start_bang_stacktrace_entry())}
                           """ do
        FakeProtocol.stop()
      end
    end
  end

  describe "stop_instance/2" do
    test "when instance doesn't exist" do
      instance = {FakeProtocol, self()}

      assert_raise_at_call RuntimeError,
                           "expected #{TestServer.format_instance(instance)} to be a TestServer-managed instance" do
        FakeProtocol.stop(instance)
      end
    end

    test "with stopped instance" do
      {:ok, instance} = FakeProtocol.start()

      {:ok, stop_stacktrace_entry} =
        with_call_stacktrace_entry do
          FakeProtocol.stop(instance)
        end

      assert_raise_at_call RuntimeError,
                           """
                           expected #{TestServer.format_instance(instance)} to be running, but it was stopped

                           Stopped at #{format_stacktrace_entry(stop_stacktrace_entry)}
                           """ do
        FakeProtocol.stop(instance)
      end
    end

    test "with stopped instance when stacktrace is truncated by system" do
      {:ok, instance} = FakeProtocol.start()
      previous_depth = :erlang.system_flag(:backtrace_depth, 4)

      try do
        :ok = FakeProtocol.stop(instance)
      after
        :erlang.system_flag(:backtrace_depth, previous_depth)
      end

      assert_raise_at_call RuntimeError,
                           "expected #{TestServer.format_instance(instance)} to be running, but it was stopped" do
        FakeProtocol.stop(instance)
      end
    end

    test "with exited instance" do
      {{:ok, instance}, start_stacktrace_entry} =
        with_call_stacktrace_entry do
          FakeProtocol.start()
        end

      :ok = delete_instance_entry_on_exit(instance)
      {FakeProtocol, instance_pid} = instance
      monitor = Process.monitor(instance_pid)

      assert Process.exit(instance_pid, :shutdown)
      assert_receive {:DOWN, ^monitor, :process, ^instance_pid, :shutdown}

      assert_raise_at_call RuntimeError,
                           """
                           expected #{TestServer.format_instance(instance)} to be running, but it exited

                           shutdown
                           """,
                           stacktrace: [
                             ^FakeProtocol.start_stacktrace_entry(),
                             ^start_stacktrace_entry
                           ] do
        FakeProtocol.stop(instance)
      end
    end

    test "with running instance when instance process not alive" do
      {{:ok, instance}, start_stacktrace_entry} =
        with_call_stacktrace_entry do
          FakeProtocol.start()
        end

      :ok = delete_instance_entry_on_exit(instance)
      {FakeProtocol, instance_pid} = instance
      manager_pid = Process.whereis(TestServer.InstanceManager)
      monitor = Process.monitor(instance_pid)

      task =
        with_suspended_process(manager_pid, fn ->
          task =
            Task.async(fn ->
              assert_raise_at_call RuntimeError,
                                   """
                                   expected #{TestServer.format_instance(instance)} to be running, but it exited

                                   shutdown
                                   """,
                                   stacktrace: [
                                     ^FakeProtocol.start_stacktrace_entry(),
                                     ^start_stacktrace_entry
                                   ] do
                FakeProtocol.stop(instance)
              end
            end)

          :ok = subscribe_message_inbox(manager_pid)

          assert_receive {^manager_pid,
                          {:"$gen_call", _from, {:stop_instance, ^instance, _stacktrace}}}

          assert Process.exit(instance_pid, :shutdown)
          assert_receive {:DOWN, ^monitor, :process, ^instance_pid, :shutdown}

          task
        end)

      assert {exception, _stacktrace} = Task.await(task)

      assert Exception.message(exception) =~
               "expected #{TestServer.format_instance(instance)} to be running, but it exited"
    end

    test "with running instance when exits abnormally" do
      {{:ok, instance}, start_stacktrace_entry} =
        with_call_stacktrace_entry do
          FakeProtocol.start()
        end

      :ok = delete_instance_entry_on_exit(instance)
      {FakeProtocol, instance_pid} = instance
      supervisor_pid = Process.whereis(TestServer.InstanceSupervisor)
      monitor = Process.monitor(instance_pid)

      task =
        with_suspended_process(supervisor_pid, fn ->
          task =
            Task.async(fn ->
              assert_raise_at_call RuntimeError,
                                   """
                                   expected #{TestServer.format_instance(instance)} to be running, but it exited

                                   killed
                                   """,
                                   stacktrace: [
                                     ^FakeProtocol.start_stacktrace_entry(),
                                     ^start_stacktrace_entry
                                   ] do
                FakeProtocol.stop(instance)
              end
            end)

          :ok = subscribe_message_inbox(supervisor_pid)

          assert_receive {^supervisor_pid,
                          {:"$gen_call", _from, {:terminate_child, ^instance_pid}}}

          assert Process.exit(instance_pid, :kill)
          assert_receive {:DOWN, ^monitor, :process, ^instance_pid, :killed}

          task
        end)

      assert {exception, _stacktrace} = Task.await(task)

      assert Exception.message(exception) =~
               "expected #{TestServer.format_instance(instance)} to be running, but it exited"
    end
  end

  describe "validate_port!/2" do
    test "with invalid `:port` option" do
      assert_raise ArgumentError,
                   "expected :port to be an integer from 0 to 65535, got: :invalid",
                   fn -> TestServer.validate_port!([port: :invalid], current_stacktrace()) end

      assert_raise ArgumentError,
                   "expected :port to be an integer from 0 to 65535, got: 65536",
                   fn -> TestServer.validate_port!([port: 65_536], current_stacktrace()) end
    end

    test "with missing `:port` option" do
      assert TestServer.validate_port!([], current_stacktrace()) == 0
    end

    test "with `:port` option" do
      assert TestServer.validate_port!([port: 4040], current_stacktrace()) == 4040
    end
  end

  describe "validate_ip!/2" do
    test "with invalid `:ipfamily` option" do
      assert_raise ArgumentError,
                   "expected :ipfamily to be one of :inet or :inet6, got: :invalid",
                   fn -> TestServer.validate_ip!([ipfamily: :invalid], current_stacktrace()) end
    end

    test "with `ipfamily: :inet6` and invalid `:ip` option" do
      assert_raise ArgumentError,
                   "expected :ip to be an IPv6 tuple, got: {127, 0, 0, 1}",
                   fn ->
                     TestServer.validate_ip!(
                       [ip: {127, 0, 0, 1}, ipfamily: :inet6],
                       current_stacktrace()
                     )
                   end
    end

    test "with `ipfamily: :inet` and invalid `:ip` option" do
      assert_raise ArgumentError,
                   "expected :ip to be an IPv4 tuple, got: {0, 0, 0, 0, 0, 0, 0, 1}",
                   fn ->
                     TestServer.validate_ip!(
                       [ip: {0, 0, 0, 0, 0, 0, 0, 1}, ipfamily: :inet],
                       current_stacktrace()
                     )
                   end
    end

    test "with invalid `:ip` option" do
      assert_raise ArgumentError,
                   "expected :ip to be an IP tuple, :any, or :loopback, got: :invalid",
                   fn -> TestServer.validate_ip!([ip: :invalid], current_stacktrace()) end
    end

    test "with no options" do
      assert TestServer.validate_ip!([], current_stacktrace()) == {:inet, :loopback}
    end

    test "with `:ipfamily` option" do
      assert TestServer.validate_ip!([ipfamily: :inet6], current_stacktrace()) ==
               {:inet6, :loopback}

      assert TestServer.validate_ip!([ipfamily: :inet], current_stacktrace()) ==
               {:inet, :loopback}

      assert TestServer.validate_ip!(
               [ipfamily: :inet6, ip: {0, 0, 0, 0, 0, 0, 0, 1}],
               current_stacktrace()
             ) ==
               {:inet6, {0, 0, 0, 0, 0, 0, 0, 1}}

      assert TestServer.validate_ip!([ipfamily: :inet, ip: {127, 0, 0, 1}], current_stacktrace()) ==
               {:inet, {127, 0, 0, 1}}
    end

    test "with `:ip` option" do
      assert TestServer.validate_ip!([ip: {127, 0, 0, 1}], current_stacktrace()) ==
               {:inet, {127, 0, 0, 1}}
    end
  end

  describe "add_host/2" do
    setup do
      assert_inet_db_lookup_reset()

      :ok
    end

    # Remove when Elixir 1.18 is required
    if Version.match?(System.version(), "< 1.18.0") do
      setup do
        {:ok, test_pid: self()}
      end
    end

    test "with invalid `:host` option" do
      assert_raise ArgumentError,
                   "expected :host to be a binary, got: :invalid",
                   fn -> TestServer.add_host([host: :invalid], current_stacktrace()) end

      assert_raise ArgumentError,
                   "expected :host to be a binary, got: nil",
                   fn -> TestServer.add_host([host: nil], current_stacktrace()) end

      assert_raise UnicodeConversionError,
                   "incomplete encoding starting at <<225>>",
                   fn -> TestServer.add_host([host: <<225>>], current_stacktrace()) end
    end

    test "with no `:host` option" do
      assert TestServer.add_host([], current_stacktrace()) == "localhost"
    end

    test "with `host: \"localhost\"` option" do
      assert TestServer.add_host([host: "localhost"], current_stacktrace()) == "localhost"

      assert TestServer.add_host([host: "localhost", ip: {127, 0, 0, 1}], current_stacktrace()) ==
               "localhost"

      assert TestServer.add_host(
               [host: "localhost", ip: {0, 0, 0, 0, 0, 0, 0, 1}],
               current_stacktrace()
             ) ==
               "localhost"
    end

    test "with `:host` option with existing host with different IP" do
      lookup = :inet_db.res_option(:lookup)

      assert_raise ArgumentError,
                   "expected :host not to resolve to an IP address, got: [{127, 0, 0, 1}]",
                   fn ->
                     TestServer.add_host(
                       [host: "localhost", ip: {127, 0, 0, 2}],
                       current_stacktrace()
                     )
                   end

      assert :inet_db.res_option(:lookup) == lookup
    end

    test "with `:host` option with existing host in registrations with different IP" do
      assert TestServer.add_host(
               [host: "existing-registration.test", ip: {127, 0, 0, 2}],
               current_stacktrace()
             ) ==
               "existing-registration.test"

      assert_raise ArgumentError,
                   "expected :host not to resolve to an IP address, got: [{127, 0, 0, 2}]",
                   fn ->
                     TestServer.add_host(
                       [host: "EXISTING-REGISTRATION.test"],
                       current_stacktrace()
                     )
                   end
    end

    test "with `:host` option with existing hosts in :inet_db :file with different IP" do
      :ok = :inet_db.add_host({127, 0, 0, 2}, [~c"existing-inetdb.test"])

      on_exit(fn ->
        assert inet_db_hosts() == [{{127, 0, 0, 2}, [~c"existing-inetdb.test"]}]
        assert :inet_db.del_host({127, 0, 0, 2}) == :ok
      end)

      assert_raise ArgumentError,
                   "expected :host not to resolve to an IP address, got: [{127, 0, 0, 2}]",
                   fn ->
                     TestServer.add_host([host: "EXISTING-INETDB.test"], current_stacktrace())
                   end
    end

    test "with `:host` option" do
      assert TestServer.add_host([host: "host.test"], current_stacktrace()) == "host.test"

      assert :inet_db.res_option(:lookup) == [:file, :native]
      assert inet_db_host_ips(~c"host.test") == [{127, 0, 0, 1}]
    end

    test "with `:host` option and `ipfamily: :inet6`" do
      assert TestServer.add_host(
               [host: "host-inet6.test", ipfamily: :inet6],
               current_stacktrace()
             ) ==
               "host-inet6.test"

      assert inet_db_host_ips(~c"host-inet6.test") == [{0, 0, 0, 0, 0, 0, 0, 1}]
    end

    test "with `:host` option and `:ip` option" do
      private_inet_ip = Application.fetch_env!(:test_server, :private_inet_ip)

      assert TestServer.add_host(
               [host: "host-ip.test", ip: private_inet_ip],
               current_stacktrace()
             ) ==
               "host-ip.test"

      assert inet_db_host_ips(~c"host-ip.test") == [private_inet_ip]
    end

    test "with `:host` option with existing host with same IP in registrations" do
      assert TestServer.add_host([host: "existing-host-ip.test"], current_stacktrace()) ==
               "existing-host-ip.test"

      assert TestServer.add_host([host: "existing-host-ip.test"], current_stacktrace()) ==
               "existing-host-ip.test"
    end

    test "with `:host` option with existing hosts with same IP in :inet_db" do
      :ok = :inet_db.add_host({127, 0, 0, 1}, [~c"existing.test"])

      on_exit(fn ->
        assert_inet_db_host_release("existing-host-ip-inetdb.test")
        assert inet_db_hosts() == [{{127, 0, 0, 1}, [~c"existing.test"]}]
        assert :inet_db.del_host({127, 0, 0, 1}) == :ok
      end)

      assert TestServer.add_host([host: "existing-host-ip-inetdb.test"], current_stacktrace()) ==
               "existing-host-ip-inetdb.test"

      assert inet_db_host_ips(~c"existing-host-ip-inetdb.test") == [{127, 0, 0, 1}]
    end

    test "with `:host` option with multiple processes", %{test_pid: test_pid} do
      {:ok, task_1} =
        Task.start_link(fn ->
          assert TestServer.add_host([host: "shared.test"], current_stacktrace()) == "shared.test"

          assert TestServer.add_host(
                   [host: "shared.test", ipfamily: :inet6],
                   current_stacktrace()
                 ) ==
                   "shared.test"

          assert TestServer.add_host([host: "task1.test"], current_stacktrace()) == "task1.test"

          assert TestServer.add_host(
                   [host: "task1-other-ip.test", ip: {127, 0, 0, 2}],
                   current_stacktrace()
                 ) ==
                   "task1-other-ip.test"

          send(test_pid, {:done, self()})

          assert_receive :stop
        end)

      {:ok, task_2} =
        Task.start_link(fn ->
          assert TestServer.add_host([host: "shared.test"], current_stacktrace()) == "shared.test"
          assert TestServer.add_host([host: "task2.test"], current_stacktrace()) == "task2.test"

          send(test_pid, {:done, self()})

          assert_receive :stop
        end)

      assert monitor_1 = Process.monitor(task_1)
      assert_receive {:done, ^task_1}
      assert monitor_2 = Process.monitor(task_2)
      assert_receive {:done, ^task_2}

      assert inet_db_host_ips(~c"task2.test") == [{127, 0, 0, 1}]

      send(task_2, :stop)

      assert_receive {:DOWN, ^monitor_2, :process, ^task_2, _reason}
      assert_inet_db_host_release("task2.test")

      assert [_ip_1, _ip_2] = ips = inet_db_host_ips(~c"shared.test")
      assert {127, 0, 0, 1} in ips
      assert {0, 0, 0, 0, 0, 0, 0, 1} in ips
      assert inet_db_host_ips(~c"task1.test") == [{127, 0, 0, 1}]
      assert inet_db_host_ips(~c"task1-other-ip.test") == [{127, 0, 0, 2}]
      assert :inet_db.res_option(:lookup) == [:file, :native]

      send(task_1, :stop)

      assert_receive {:DOWN, ^monitor_1, :process, ^task_1, _reason}
      assert_inet_db_lookup_reset()
    end

    test "with `:host` option when there is a dead process", %{test_pid: test_pid} do
      {:ok, task_pid} =
        Task.start(fn ->
          assert TestServer.add_host([host: "dead-process.test"], current_stacktrace()) ==
                   "dead-process.test"

          send(test_pid, {:done, self()})

          assert_receive :stop
        end)

      assert monitor = Process.monitor(task_pid)
      assert_receive {:done, ^task_pid}
      assert inet_db_host_ips(~c"dead-process.test") == [{127, 0, 0, 1}]

      assert Process.exit(task_pid, :kill)
      assert_receive {:DOWN, ^monitor, :process, ^task_pid, _reason}

      assert TestServer.add_host([host: "alive-process.test"], current_stacktrace()) ==
               "alive-process.test"

      assert inet_db_host_ips(~c"dead-process.test") == []
    end

    test "with `:host` option when InetDB instance terminates" do
      ip = {127, 0, 0, 2}
      aliases = [~c"inetdb-other-host.test", ~c"inetdb-shared.test"]
      :ok = :inet_db.add_host(ip, aliases)
      on_exit(fn -> :ok = :inet_db.del_host(ip) end)

      assert TestServer.add_host([host: "INETDB-SHARED.test", ip: ip], current_stacktrace()) ==
               "INETDB-SHARED.test"

      assert TestServer.add_host([host: "owned.test"], current_stacktrace()) ==
               "owned.test"

      assert :inet_db.res_option(:lookup) == [:file, :native]
      assert {ip, aliases} in inet_db_hosts()

      on_exit(fn -> Supervisor.restart_child(TestServer.Supervisor, TestServer.InetDB) end)

      assert :ok = Supervisor.terminate_child(TestServer.Supervisor, TestServer.InetDB)

      assert :inet_db.res_option(:lookup) == [:native]
      assert inet_db_hosts() == [{ip, aliases}]
    end

    test "with `:host` option when InetDB instance terminates with no registrations" do
      on_exit(fn -> Supervisor.restart_child(TestServer.Supervisor, TestServer.InetDB) end)

      assert :ok = Supervisor.terminate_child(TestServer.Supervisor, TestServer.InetDB)
      assert :inet_db.res_option(:lookup) == [:native]
    end
  end

  # Prevents the normal TestServer on_exit callback from running by overriding
  # it
  def delete_instance_entry_on_exit(instance) do
    ExUnit.Callbacks.on_exit({TestServer, instance}, fn ->
      case TestServer.InstanceManager.delete_instance_entry(instance) do
        {:ok, _entry} -> :ok
        {:error, :not_found} -> {:error, :not_found}
      end
    end)
  end

  defp with_suspended_process(pid, fun) do
    :ok = :sys.suspend(pid)

    try do
      fun.()
    after
      :sys.resume(pid)
    end
  end

  defp subscribe_message_inbox(pid) do
    test_pid = self()

    Task.start_link(fn ->
      Enum.reduce(0..100, 0, fn _, index ->
        send_messages(test_pid, pid, index)
      end)
    end)

    :ok
  end

  defp send_messages(test_pid, pid, index) do
    case Process.alive?(pid) do
      true ->
        :timer.sleep(1)

        {:messages, messages} = Process.info(pid, :messages)

        Enum.each(
          Enum.slice(messages, index..-1//1),
          fn message -> send(test_pid, {pid, message}) end
        )

        length(messages)

      false ->
        exit(:normal)
    end
  end

  defp current_stacktrace do
    {:current_stacktrace, [{Process, :info, _, _}, _ | stacktrace]} =
      Process.info(self(), :current_stacktrace)

    stacktrace
  end

  defp assert_inet_db_lookup_reset(attempts \\ 10)

  defp assert_inet_db_lookup_reset(0) do
    flunk(
      "expected :inet_db lookup to be [:native], got: #{inspect(:inet_db.res_option(:lookup))}"
    )
  end

  defp assert_inet_db_lookup_reset(attempts) do
    case :inet_db.res_option(:lookup) do
      [:native] ->
        assert inet_db_hosts() == []
        :ok

      [:file | _rest] ->
        Process.sleep(10)
        assert_inet_db_lookup_reset(attempts - 1)
    end
  end

  defp inet_db_hosts do
    :inet_db.get_rc()
    |> Enum.map(fn
      {:host, ip, names} -> {ip, names}
      _entry -> nil
    end)
    |> Enum.reject(&is_nil/1)
  end

  defp inet_db_host_ips(host) do
    for {ip, names} <- inet_db_hosts(), host in names, do: ip
  end

  defp assert_inet_db_host_release(host, attempts \\ 10)

  defp assert_inet_db_host_release(host, 0) do
    flunk("expected #{inspect(host)} to be released from inet_db")
  end

  defp assert_inet_db_host_release(host, attempts) when attempts > 0 do
    case Enum.any?(inet_db_hosts(), fn {_ip, names} -> String.to_charlist(host) in names end) do
      true ->
        Process.sleep(10)
        assert_inet_db_host_release(host, attempts - 1)

      false ->
        :ok
    end
  end
end
