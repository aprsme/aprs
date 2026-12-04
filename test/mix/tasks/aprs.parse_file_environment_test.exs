defmodule Mix.Tasks.Aprs.ParseFileEnvironmentTest do
  # Not async: these tests depend on process-global state, the working
  # directory and the set of Mix tasks already run, which concurrent tests share.
  use ExUnit.Case, async: false

  alias Mix.Tasks.Aprs.ParseFile

  setup do
    dir = Path.join(System.tmp_dir!(), "aprs_parse_file_env_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)

    Mix.shell(Mix.Shell.Process)

    input = Path.join(dir, "packets.txt")
    File.write!(input, "totally bogus line\n")

    %{dir: dir, input: input}
  end

  test "writes failures to tmp/aprs_parse_failures.jsonl when no output is given", %{dir: dir, input: input} do
    original = File.cwd!()
    on_exit(fn -> File.cd!(original) end)
    File.cd!(dir)

    ParseFile.run([input])

    assert_received {:mix_shell, :info, ["Read 1 packets: 0 parsed, 1 failed\nFailures: tmp/aprs_parse_failures.jsonl"]}
    assert File.read!(Path.join(dir, "tmp/aprs_parse_failures.jsonl")) =~ ~s("raw":"totally bogus line")
  end

  test "compiles the project before parsing", %{dir: dir, input: input} do
    Mix.Task.reenable("compile")

    ParseFile.run([input, "--output", Path.join(dir, "failures.jsonl")])

    assert Mix.Task.run("compile") == :noop
  end
end
