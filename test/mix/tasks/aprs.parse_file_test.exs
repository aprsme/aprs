defmodule Mix.Tasks.Aprs.ParseFileTest do
  # Safe to run concurrently: `Mix.Shell.Process` sends shell output to the
  # process that produced it, the run happens in the test process, and the
  # input and output paths are per-test.
  use ExUnit.Case, async: true

  alias Mix.Tasks.Aprs.ParseFile

  @good "N0CALL-9>APRS,TCPIP*:!4903.50N/07201.75W>Test"

  setup do
    dir = Path.join(System.tmp_dir!(), "aprs_parse_file_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)

    Mix.shell(Mix.Shell.Process)

    %{input: Path.join(dir, "packets.txt"), output: Path.join(dir, "failures.jsonl")}
  end

  test "logs failing lines and skips comments and blanks", %{input: input, output: output} do
    File.write!(input, """
    # aprsc 2.1.19 test server

    N0CALL-9>APRS,TCPIP*:!4903.50N/07201.75W>Test
    totally bogus line
    N0CALL>APRS:@nonsense
    """)

    ParseFile.run([input, "--output", output])

    assert [hard, payload] = output |> File.read!() |> String.split("\n", trim: true)

    assert hard =~ ~s("seq":1)
    assert hard =~ ~s("raw":"totally bogus line")
    assert hard =~ ~s("error":"invalid_packet")

    assert payload =~ ~s("seq":2)
    assert payload =~ ~s("error":"payload: Invalid timestamped position format")
  end

  test "--hard-errors-only skips payload failures", %{input: input, output: output} do
    File.write!(input, "N0CALL>APRS:@nonsense\ntotally bogus line\n")

    ParseFile.run([input, "--output", output, "--hard-errors-only"])

    assert [failure] = output |> File.read!() |> String.split("\n", trim: true)
    assert failure =~ ~s("raw":"totally bogus line")
  end

  test "handles lines that are not valid utf8", %{input: input, output: output} do
    File.write!(input, <<"totally bogus ", 0xFF, "\n">>)

    ParseFile.run([input, "--output", output])

    assert [failure] = output |> File.read!() |> String.split("\n", trim: true)
    assert failure =~ ~s("raw":"totally bogus \\\\xFF")
  end

  test "exits when the input file is missing", %{input: input, output: output} do
    assert catch_exit(ParseFile.run([input, "--output", output])) == {:shutdown, 1}
  end

  test "exits when no input file is given", %{output: output} do
    assert catch_exit(ParseFile.run(["--output", output])) == {:shutdown, 1}
    assert_receive {:mix_shell, :error, ["Error: input file not found: (none given)"]}
  end

  test "reports the packet and failure counts and the output path", %{input: input, output: output} do
    File.write!(input, "#{@good}\n#{@good}\ntotally bogus line\n")

    assert ParseFile.run([input, "--output", output]) == :ok

    assert_received {:mix_shell, :info, ["Read 3 packets: 2 parsed, 1 failed\nFailures: " <> ^output]}
  end

  test "reports zero counts for an empty file", %{input: input, output: output} do
    File.write!(input, "")

    ParseFile.run([input, "--output", output])

    assert_received {:mix_shell, :info, ["Read 0 packets: 0 parsed, 0 failed\nFailures: " <> ^output]}
  end

  test "reports every packet as failed when none parse", %{input: input, output: output} do
    File.write!(input, "bogus one\nbogus two\n")

    ParseFile.run([input, "--output", output])

    assert_received {:mix_shell, :info, ["Read 2 packets: 0 parsed, 2 failed\nFailures: " <> ^output]}
  end

  test "numbers failures from 1 in the order they occur", %{input: input, output: output} do
    File.write!(input, "#{@good}\nbogus one\n#{@good}\nbogus two\n")

    ParseFile.run([input, "--output", output])

    assert [first, second] = output |> File.read!() |> String.split("\n", trim: true)
    assert first =~ ~s("seq":1,)
    assert first =~ ~s("raw":"bogus one")
    assert second =~ ~s("seq":2,)
    assert second =~ ~s("raw":"bogus two")
  end

  test "writes failures to the path given with -o", %{input: input, output: output} do
    File.write!(input, "bogus one\n")

    ParseFile.run([input, "-o", output])

    assert output |> File.read!() |> String.contains?(~s("raw":"bogus one"))
  end

  test "creates the output directory when it does not exist", %{input: input, output: output} do
    nested = Path.join([Path.dirname(output), "a", "b", "failures.jsonl"])
    File.write!(input, "bogus one\n")

    ParseFile.run([input, "--output", nested])

    assert File.exists?(nested)
  end

  test "names the missing input file in the error", %{input: input, output: output} do
    catch_exit(ParseFile.run([input, "--output", output]))

    assert_received {:mix_shell, :error, ["Error: input file not found: " <> ^input]}
  end

  test "describes itself in the task list" do
    assert Mix.Task.shortdoc(ParseFile) == "Parse APRS packets from a file and log the ones that fail"
  end
end
