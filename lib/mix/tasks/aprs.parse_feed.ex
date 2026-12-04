defmodule Mix.Tasks.Aprs.ParseFeed do
  @shortdoc "Stream the APRS-IS global feed and log packets that fail to parse"

  @moduledoc """
  Connects to an APRS-IS server, parses every packet off the live feed, ignores
  everything that parses cleanly, and appends every failure to a gitignored
  output file: one JSON object per line with the packet and why it failed.

      {"seq":1,"received_at":"2026-09-02T15:24:11.482Z","error":"payload: Invalid position format","raw":"N0CALL>APRS:!invalidposition"}

  JSON Lines is readable as-is and trivially machine-parseable (`jq`). Lines are
  flushed as failures happen, so an interrupted run still leaves usable output.

  Login is receive-only (passcode `-1` by default), so no amateur license is
  required. The default port carries the unfiltered global feed.

  ## What counts as a failure

  Both kinds of parse failure are logged:

    * hard - `Aprs.parse/1` returned `{:error, reason}`. Rare on a live feed,
      because APRS-IS servers validate framing before relaying.
    * payload - `Aprs.parse/1` returned `{:ok, packet}` but the payload parser
      gave up, leaving an error in `data_extended` (e.g. `"Invalid position
      format"`) or no `data_extended` at all (e.g. `:unknown_datatype`). This is
      where essentially all real-world parser gaps show up.

  Pass `--hard-errors-only` to log just the `{:error, _}` returns.

  ## Usage

      mix aprs.parse_feed
      mix aprs.parse_feed --duration 600
      mix aprs.parse_feed --duration 0            # until stopped
      mix aprs.parse_feed --limit 50000 --output tmp/failures.jsonl
      mix aprs.parse_feed --port 14580 --filter "r/33/-96/500"

  ## Options

    * `--server` / `-s` - APRS-IS host (default: `noam.aprs2.net`)
    * `--port` / `-p` - APRS-IS port (default: `10152`, the unfiltered feed)
    * `--filter` / `-f` - server-side filter; requires a filter port such as 14580
    * `--duration` / `-d` - seconds to run, fractional allowed, `0` for
      unlimited (default: `60`)
    * `--limit` / `-n` - stop after this many packets (default: unlimited)
    * `--max-failures` - stop after this many failures (default: unlimited)
    * `--callsign` - login callsign (default: `$APRS_CALLSIGN`, else `N0CALL`)
    * `--passcode` - login passcode (default: `-1`, receive-only)
    * `--progress` - packets between progress lines, `0` to silence (default: `2000`)
    * `--hard-errors-only` - log only `{:error, _}` returns, not payload failures
    * `--output` / `-o` - output file (default: `tmp/aprs_parse_failures.jsonl`)

  ## Stopping a run

  `SIGTERM` and `SIGQUIT` stop the run cleanly, so an unbounded run can be ended
  with `kill -TERM <beam pid>`. `SIGINT` (Ctrl-C) cannot be trapped by the
  runtime and aborts the VM, which is also fine: output is already on disk.
  """

  use Mix.Task

  alias Aprs.FeedAudit.Failure
  alias Aprs.FeedAudit.Frame
  alias Aprs.FeedAudit.Verdict

  @default_server "noam.aprs2.net"
  @default_port 10_152
  @default_output "tmp/aprs_parse_failures.jsonl"
  @default_duration 60
  @default_progress 2_000

  # A frame with no newline within this many bytes is malformed framing rather
  # than a packet (APRS-IS frames are at most 512 bytes); log it and resync.
  @max_frame_bytes 1_024
  @recv_timeout 1_000
  # Per-address connect budget; the pool is walked, so keep it short.
  @connect_timeout 8_000
  # SIGINT cannot be trapped by the runtime, so a clean stop is driven by the
  # signals that can: SIGTERM and SIGQUIT.
  @stop_signals [:sigterm, :sigquit]

  @impl Mix.Task
  def run(argv) do
    {opts, _positional, _invalid} =
      OptionParser.parse(argv,
        aliases: [s: :server, p: :port, f: :filter, d: :duration, n: :limit, o: :output],
        strict: [
          server: :string,
          port: :integer,
          filter: :string,
          duration: :float,
          limit: :integer,
          max_failures: :integer,
          callsign: :string,
          passcode: :string,
          progress: :integer,
          hard_errors_only: :boolean,
          output: :string
        ]
      )

    _ = Mix.Task.run("compile")

    config = build_config(opts)
    io = open_output(config.output)

    case connect(config) do
      {:ok, socket} ->
        counts = stream(socket, config, io)
        :ok = config.transport.close(socket)
        :ok = File.close(io)
        print_summary(counts, config)

      {:error, reason} ->
        :ok = File.close(io)
        Mix.shell().error("Could not connect to #{config.server}:#{config.port}: #{inspect(reason)}")
        exit({:shutdown, 1})
    end
  end

  defp build_config(opts) do
    duration = Keyword.get(opts, :duration, @default_duration)

    %{
      transport: transport(),
      server: Keyword.get(opts, :server, @default_server),
      port: Keyword.get(opts, :port, @default_port),
      filter: Keyword.get(opts, :filter),
      login: Keyword.get(opts, :callsign) || System.get_env("APRS_CALLSIGN") || "N0CALL",
      passcode: Keyword.get(opts, :passcode, "-1"),
      duration: duration,
      deadline: deadline(duration),
      limit: Keyword.get(opts, :limit),
      max_failures: Keyword.get(opts, :max_failures),
      progress: Keyword.get(opts, :progress, @default_progress),
      mode: mode(Keyword.get(opts, :hard_errors_only, false)),
      output: Keyword.get(opts, :output, @default_output)
    }
  end

  @spec mode(boolean()) :: Verdict.mode()
  defp mode(true), do: :hard
  defp mode(false), do: :all

  defp deadline(duration) when is_number(duration) and duration > 0 do
    System.monotonic_time(:millisecond) + duration * 1_000
  end

  defp deadline(_duration), do: nil

  defp open_output(path) do
    path |> Path.dirname() |> File.mkdir_p!()
    File.open!(path, [:write])
  end

  # aprs2.net names are round-robin pools that routinely contain unreachable
  # members, and `:gen_tcp.connect/4` with a hostname only tries one address.
  # Resolve up front and walk the list until a server answers.
  defp connect(config) do
    Mix.shell().info("Connecting to #{config.server}:#{config.port} as #{config.login} (receive-only)...")

    with {:ok, addresses} <- resolve(config.server) do
      connect_any(addresses, config, [])
    end
  end

  defp resolve(server) do
    case resolver().(String.to_charlist(server), :inet) do
      {:ok, addresses} -> {:ok, Enum.shuffle(addresses)}
      {:error, reason} -> {:error, {:dns_failed, reason}}
    end
  end

  defp connect_any([], _config, errors) do
    {:error, {:all_addresses_failed, Enum.reverse(errors)}}
  end

  defp connect_any([address | rest], config, errors) do
    case open_session(address, config) do
      {:ok, socket} ->
        Mix.shell().info("Connected to #{format_address(address)}:#{config.port}")
        {:ok, socket}

      {:error, reason} ->
        Mix.shell().info("  #{format_address(address)} unavailable (#{inspect(reason)}), trying next address")
        connect_any(rest, config, [{format_address(address), reason} | errors])
    end
  end

  defp open_session(address, config) do
    case config.transport.connect(address, config.port, [:binary, active: false, packet: :raw], @connect_timeout) do
      {:ok, socket} -> send_login(socket, config)
      {:error, reason} -> {:error, reason}
    end
  end

  # An address whose login cannot be sent is an address this run cannot use, so
  # the socket goes and the pool walk moves on to the next one.
  defp send_login(socket, config) do
    case config.transport.send(socket, login_string(config)) do
      :ok ->
        {:ok, socket}

      {:error, reason} ->
        config.transport.close(socket)
        {:error, reason}
    end
  end

  # The session transport is read once, from the process dictionary rather than
  # from the application environment, so a test can script a whole session -
  # chunk boundaries, socket errors, a send that fails on a freshly connected
  # socket - without mutating state that a concurrent test can see. The run
  # happens in the calling process, so a process-local lookup reaches it.
  defp transport, do: Process.get(:aprs_feed_transport, :gen_tcp)

  # Name resolution is read the same way, so a test can name the default server
  # without a DNS lookup.
  defp resolver, do: Process.get(:aprs_feed_resolver, &:inet.getaddrs/2)

  defp format_address(address), do: address |> :inet.ntoa() |> List.to_string()

  defp login_string(config) do
    "user #{config.login} pass #{config.passcode} vers aprs-parse-feed #{Aprs.version()}#{filter_clause(config.filter)}\r\n"
  end

  defp filter_clause(filter), do: if(filter, do: " filter #{filter}", else: "")

  defp stream(socket, config, io) do
    signal_ids = trap_stop_signals()
    describe_run(config)

    state = %{
      io: io,
      config: config,
      buffer: "",
      received: 0,
      failed: 0,
      server_messages: 0,
      next_progress: config.progress,
      stop_reason: nil
    }

    {state, stop_reason} = loop(socket, state)
    untrap_stop_signals(signal_ids)

    %{state | stop_reason: stop_reason}
  end

  defp describe_run(config) do
    limits =
      [
        if(config.duration > 0, do: format_seconds(config.duration)),
        if(config.limit, do: "#{config.limit} packets"),
        if(config.max_failures, do: "#{config.max_failures} failures")
      ]
      |> Enum.reject(&is_nil/1)
      |> Enum.join(" or ")

    stop_when = if limits == "", do: "a stop signal", else: "#{limits} (or a stop signal)"
    Mix.shell().info("Parsing feed; will stop after #{stop_when}. Failures: #{config.output}")
  end

  defp format_seconds(seconds) when seconds == trunc(seconds), do: "#{trunc(seconds)}s"
  defp format_seconds(seconds), do: "#{seconds}s"

  defp loop(socket, state) do
    case stop_reason(state) do
      nil -> receive_chunk(socket, state)
      reason -> {state, reason}
    end
  end

  defp receive_chunk(socket, state) do
    case state.config.transport.recv(socket, 0, recv_timeout(state.config.deadline)) do
      {:ok, chunk} -> loop(socket, handle_chunk(chunk, state))
      {:error, :timeout} -> loop(socket, state)
      {:error, :closed} -> {state, :connection_closed}
      {:error, reason} -> {state, {:socket_error, reason}}
    end
  end

  # Blocking past the deadline would overshoot the run by up to a whole idle
  # receive, so an idle receive only waits for as long as the run has left.
  defp recv_timeout(nil), do: @recv_timeout

  defp recv_timeout(deadline) do
    remaining = deadline - System.monotonic_time(:millisecond)

    remaining |> max(0) |> min(@recv_timeout) |> round()
  end

  defp stop_reason(state) do
    cond do
      stop_signalled?() -> :signal_stop
      deadline_passed?(state.config.deadline) -> :duration_reached
      limit_reached?(state.config.limit, state.received) -> :packet_limit_reached
      limit_reached?(state.config.max_failures, state.failed) -> :failure_limit_reached
      true -> nil
    end
  end

  defp stop_signalled? do
    receive do
      :parse_feed_stop -> true
    after
      0 -> false
    end
  end

  defp deadline_passed?(nil), do: false
  defp deadline_passed?(deadline), do: System.monotonic_time(:millisecond) >= deadline

  defp limit_reached?(nil, _count), do: false
  defp limit_reached?(limit, count), do: count >= limit

  defp handle_chunk(chunk, state) do
    {lines, buffer} = split_lines(state.buffer <> chunk)

    lines
    |> Enum.reduce(%{state | buffer: buffer}, &handle_line/2)
    |> flush_overlong_buffer()
    |> report_progress()
  end

  # The trailing element is whatever follows the last newline, which is the
  # start of the next frame rather than a complete line.
  defp split_lines(buffer) do
    buffer |> :binary.split("\n", [:global]) |> take_complete_lines([])
  end

  defp take_complete_lines([rest], lines), do: {Enum.reverse(lines), rest}
  defp take_complete_lines([line | tail], lines), do: take_complete_lines(tail, [line | lines])

  # An unterminated frame past the APRS-IS frame limit is itself a malformed
  # packet: log it, then resync on the next newline.
  defp flush_overlong_buffer(%{buffer: buffer} = state) when byte_size(buffer) > @max_frame_bytes do
    %{write_failure(state, buffer, :frame_exceeds_max_length) | buffer: ""}
  end

  defp flush_overlong_buffer(state), do: state

  defp handle_line(line, state), do: line |> Frame.strip_eol() |> classify_line(state)

  defp classify_line("", state), do: state

  defp classify_line("#" <> _comment = line, %{server_messages: seen} = state) when seen < 2 do
    Mix.shell().info("APRS-IS: #{line}")
    %{state | server_messages: seen + 1}
  end

  defp classify_line("#" <> _comment, state), do: state

  defp classify_line(line, state) do
    case Verdict.classify(Aprs.parse(line), state.config.mode) do
      :ok -> %{state | received: state.received + 1}
      {:failure, reason} -> write_failure(state, line, reason)
    end
  end

  defp write_failure(state, raw, reason) do
    failure = Failure.build(raw, reason, seq: state.failed + 1)
    IO.binwrite(state.io, [Failure.to_json(failure), "\n"])

    %{state | received: state.received + 1, failed: state.failed + 1}
  end

  defp report_progress(%{next_progress: next} = state) when next <= 0, do: state

  defp report_progress(%{next_progress: next} = state) when state.received >= next do
    Mix.shell().info("  #{state.received} packets, #{state.failed} failures")
    %{state | next_progress: next + state.config.progress}
  end

  defp report_progress(state), do: state

  defp print_summary(counts, config) do
    Mix.shell().info("""

    Stopped: #{stop_label(counts.stop_reason)}
    Received #{counts.received} packets: #{counts.received - counts.failed} parsed, #{counts.failed} failed
    Failures: #{config.output}\
    """)
  end

  defp stop_label(:duration_reached), do: "duration elapsed"
  defp stop_label(:packet_limit_reached), do: "packet limit reached"
  defp stop_label(:failure_limit_reached), do: "failure limit reached"
  defp stop_label(:signal_stop), do: "stop signal received"
  defp stop_label(:connection_closed), do: "connection closed by server"
  defp stop_label({:socket_error, reason}), do: "socket error: #{inspect(reason)}"

  # A signal that cannot be trapped is one this run will not be stopped by.
  defp trap_stop_signals do
    pid = self()
    handler = fn -> send(pid, :parse_feed_stop) end

    for signal <- @stop_signals, {:ok, id} <- [System.trap_signal(signal, handler)], do: {signal, id}
  end

  defp untrap_stop_signals(signal_ids) do
    for {signal, id} <- signal_ids, do: System.untrap_signal(signal, id)
  end
end
