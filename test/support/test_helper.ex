defmodule TestServer.TestHelper do
  @moduledoc false

  import ExUnit.Assertions

  def format_stacktrace_entry({:test, entry}) do
    format_stacktrace_entry(entry, "(test)")
  end

  def format_stacktrace_entry({module, name, arity, location}, suffix \\ nil) do
    file = Path.relative_to_cwd(location[:file])
    line = location[:line]

    "#{Exception.format_file_line(file, line)} #{suffix || format_mfa(module, name, arity)}"
  end

  def format_mfa(module, name, arity), do: Exception.format_mfa(module, name, arity)

  defmacro with_call_stacktrace_entry(do: {:fn, metadata, _} = expression) do
    file = __CALLER__.file |> Path.relative_to_cwd() |> String.to_charlist()
    line = Keyword.fetch!(metadata, :line)

    quote do
      fun = unquote(expression)
      info = Function.info(fun)

      frame =
        {info[:module], info[:name], info[:arity], [file: unquote(file), line: unquote(line)]}

      {fun, frame}
    end
  end

  defmacro with_call_stacktrace_entry(do: {_, metadata, _} = call) do
    %{module: module, function: {name, arity}, file: file} = __CALLER__
    line = Keyword.fetch!(metadata, :line)
    file = file |> Path.relative_to_cwd() |> String.to_charlist()
    frame = {module, name, arity, [file: file, line: line]}

    quote do
      {unquote(call), unquote(Macro.escape(frame))}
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
            quote(do: assert_exception_message(Exception.message(exception), expected_message)),
            options
          }
      end

    line = Keyword.fetch!(metadata, :line)
    file = __CALLER__.file |> Path.relative_to_cwd() |> String.to_charlist()

    prepare_frame = fn
      {:^, meta, [frame]}, bindings ->
        expected = Macro.unique_var(:expected_frame, __MODULE__)

        binding =
          quote do
            {module, function, arity, location} = unquote(frame)
            unquote(expected) = {module, function, arity, Map.new(location)}
          end

        {{:^, meta, [expected]}, [binding | bindings]}

      {:{}, meta, [module, function, arity, location]}, bindings when is_list(location) ->
        {{:{}, meta, [module, function, arity, {:%{}, [], location}]}, bindings}

      pattern, bindings ->
        {pattern, bindings}
    end

    {expected_stacktrace, bindings} =
      options
      |> Keyword.get(:stacktrace, [:call])
      |> Enum.map_reduce([], fn
        {:|, meta, [head, tail]}, bindings ->
          {head, bindings} = prepare_frame.(head, bindings)

          {{:|, meta, [head, tail]}, bindings}

        frame, bindings ->
          prepare_frame.(frame, bindings)
      end)

    quote location: :keep do
      unquote_splicing(Enum.reverse(bindings))

      unquote(bind_message)

      try do
        unquote(call)
      rescue
        exception in unquote(type) ->
          stacktrace = __STACKTRACE__

          frames =
            Enum.map(stacktrace, fn
              {__MODULE__, function, arity, location} ->
                case location[:file] == unquote(file) and location[:line] == unquote(line) do
                  true -> :call
                  false -> {__MODULE__, function, arity, Map.new(location)}
                end

              {module, function, arity, location} ->
                {module, function, arity, Map.new(location)}
            end)

          unquote(assert_message)
          assert unquote(expected_stacktrace) = frames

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

  def assert_exception_message(actual, %Regex{} = expected) do
    assert actual =~ expected
  end

  def assert_exception_message(actual, expected) when is_binary(expected) do
    assert actual == expected
  end

  def assert_test_run_failure do
    ExUnit.CaptureIO.capture_io(fn ->
      assert %{total: 1, failures: 1} = ExUnit.run()
    end)
  end

  def assert_test_run_success do
    ExUnit.CaptureIO.capture_io(fn ->
      assert %{total: 1, failures: 0} = ExUnit.run()
    end)
  end

  defmacro assert_test_failure_io(io, expected_message, options \\ []) do
    options = Keyword.validate!(options, [:stacktrace])
    file = Path.relative_to_cwd(__CALLER__.file)
    expected_stacktrace = Keyword.get(options, :stacktrace, quote(do: _))

    prepare_entry = fn
      {operator, meta, [value]} = entry, bindings when operator in [:^, :@] ->
        expression = (operator == :^ && value) || entry
        rendered = Macro.unique_var(:expected_entry, __MODULE__)

        assignment =
          quote do
            unquote(rendered) = unquote(__MODULE__).format_stacktrace_entry(unquote(expression))
          end

        {{:^, meta, [rendered]}, [{assignment, rendered} | bindings]}

      pattern, bindings ->
        {pattern, bindings}
    end

    {expanded_expected_stacktrace, bindings} =
      case expected_stacktrace do
        patterns when is_list(patterns) ->
          Enum.map_reduce(patterns, [], fn
            {:|, meta, [head, tail]}, bindings ->
              {head, bindings} = prepare_entry.(head, bindings)

              {{:|, meta, [head, tail]}, bindings}

            entry, bindings ->
              prepare_entry.(entry, bindings)
          end)

        pattern ->
          {pattern, []}
      end

    {assignments, rendered_pins} = bindings |> Enum.reverse() |> Enum.unzip()

    quote location: :keep do
      unquote_splicing(assignments)

      io = String.replace(unquote(io), ~r/\e\[[\d;]*m/, "")
      expected_message = unquote(expected_message)

      {actual_message, stacktrace} =
        io
        |> String.split("\n")
        |> Enum.reduce_while(nil, fn
          "  1) test" <> _, nil ->
            {:cont, nil}

          "     #{unquote(file)}" <> _, nil ->
            {:cont, {:io, ""}}

          _line, nil ->
            {:cont, nil}

          "     code:" <> _, {:io, io} ->
            {:cont, {:io, io}}

          "     stacktrace:" <> _, {:io, io} ->
            {:cont, {:stacktrace, io, []}}

          "Finished in" <> _, {:io, io} ->
            {:halt, {io, nil}}

          "       " <> trace, {:stacktrace, io, stacktrace} ->
            {:cont, {:stacktrace, io, stacktrace ++ [trace]}}

          "Finished in" <> _, {:stacktrace, io, stacktrace} ->
            {:halt, {io, stacktrace}}

          _line, {:stacktrace, io, stacktrace} ->
            {:cont, {:stacktrace, io, stacktrace}}

          "     " <> line, {:io, io} ->
            line = (io == "" && line) || "\n#{line}"

            {:cont, {:io, "#{io}#{line}"}}

          "", {:io, io} ->
            {:cont, {:io, "#{io}\n"}}
        end)

      assert_exception_message(actual_message, expected_message)

      case match?(unquote(expanded_expected_stacktrace), stacktrace) do
        true ->
          :ok

        false ->
          rendered_values =
            Map.new(
              Enum.zip(
                unquote(Macro.escape(rendered_pins)),
                [unquote_splicing(rendered_pins)]
              )
            )

          expected_stacktrace =
            unquote(Macro.escape(expanded_expected_stacktrace))
            |> Macro.prewalk(fn
              {:^, _, [variable]} = pin -> Map.get(rendered_values, variable, pin)
              node -> node
            end)

          raise ExUnit.AssertionError,
            message: "expected stacktrace to match IO",
            left: expected_stacktrace,
            right: stacktrace,
            context: {:match, []}
      end

      {io, stacktrace}
    end
  end
end
