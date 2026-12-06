defmodule TestServer.HTTP.Server.Bandit.AdapterTest do
  use ExUnit.Case
  doctest TestServer.HTTP.Server.Bandit.Adapter

  import TestServer.TestHelper
  import ExUnit.CaptureLog

  @options [scheme: :https, http_server: {TestServer.HTTP.Server.Bandit, []}]

  setup do
    {:ok, _} = Application.ensure_all_started(:bandit)

    instance = TestServer.HTTP.start!(@options)

    {:ok, instance: instance}
  end

  test "when adapter plug process crashes" do
    defmodule PlugProcessCrashTest do
      use ExUnit.Case

      test "fails" do
        false = Process.flag(:trap_exit, true)

        {{:ok, instance}, start_stacktrace_entry} =
          with_call_stacktrace_entry do
            TestServer.HTTP.start(unquote(@options))
          end

        TestServer.HTTP.handle(
          to: fn conn ->
            {TestServer.HTTP.Server.Bandit.Adapter, {plug_pid, _adapter}} = conn.adapter
            monitor = Process.monitor(plug_pid)

            conn = Plug.Conn.send_chunked(conn, 200)

            assert Process.exit(plug_pid, :boom)
            assert_receive {:DOWN, ^monitor, :process, ^plug_pid, plug_reason}, 1_000

            send(__MODULE__, {:plug_reason, plug_reason})

            # This must raise now that the plug pid is dead
            refute Plug.Conn.chunk(conn, "OK"), "instance did not crash"
          end
        )

        {TestServer.HTTP, instance_pid} = instance
        monitor = Process.monitor(instance_pid)

        assert {:error, _} = unquote(__MODULE__).http2_request(TestServer.HTTP.url())
        assert_receive {:DOWN, ^monitor, :process, ^instance_pid, _reason}, 1_000

        send(__MODULE__, {:instance, instance})
        send(__MODULE__, {:start, start_stacktrace_entry})
      end
    end

    Process.register(self(), PlugProcessCrashTest)

    assert {{io, stacktrace}, log} = with_log(fn -> assert_test_run_failure() end)
    assert_received {:instance, {TestServer.HTTP, instance_pid} = instance}
    assert_received {:start, start_stacktrace_entry}
    assert_received {:plug_reason, plug_reason}
    assert plug_reason == :boom

    assert_test_failure_io io,
                           """
                           ** (RuntimeError) expected #{TestServer.format_instance(instance)} to be running, but it exited

                           {:plug, :noproc}
                           """

    assert_stacktrace stacktrace, [{TestServer.HTTP, :start, 1, _}, ^start_stacktrace_entry]

    assert log =~ """
           GenServer #{inspect(instance_pid)} terminating
           ** (stop) {:plug, :noproc}
           """
  end

  test "Plug.Conn.send_resp/3" do
    TestServer.HTTP.handle(
      to: fn conn ->
        Plug.Conn.send_resp(conn, 200, "test")
      end
    )

    assert http2_request(TestServer.HTTP.url()) == {:ok, "test"}
  end

  test "Plug.Conn.send_file/3" do
    TestServer.HTTP.handle(
      to: fn conn ->
        Plug.Conn.send_file(conn, 200, __ENV__.file)
      end
    )

    expected = File.read!(__ENV__.file)

    assert {:ok, ^expected} = http2_request(TestServer.HTTP.url())
  end

  test "Plug.Conn.send_chunked/1 and Plug.Conn.chunk/1" do
    TestServer.HTTP.handle(
      to: fn conn ->
        conn = Plug.Conn.send_chunked(conn, 200)
        {:ok, conn} = Plug.Conn.chunk(conn, "Hello\n")
        {:ok, conn} = Plug.Conn.chunk(conn, "World")

        conn
      end
    )

    assert http2_request(TestServer.HTTP.url()) == {:ok, "Hello\nWorld"}
  end

  test "Plug.Conn.get_peer_data/1" do
    TestServer.HTTP.handle(
      to: fn conn ->
        assert %{address: {127, 0, 0, 1}} = Plug.Conn.get_peer_data(conn)

        Plug.Conn.resp(conn, 200, "OK")
      end
    )

    assert http2_request(TestServer.HTTP.url()) == {:ok, "OK"}
  end

  test "Plug.Conn.get_http_protocol/1" do
    TestServer.HTTP.handle(
      to: fn conn ->
        assert Plug.Conn.get_http_protocol(conn) == :"HTTP/2"
        Plug.Conn.send_resp(conn, 200, "OK")
      end
    )

    assert http2_request(TestServer.HTTP.url()) == {:ok, "OK"}
  end

  test "Plug.Conn.read_body/1" do
    TestServer.HTTP.handle(
      to: fn conn ->
        assert {:ok, body, conn} = Plug.Conn.read_body(conn)

        Plug.Conn.resp(conn, 200, body)
      end
    )

    assert http2_request(TestServer.HTTP.url(), method: :post, body: "test") == {:ok, "test"}
  end

  test "Plug.Conn.read_body/2 when returning `:more`" do
    TestServer.HTTP.handle("/",
      to: fn conn ->
        assert {:more, body, conn} = Plug.Conn.read_body(conn, length: 1)
        assert {:ok, rest, conn} = Plug.Conn.read_body(conn)

        Plug.Conn.resp(conn, 200, body <> rest)
      end
    )

    assert http2_request(TestServer.HTTP.url(), method: :post, body: "test") == {:ok, "test"}
  end

  def http2_request(url, options \\ []) do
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

      {:ok, %{status: _, body: body}} ->
        {:error, body}

      {:error, %Finch.Error{reason: :pool_not_available}} ->
        :timer.sleep(10)

        http2_request(url, options)

      {:error, reason} ->
        {:error, reason}
    end
  end
end
