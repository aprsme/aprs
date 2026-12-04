defmodule Mix.Tasks.Aprs.ParseFeedTest do
  # Safe to run concurrently: `Mix.Shell.Process` sends shell output to the
  # process that produced it, the run happens in the test process, the session
  # transport is read from that process's own dictionary, and every socket and
  # output path is per-test.
  use ExUnit.Case, async: true

  alias Mix.Tasks.Aprs.ParseFeed

  @good "N0CALL-9>APRS,TCPIP*:!4903.50N/07201.75W>Test"
  @bad_no_path "totally bogus line"
  @bad_payload "N0CALL>APRS:@nonsense"

  # A transport whose whole session is a script held in the test process, so
  # chunk boundaries, timeouts and socket errors land exactly where the test
  # puts them instead of being coaxed out of a real socket. It also covers what
  # no timing on a real socket can arrange: a send that fails on a connection
  # that has only just come up, and a receive that fails with neither a timeout
  # nor a close. A script that runs out is a server that hung up.
  defmodule ScriptedTransport do
    @moduledoc false

    def connect(address, port, options, timeout) do
      Process.put(:connects, Process.get(:connects, []) ++ [{address, port, options, timeout}])
      Process.get(:connect_result, {:ok, :scripted_socket})
    end

    def send(_socket, login) do
      Process.put(:login, login)
      Process.get(:send_result, :ok)
    end

    def close(_socket) do
      Process.put(:closed?, true)
      :ok
    end

    def recv(_socket, length, timeout) do
      Process.put(:recv_lengths, [length | Process.get(:recv_lengths, [])])
      Process.put(:recv_timeouts, [timeout | Process.get(:recv_timeouts, [])])

      case Process.get(:recvs, []) do
        [hook | rest] when is_function(hook, 0) ->
          Process.put(:recvs, rest)
          hook.()

        [result | rest] ->
          Process.put(:recvs, rest)
          result

        [] ->
          {:error, :closed}
      end
    end
  end

  setup do
    output = Path.join(System.tmp_dir!(), "aprs_parse_feed_#{System.unique_integer([:positive])}/failures.jsonl")
    on_exit(fn -> File.rm_rf(Path.dirname(output)) end)

    Mix.shell(Mix.Shell.Process)

    %{output: output}
  end

  test "logs failing packets and why, ignoring good ones", %{output: output} do
    frames = [
      "# aprsc 2.1.19 test server\r\n",
      @good <> "\r\n",
      @bad_no_path <> "\r\n",
      @bad_payload <> "\r\n"
    ]

    {port, login_task} = start_fake_aprs_is(frames, close_after_send: true)

    run_socket(port, output, ["--duration", "10", "--progress", "0", "--callsign", "TESTCALL", "--filter", "r/1/2/3"])

    login = Task.await(login_task, 5_000)
    assert login =~ "user TESTCALL pass -1 vers aprs-parse-feed #{Aprs.version()}"
    assert login =~ "filter r/1/2/3"

    assert [hard, payload] = read_failures(output)

    assert hard =~ ~s("seq":1)
    assert hard =~ ~s("raw":"#{@bad_no_path}")
    assert hard =~ ~s("error":"invalid_packet")

    assert payload =~ ~s("seq":2)
    assert payload =~ ~s("raw":"#{@bad_payload}")
    assert payload =~ ~s("error":"payload: Invalid timestamped position format")
  end

  test "--hard-errors-only skips payload failures", %{output: output} do
    {port, _login} = start_fake_aprs_is([@bad_payload <> "\r\n", @bad_no_path <> "\r\n"], close_after_send: true)

    run_socket(port, output, ["--duration", "10", "--progress", "0", "--hard-errors-only"])

    assert [failure] = read_failures(output)
    assert failure =~ ~s("raw":"#{@bad_no_path}")
  end

  test "reassembles packets split across TCP chunks", %{output: output} do
    script(
      recvs: [
        {:ok, String.slice(@bad_no_path, 0..5)},
        {:ok, String.slice(@bad_no_path, 6..-1//1) <> "\r\n"},
        {:ok, @good <> "\r\n"}
      ]
    )

    run_scripted(output, ["--duration", "10", "--progress", "0"])

    assert [failure] = read_failures(output)
    assert failure =~ ~s("raw":"#{@bad_no_path}")
  end

  test "writes an empty file when nothing fails", %{output: output} do
    {port, _login} = start_fake_aprs_is([@good <> "\r\n"], close_after_send: true)

    run_socket(port, output, ["--duration", "10", "--progress", "0"])

    assert File.read!(output) == ""
  end

  test "exits when no address answers", %{output: output} do
    assert catch_exit(run_socket(65_000, output, ["--duration", "10", "--progress", "0"])) == {:shutdown, 1}
  end

  test "an address whose login cannot be sent is closed and abandoned", %{output: output} do
    script(send_result: {:error, :closed})

    assert catch_exit(run_scripted(output, ["--duration", "1", "--progress", "0"])) == {:shutdown, 1}

    assert Process.get(:closed?), "the socket of an address that cannot be used must be closed"
    assert_receive {:mix_shell, :info, ["  127.0.0.1 unavailable (:closed), trying next address"]}
    assert_receive {:mix_shell, :error, [message]}
    assert message =~ "all_addresses_failed"
  end

  test "stops on a stop signal, with no duration limit", %{output: output} do
    {port, _login} = start_fake_aprs_is([], close_after_send: false)

    send(self(), :parse_feed_stop)
    run_socket(port, output, ["--duration", "0", "--progress", "0"])

    assert_shell_info("Stopped: stop signal received")
  end

  test "with no duration limit the run lasts until the server hangs up", %{output: output} do
    {port, _login} = start_fake_aprs_is([@good <> "\r\n"], close_after_send: true)

    run_socket(port, output, ["--duration", "0", "--progress", "0"])

    assert_shell_info("Stopped: connection closed by server")
  end

  test "stops when the duration elapses", %{output: output} do
    {port, _login} = start_fake_aprs_is([], close_after_send: false)

    run_socket(port, output, ["--duration", "0.05", "--progress", "0"])

    assert_shell_info("Stopped: duration elapsed")
  end

  test "describes a whole-number duration without a decimal point", %{output: output} do
    script(recvs: [])

    run_scripted(output, ["--duration", "10", "--progress", "0"])

    assert_shell_info("will stop after 10s (or a stop signal)")
  end

  test "an idle receive does not end the run", %{output: output} do
    script(recvs: [{:error, :timeout}, {:error, :timeout}, {:ok, @bad_no_path <> "\r\n"}])

    run_scripted(output, ["--duration", "0", "--progress", "0"])

    # The frame was still read after two idle receives, so neither ended the run.
    assert [failure] = read_failures(output)
    assert failure =~ ~s("raw":"#{@bad_no_path}")
    assert_shell_info("Stopped: connection closed by server")
  end

  test "an idle receive is never allowed to wait past the deadline", %{output: output} do
    script(recvs: [{:error, :timeout}])

    run_scripted(output, ["--duration", "0.02", "--progress", "0"])

    timeouts = Process.get(:recv_timeouts, [])
    assert Enum.all?(timeouts, &(&1 <= 20)), "an idle receive waited past the deadline: #{inspect(timeouts)}"
  end

  test "stops when the packet limit is reached", %{output: output} do
    {port, _login} = start_fake_aprs_is([@good <> "\r\n", @good <> "\r\n"], close_after_send: false)

    run_socket(port, output, ["--duration", "10", "--progress", "0", "--limit", "1"])

    assert_shell_info("Stopped: packet limit reached")
    assert File.read!(output) == ""
  end

  test "stops when the failure limit is reached", %{output: output} do
    frames = [@bad_no_path <> "\r\n", @bad_no_path <> "\r\n"]
    {port, _login} = start_fake_aprs_is(frames, close_after_send: false)

    run_socket(port, output, ["--duration", "10", "--progress", "0", "--max-failures", "1"])

    assert_shell_info("Stopped: failure limit reached")
  end

  test "reports a socket error that is neither a timeout nor a close", %{output: output} do
    script(recvs: [{:error, :einval}])

    run_scripted(output, ["--duration", "10", "--progress", "0"])

    assert_shell_info("Stopped: socket error: :einval")
  end

  test "logs an unterminated frame past the frame limit and resyncs", %{output: output} do
    overlong = String.duplicate("x", 1100)
    script(recvs: [{:ok, overlong}, {:ok, "\r\n" <> @bad_no_path <> "\r\n"}])

    run_scripted(output, ["--duration", "10", "--progress", "0"])

    assert [overlong_failure, resynced] = read_failures(output)
    assert overlong_failure =~ ~s("error":"frame_exceeds_max_length")
    assert resynced =~ ~s("raw":"#{@bad_no_path}")
  end

  test "ignores blank lines and stops echoing server comments after the first two", %{output: output} do
    frames = [
      "# first\r\n",
      "\r\n",
      "# second\r\n",
      "# third\r\n",
      @good <> "\r\n"
    ]

    {port, _login} = start_fake_aprs_is(frames, close_after_send: true)

    run_socket(port, output, ["--duration", "10", "--progress", "0"])

    assert_receive {:mix_shell, :info, ["APRS-IS: # first"]}
    assert_receive {:mix_shell, :info, ["APRS-IS: # second"]}
    refute_received {:mix_shell, :info, ["APRS-IS: # third"]}
    assert File.read!(output) == ""
  end

  test "reports progress every N packets", %{output: output} do
    {port, _login} = start_fake_aprs_is([@good <> "\r\n", @good <> "\r\n"], close_after_send: true)

    run_socket(port, output, ["--duration", "10", "--progress", "1"])

    assert_receive {:mix_shell, :info, ["  2 packets, 0 failures"]}
  end

  test "stays quiet until the progress interval is reached", %{output: output} do
    {port, _login} = start_fake_aprs_is([@good <> "\r\n", @good <> "\r\n"], close_after_send: true)

    run_socket(port, output, ["--duration", "10", "--progress", "5"])

    refute_received {:mix_shell, :info, ["  2 packets, 0 failures"]}
  end

  test "exits when the server name does not resolve", %{output: output} do
    assert catch_exit(
             ParseFeed.run([
               "--server",
               "aprs-parse-feed-test.invalid",
               "--duration",
               "1",
               "--progress",
               "0",
               "--output",
               output
             ])
           ) == {:shutdown, 1}

    assert_receive {:mix_shell, :error, [message]}
    assert message =~ "dns_failed"
  end

  describe "configuration" do
    test "describes itself in the task list" do
      assert Mix.Task.shortdoc(ParseFeed) == "Stream the APRS-IS global feed and log packets that fail to parse"
    end

    test "defaults to the global feed server, port and a 60 second run", %{output: output} do
      script(recvs: [])
      resolve_to([{127, 0, 0, 1}])

      ParseFeed.run(["--callsign", "TESTCALL", "--output", output])

      assert Process.get(:resolved) == {~c"noam.aprs2.net", :inet}
      assert Process.get(:connects) == [{{127, 0, 0, 1}, 10_152, [:binary, active: false, packet: :raw], 8_000}]
      assert_received {:mix_shell, :info, ["Connecting to noam.aprs2.net:10152 as TESTCALL (receive-only)..."]}
      assert_received {:mix_shell, :info, ["Connected to 127.0.0.1:10152"]}
      assert_received {:mix_shell, :info, ["Parsing feed; will stop after 60s (or a stop signal). Failures: " <> ^output]}
    end

    test "logs in receive-only with the library version and no filter", %{output: output} do
      script(recvs: [])

      run_scripted(output, ["--callsign", "TESTCALL"])

      assert Process.get(:login) == "user TESTCALL pass -1 vers aprs-parse-feed #{Aprs.version()}\r\n"
    end

    test "logs in with the given passcode and filter", %{output: output} do
      script(recvs: [])

      run_scripted(output, ["--callsign", "TESTCALL", "--passcode", "12345", "--filter", "r/1/2/3"])

      assert Process.get(:login) == "user TESTCALL pass 12345 vers aprs-parse-feed #{Aprs.version()} filter r/1/2/3\r\n"
    end

    test "accepts the short option names", %{output: output} do
      script(recvs: [{:ok, good_frames(2)}])
      resolve_to([{127, 0, 0, 1}])

      ParseFeed.run(["-s", "feed.example", "-p", "14580", "-f", "r/1/2/3", "-d", "30", "-n", "1", "-o", output])

      assert Process.get(:resolved) == {~c"feed.example", :inet}
      assert [{{127, 0, 0, 1}, 14_580, _options, _timeout}] = Process.get(:connects)
      assert Process.get(:login) =~ " filter r/1/2/3\r\n"

      assert_received {:mix_shell, :info,
                       ["Parsing feed; will stop after 30s or 1 packets (or a stop signal). Failures: " <> ^output]}

      assert_summary("packet limit reached", 2, 2, 0, output)
    end

    test "creates the output directory when it does not exist", %{output: output} do
      nested = Path.join([Path.dirname(output), "a", "b", "failures.jsonl"])
      script(recvs: [])

      run_scripted(nested, ["--duration", "10"])

      assert File.exists?(nested)
    end

    test "reads from the socket with no byte count and a one second wait when there is no deadline", %{output: output} do
      script(recvs: [])

      run_scripted(output, ["--duration", "0"])

      assert Process.get(:recv_lengths) == [0]
      assert Process.get(:recv_timeouts) == [1_000]
    end

    test "waits one second for data while the deadline is further away", %{output: output} do
      script(recvs: [])

      run_scripted(output, [])

      assert Process.get(:recv_timeouts) == [1_000]
    end

    test "waits only as long as the run has left when that is under a second", %{output: output} do
      script(recvs: [{:error, :timeout}])

      run_scripted(output, ["--duration", "0.9"])

      [first | _] = Enum.reverse(Process.get(:recv_timeouts))
      assert first in 1..900
    end
  end

  describe "run description" do
    for {name, args, expected} <- [
          {"names the duration", ["--duration", "30"], "30s (or a stop signal)"},
          {"names a fractional duration", ["--duration", "0.5"], "0.5s (or a stop signal)"},
          {"names only the packet limit with no duration", ["--duration", "0", "--limit", "5"],
           "5 packets (or a stop signal)"},
          {"names only the failure limit with no duration", ["--duration", "0", "--max-failures", "2"],
           "2 failures (or a stop signal)"},
          {"joins every limit", ["--duration", "30", "--limit", "5", "--max-failures", "2"],
           "30s or 5 packets or 2 failures (or a stop signal)"},
          {"names only the stop signal with no limits", ["--duration", "0"], "a stop signal"}
        ] do
      test name, %{output: output} do
        script(recvs: [])

        run_scripted(output, unquote(args))

        assert_received {:mix_shell, :info, ["Parsing feed; will stop after #{unquote(expected)}. Failures: " <> ^output]}
      end
    end
  end

  describe "connecting" do
    test "reports every address that failed, in the order tried", %{output: output} do
      script(connect_result: {:error, :econnrefused})
      resolve_to([{10, 0, 0, 1}, {10, 0, 0, 2}])

      assert catch_exit(run_scripted(output, [])) == {:shutdown, 1}

      tried = for {address, _port, _options, _timeout} <- Process.get(:connects), do: address_string(address)
      assert length(tried) == 2

      for address <- tried do
        assert_received {:mix_shell, :info, ["  " <> ^address <> " unavailable (:econnrefused), trying next address"]}
      end

      expected = inspect({:all_addresses_failed, Enum.map(tried, &{&1, :econnrefused})})
      assert_received {:mix_shell, :error, ["Could not connect to 127.0.0.1:10152: " <> ^expected]}
    end

    test "reports a name that does not resolve", %{output: output} do
      resolve_to({:error, :nxdomain})

      assert catch_exit(run_scripted(output, [])) == {:shutdown, 1}

      assert_received {:mix_shell, :error, ["Could not connect to 127.0.0.1:10152: {:dns_failed, :nxdomain}"]}
    end

    test "closes the socket and the output file after a run", %{output: output} do
      script(recvs: [])
      resolve_to([{127, 0, 0, 1}])

      run_scripted(output, [])

      assert Process.get(:closed?)
      assert_output_file_closed()
    end

    test "closes the output file when no address answers", %{output: output} do
      script(connect_result: {:error, :econnrefused})
      resolve_to([{127, 0, 0, 1}])

      catch_exit(run_scripted(output, []))

      assert_output_file_closed()
    end
  end

  describe "summary" do
    test "reports a run the server ended", %{output: output} do
      script(recvs: [{:ok, good_frames(1) <> @bad_no_path <> "\r\n"}])

      run_scripted(output, ["--duration", "0"])

      assert_summary("connection closed by server", 2, 1, 1, output)
    end

    test "reports a run ended by the packet limit", %{output: output} do
      script(recvs: [{:ok, good_frames(1)}, {:ok, good_frames(1)}])

      run_scripted(output, ["--duration", "0", "--limit", "1"])

      assert_summary("packet limit reached", 1, 1, 0, output)
    end

    test "reports a run ended by the failure limit", %{output: output} do
      script(recvs: [{:ok, @bad_no_path <> "\r\n"}, {:ok, @bad_no_path <> "\r\n"}])

      run_scripted(output, ["--duration", "0", "--max-failures", "1"])

      assert_summary("failure limit reached", 1, 0, 1, output)
    end

    test "reports a run ended by a stop signal", %{output: output} do
      script(recvs: [])

      send(self(), :parse_feed_stop)
      run_scripted(output, ["--duration", "0"])

      assert_summary("stop signal received", 0, 0, 0, output)
    end

    test "reports a run ended by a socket error", %{output: output} do
      script(recvs: [{:error, :einval}])

      run_scripted(output, ["--duration", "10"])

      assert_summary("socket error: :einval", 0, 0, 0, output)
    end

    test "reports a run ended by the duration", %{output: output} do
      {port, _login} = start_fake_aprs_is([], close_after_send: false)

      run_socket(port, output, ["--duration", "0.05", "--progress", "0"])

      assert_summary("duration elapsed", 0, 0, 0, output)
    end
  end

  describe "progress" do
    test "reports at 2000 packets by default", %{output: output} do
      script(recvs: [{:ok, good_frames(1_999)}, {:ok, good_frames(1)}])

      run_scripted(output, ["--duration", "0"])

      refute_received {:mix_shell, :info, ["  1999 packets, 0 failures"]}
      assert_received {:mix_shell, :info, ["  2000 packets, 0 failures"]}
    end

    test "reports again each interval with the failures so far", %{output: output} do
      frames = [good_frames(1), @bad_no_path <> "\r\n", good_frames(1), good_frames(1), good_frames(1)]
      script(recvs: Enum.map(frames, &{:ok, &1}))

      run_scripted(output, ["--duration", "0", "--progress", "2"])

      assert_received {:mix_shell, :info, ["  2 packets, 1 failures"]}
      assert_received {:mix_shell, :info, ["  4 packets, 1 failures"]}
      refute_received {:mix_shell, :info, ["  1 packets" <> _]}
      refute_received {:mix_shell, :info, ["  3 packets" <> _]}
      refute_received {:mix_shell, :info, ["  5 packets" <> _]}
    end

    test "reports nothing when the interval is 0", %{output: output} do
      script(recvs: [{:ok, good_frames(3)}])

      run_scripted(output, ["--duration", "0", "--progress", "0"])

      refute_received {:mix_shell, :info, ["  " <> _]}
    end
  end

  describe "frame limit" do
    test "keeps an unterminated frame of exactly 1024 bytes waiting for its newline", %{output: output} do
      script(recvs: [{:ok, String.duplicate("x", 1_024)}, {:ok, "\n"}])

      run_scripted(output, ["--duration", "0", "--progress", "0"])

      assert [failure] = read_failures(output)
      assert failure =~ ~s("error":"invalid_packet")
    end

    test "logs an unterminated frame of 1025 bytes as over the limit", %{output: output} do
      script(recvs: [{:ok, String.duplicate("x", 1_025)}])

      run_scripted(output, ["--duration", "0", "--progress", "0"])

      assert [failure] = read_failures(output)
      assert failure =~ ~s("error":"frame_exceeds_max_length")
    end
  end

  describe "server comments" do
    test "echoes the first two and no later ones", %{output: output} do
      comments = for n <- 1..5, do: "# comment #{n}\r\n"
      script(recvs: [{:ok, Enum.join(comments)}])

      run_scripted(output, ["--duration", "0", "--progress", "0"])

      assert_received {:mix_shell, :info, ["APRS-IS: # comment 1"]}
      assert_received {:mix_shell, :info, ["APRS-IS: # comment 2"]}

      for n <- 3..5 do
        refute_received {:mix_shell, :info, ["APRS-IS: # comment " <> ^n]}
      end
    end
  end

  describe "stop signals" do
    test "a limit counts every packet received, parsed or not", %{output: output} do
      script(recvs: [{:ok, good_frames(1) <> @bad_no_path <> "\r\n"}, {:ok, good_frames(1)}])

      run_scripted(output, ["--duration", "0", "--limit", "2"])

      assert_summary("packet limit reached", 2, 1, 1, output)
    end

    test "a run below its limits keeps reading", %{output: output} do
      script(recvs: [{:ok, good_frames(1)}, {:ok, good_frames(1)}, {:ok, good_frames(1)}])

      run_scripted(output, ["--duration", "0", "--limit", "5", "--max-failures", "5"])

      assert_summary("connection closed by server", 3, 3, 0, output)
    end
  end

  defp run_socket(port, output, args) do
    ParseFeed.run(["--server", "127.0.0.1", "--port", Integer.to_string(port), "--output", output] ++ args)
  end

  defp run_scripted(output, args) do
    ParseFeed.run(["--server", "127.0.0.1", "--output", output] ++ args)
  end

  defp good_frames(count), do: String.duplicate(@good <> "\r\n", count)

  # Resolves every server name to `addresses`, or fails with the given error,
  # and remembers the name asked for and the process that serves the output file the run opened (it monitors its owner).
  defp resolve_to(addresses) do
    {:monitored_by, before} = Process.info(self(), :monitored_by)

    Process.put(:aprs_feed_resolver, fn name, family ->
      {:monitored_by, now} = Process.info(self(), :monitored_by)
      Process.put(:resolved, {name, family})
      Process.put(:file_pids, now -- before)

      case addresses do
        {:error, _reason} = error -> error
        addresses -> {:ok, addresses}
      end
    end)
  end

  defp address_string(address), do: address |> :inet.ntoa() |> List.to_string()

  defp assert_output_file_closed do
    pids = Process.get(:file_pids)
    assert [_ | _] = pids

    for pid <- pids do
      ref = Process.monitor(pid)
      assert_receive {:DOWN, ^ref, :process, ^pid, _reason}
    end
  end

  defp assert_summary(label, received, parsed, failed, output) do
    expected =
      "\nStopped: #{label}\nReceived #{received} packets: #{parsed} parsed, #{failed} failed\nFailures: #{output}"

    assert_received {:mix_shell, :info, [^expected]}
  end

  # The transport and its script live in this process, so a concurrent test
  # cannot see either, and each test starts with an empty dictionary.
  defp script(opts) do
    Process.put(:aprs_feed_transport, ScriptedTransport)
    Enum.each(opts, fn {key, value} -> Process.put(key, value) end)
  end

  # The run happens in this process, so every shell message it produced is
  # already in the mailbox by the time it returns: nothing here waits.
  defp assert_shell_info(fragment) do
    assert shell_info(fragment) =~ fragment
  end

  defp shell_info(fragment) do
    receive do
      {:mix_shell, :info, [message]} ->
        if String.contains?(message, fragment), do: message, else: shell_info(fragment)
    after
      0 -> flunk("no shell output containing #{inspect(fragment)}")
    end
  end

  defp read_failures(output) do
    output |> File.read!() |> String.split("\n", trim: true)
  end

  # Minimal APRS-IS stand-in: accepts one client, captures its login line,
  # writes the given frames, then either hangs up or holds the connection open
  # so the run stops on one of its own limits.
  defp start_fake_aprs_is(frames, opts) do
    {:ok, listener} =
      :gen_tcp.listen(0, [:binary, ip: {127, 0, 0, 1}, active: false, packet: :line, reuseaddr: true])

    {:ok, port} = :inet.port(listener)

    login_task =
      Task.async(fn ->
        {:ok, socket} = :gen_tcp.accept(listener, 5_000)
        login = login_line(socket)
        :inet.setopts(socket, packet: :raw)
        Enum.each(frames, &:gen_tcp.send(socket, &1))

        if Keyword.fetch!(opts, :close_after_send) do
          :gen_tcp.close(socket)
          :gen_tcp.close(listener)
        else
          Process.sleep(:infinity)
        end

        login
      end)

    # A hold is only ever ended by this: exiting normally would leave a linked
    # task holding a listening socket, because a normal exit signal is ignored.
    on_exit(fn -> Process.exit(login_task.pid, :kill) end)

    {port, login_task}
  end

  # A client that hangs up before sending a login is something a test sets up on
  # purpose. Reporting it belongs to that test, not to a crash in this task that
  # would land on whichever test happened to still be running.
  defp login_line(socket) do
    case :gen_tcp.recv(socket, 0, 5_000) do
      {:ok, login} -> login
      {:error, reason} -> {:error, reason}
    end
  end
end

defmodule Mix.Tasks.Aprs.ParseFeedEnvironmentTest do
  # Not async: these tests read or change process-global state (environment
  # variables, the working directory, signal handlers and the set of Mix tasks
  # already run) that concurrent tests share.
  use ExUnit.Case, async: false

  alias Mix.Tasks.Aprs.ParseFeed
  alias Mix.Tasks.Aprs.ParseFeedTest.ScriptedTransport

  setup do
    dir = Path.join(System.tmp_dir!(), "aprs_parse_feed_env_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)

    callsign = System.get_env("APRS_CALLSIGN")

    on_exit(fn ->
      if callsign, do: System.put_env("APRS_CALLSIGN", callsign), else: System.delete_env("APRS_CALLSIGN")
    end)

    Mix.shell(Mix.Shell.Process)
    Process.put(:aprs_feed_transport, ScriptedTransport)
    Process.put(:recvs, [])

    %{dir: dir, output: Path.join(dir, "failures.jsonl")}
  end

  test "logs in as N0CALL when no callsign is given or set", %{output: output} do
    System.delete_env("APRS_CALLSIGN")

    ParseFeed.run(["--server", "127.0.0.1", "--output", output])

    assert Process.get(:login) == "user N0CALL pass -1 vers aprs-parse-feed #{Aprs.version()}\r\n"
    assert_received {:mix_shell, :info, ["Connecting to 127.0.0.1:10152 as N0CALL (receive-only)..."]}
  end

  test "logs in as the callsign in APRS_CALLSIGN", %{output: output} do
    System.put_env("APRS_CALLSIGN", "ENVCALL")

    ParseFeed.run(["--server", "127.0.0.1", "--output", output])

    assert Process.get(:login) =~ "user ENVCALL pass -1 "
  end

  test "prefers --callsign over APRS_CALLSIGN", %{output: output} do
    System.put_env("APRS_CALLSIGN", "ENVCALL")

    ParseFeed.run(["--server", "127.0.0.1", "--callsign", "OPTCALL", "--output", output])

    assert Process.get(:login) =~ "user OPTCALL pass -1 "
  end

  test "writes failures to tmp/aprs_parse_failures.jsonl when no output is given", %{dir: dir} do
    original = File.cwd!()
    on_exit(fn -> File.cd!(original) end)
    File.cd!(dir)
    Process.put(:recvs, [{:ok, "totally bogus line\n"}])

    ParseFeed.run(["--server", "127.0.0.1", "--duration", "0", "--progress", "0"])

    assert_received {:mix_shell, :info,
                     ["Parsing feed; will stop after a stop signal. Failures: tmp/aprs_parse_failures.jsonl"]}

    assert File.read!(Path.join(dir, "tmp/aprs_parse_failures.jsonl")) =~ ~s("raw":"totally bogus line")
  end

  test "compiles the project before connecting", %{output: output} do
    Mix.Task.reenable("compile")

    ParseFeed.run(["--server", "127.0.0.1", "--output", output])

    assert Mix.Task.run("compile") == :noop
  end

  test "traps SIGTERM and SIGQUIT for the run, stops on either, and releases them afterwards", %{output: output} do
    before = signal_handlers()

    Process.put(:recvs, [
      fn ->
        trapped = signal_handlers() -- before
        Process.put(:trapped, trapped)
        for {:sigterm, _id, handler} <- trapped, do: handler.()
        {:error, :timeout}
      end
    ])

    ParseFeed.run(["--server", "127.0.0.1", "--duration", "0", "--progress", "0", "--output", output])

    assert :trapped |> Process.get() |> Enum.map(&elem(&1, 0)) |> Enum.sort() == [:sigquit, :sigterm]
    assert_received {:mix_shell, :info, ["\nStopped: stop signal received" <> _]}
    assert signal_handlers() == before
  end

  # Each trapped signal is a handler of the runtime's signal server, whose
  # state holds the function that runs when the signal arrives.
  defp signal_handlers do
    for {System.SignalHandler, {_signal, id}, {signal, handler}} <- :sys.get_state(:erl_signal_server) do
      {signal, id, handler}
    end
  end
end
