defmodule TestServer.FailureFormatter do
  @moduledoc false
  use GenServer

  @impl true
  def init(options), do: {:ok, Keyword.fetch!(options, :test_server_failure_reply_to)}

  @impl true
  def handle_cast(
        {:test_finished, %ExUnit.Test{state: {:failed, failures}}},
        {pid, ref} = reply_to
      ) do
    send(pid, {ref, failures})

    {:noreply, reply_to}
  end

  def handle_cast(_event, reply_to), do: {:noreply, reply_to}
end
