defmodule TestServer.TestHelper do
  @moduledoc false

  import ExUnit.Assertions

  def format_stacktrace_entry({module, name, arity, location}) do
    file = Path.relative_to_cwd(location[:file])
    line = location[:line]

    "#{Exception.format_file_line(file, line)} #{format_mfa(module, name, arity)}"
  end

  def format_mfa(module, name, arity), do: Exception.format_mfa(module, name, arity)

  defmacro with_call_stacktrace_entry(do: {:fn, metadata, _} = expression) do
    file = __CALLER__.file |> Path.relative_to_cwd() |> String.to_charlist()
    line = Keyword.fetch!(metadata, :line)

    quote do
      fun = unquote(expression)
      info = Function.info(fun)

      {
        fun,
        {
          info[:module],
          info[:name],
          info[:arity],
          [file: unquote(file), line: unquote(line)]
        }
      }
    end
  end

  defmacro with_call_stacktrace_entry(do: {_, metadata, _} = call) do
    %{module: module, function: {name, arity}, file: file} = __CALLER__
    line = Keyword.fetch!(metadata, :line)
    file = file |> Path.relative_to_cwd() |> String.to_charlist()
    entry = {module, name, arity, [file: file, line: line]}

    quote do
      {unquote(call), unquote(Macro.escape(entry))}
    end
  end

  defmacro assert_raise_at_call(type, message_or_options \\ [], options \\ [],
             do: {_, metadata, _} = call
           ) do
    {bind_message, assert_message, options} =
      case {message_or_options, options} do
        {options, []} when is_list(options) ->
          {
            nil,
            nil,
            options
          }

        {expected_message, options} ->
          {
            quote(do: expected_message = unquote(expected_message)),
            quote(do: assert_message(Exception.message(exception), expected_message)),
            options
          }
      end

    line = Keyword.fetch!(metadata, :line)
    file = __CALLER__.file |> Path.relative_to_cwd() |> String.to_charlist()

    {expected_entries, bindings} =
      prepare_stacktrace_pattern(Keyword.get(options, :stacktrace, [:call]))

    quote location: :keep do
      unquote_splicing(bindings)

      unquote(bind_message)

      try do
        unquote(call)
      rescue
        exception in unquote(type) ->
          stacktrace = __STACKTRACE__

          actual_entries =
            Enum.map(stacktrace, fn
              {__MODULE__, _, _, location} = entry ->
                case location[:file] == unquote(file) and location[:line] == unquote(line) do
                  true -> :call
                  false -> unquote(__MODULE__).normalize_stacktrace_entry(entry)
                end

              entry ->
                unquote(__MODULE__).normalize_stacktrace_entry(entry)
            end)

          unquote(assert_message)
          assert unquote(expected_entries) = actual_entries

          {exception, stacktrace}

        exception ->
          flunk(
            "expected #{inspect(unquote(type))}, got: #{inspect(exception.__struct__)}\n\n#{Exception.format(:error, exception, __STACKTRACE__)}"
          )
      else
        _ -> flunk("expected #{inspect(unquote(type))} to be raised")
      end
    end
  end

  def normalize_stacktrace_entry({module, function, arity, location}) do
    location =
      location
      |> Map.new()
      |> Map.delete(:error_info)

    {module, function, arity, location}
  end

  defp prepare_stacktrace_pattern(entries) do
    prepare_entry = fn
      {operator, meta, [value]} = entry, bindings when operator in [:^, :@] ->
        entry =
          case operator do
            :^ -> value
            _ -> entry
          end

        expected = Macro.unique_var(:expected_entry, __MODULE__)

        binding =
          quote do
            unquote(expected) = unquote(__MODULE__).normalize_stacktrace_entry(unquote(entry))
          end

        {{:^, meta, [expected]}, [binding | bindings]}

      {:{}, meta, [module, function, arity, location]}, bindings when is_list(location) ->
        {{:{}, meta, [module, function, arity, {:%{}, [], location}]}, bindings}

      pattern, bindings ->
        {pattern, bindings}
    end

    {entries, bindings} =
      Enum.map_reduce(entries, [], fn
        {:|, meta, [head, tail]}, bindings ->
          {head, bindings} = prepare_entry.(head, bindings)

          {{:|, meta, [head, tail]}, bindings}

        entry, bindings ->
          prepare_entry.(entry, bindings)
      end)

    {entries, Enum.reverse(bindings)}
  end

  def assert_message(actual, %Regex{} = expected) do
    assert actual =~ expected
  end

  def assert_message(actual, expected) when is_binary(expected) do
    assert actual == expected
  end

  def assert_test_run_failure do
    config = ExUnit.configuration()
    formatters = Keyword.fetch!(config, :formatters)
    reply_to_ref = make_ref()
    reply_to = {self(), reply_to_ref}

    ExUnit.configure(
      formatters: [TestServer.FailureFormatter | formatters],
      test_server_failure_reply_to: reply_to
    )

    try do
      io =
        ExUnit.CaptureIO.capture_io(fn ->
          assert %{total: 1, failures: 1} = ExUnit.run()
        end)

      assert_received {^reply_to_ref, [{_kind, _reason, stacktrace}]}

      {io, stacktrace}
    after
      ExUnit.configure(formatters: formatters, test_server_failure_reply_to: nil)
    end
  end

  def assert_test_run_success do
    ExUnit.CaptureIO.capture_io(fn ->
      assert %{total: 1, failures: 0} = ExUnit.run()
    end)
  end

  defmacro assert_stacktrace(actual_stacktrace, expected_entries) do
    {expected_entries, bindings} = prepare_stacktrace_pattern(expected_entries)

    quote location: :keep do
      unquote_splicing(bindings)

      actual_entries =
        Enum.map(unquote(actual_stacktrace), &unquote(__MODULE__).normalize_stacktrace_entry/1)

      assert unquote(expected_entries) = actual_entries
    end
  end

  defmacro assert_test_failure_io(io, expected_io) do
    file = Path.relative_to_cwd(__CALLER__.file)

    quote location: :keep do
      actual_io =
        unquote(io)
        |> String.replace(~r/\e\[[\d;]*m/, "")
        |> String.split("\n")
        |> Enum.reduce_while(nil, fn
          "     #{unquote(file)}" <> _, nil ->
            {:cont, ""}

          _line, nil ->
            {:cont, nil}

          "     code:" <> _, io ->
            {:halt, io}

          "     stacktrace:" <> _, io ->
            {:halt, io}

          "Finished in" <> _, io ->
            {:halt, io}

          "     " <> line, "" ->
            {:cont, line}

          "     " <> line, io ->
            {:cont, io <> "\n" <> line}

          "", io ->
            {:cont, io <> "\n"}
        end)

      assert_message(actual_io, unquote(expected_io))
    end
  end
end
