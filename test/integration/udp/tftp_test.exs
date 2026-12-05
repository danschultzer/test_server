defmodule TestServer.Integration.UDP.TFTPTest do
  use ExUnit.Case, async: true

  # Remove when Elixir 1.18 is required
  if Version.match?(System.version(), "< 1.18.0") do
    setup do
      {:ok, test_pid: self()}
    end
  end

  test ":tftp.read_file/3", %{test_pid: test_pid} do
    file_content = String.duplicate("a", 513)

    TestServer.UDP.handle(
      to: fn data, state ->
        assert <<1::16, request::binary>> = data

        assert ["example.txt", "octet", "timeout", "1"] =
                 :binary.split(request, <<0>>, [:global, :trim])

        {:reply, <<6::16, "timeout", 0, "1", 0>>, state}
      end
    )

    TestServer.UDP.handle(
      to: fn data, state ->
        assert data == <<4::16, 0::16>>

        content = String.slice(file_content, 0, 512)

        {:reply, <<3::16, 1::16, content::binary>>, state}
      end
    )

    TestServer.UDP.handle(
      to: fn data, state ->
        assert data == <<4::16, 1::16>>

        content = String.slice(file_content, 512, 1)

        {:reply, <<3::16, 2::16, content::binary>>, state}
      end
    )

    # Remove when Elixir 1.15 is no longer supported.
    # OTP 24 does not reliably resend the final ACK during the test.
    if System.otp_release() != "24" do
      TestServer.UDP.handle(
        to: fn data, state ->
          assert data == <<4::16, 2::16>>

          {:ok, state}
        end
      )
    end

    TestServer.UDP.handle(
      to: fn data, state ->
        assert data == <<4::16, 2::16>>

        send(test_pid, :final_ack)

        {:ok, state}
      end
    )

    {host, port} = TestServer.UDP.address()
    options = [host: String.to_charlist(host), port: port] ++ [{~c"timeout", ~c"1"}]

    assert :tftp.read_file(~c"example.txt", :binary, options) == {:ok, file_content}

    assert_receive :final_ack, 1_000
  end
end
