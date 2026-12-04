defmodule Aprs.AprsMutationTest do
  use ExUnit.Case, async: true

  defp parse!(packet) do
    assert {:ok, parsed} = Aprs.parse(packet)
    parsed
  end

  defp nested_depth(%{nested_packet: nested}), do: 1 + nested_depth(nested)
  defp nested_depth(_packet), do: 0

  describe "packet envelope" do
    test "a packet with a digipeater path carries the reference parser defaults" do
      packet = parse!("N0CALL>APRS,WIDE1-1:>hi")

      assert packet.header == "N0CALL>APRS,WIDE1-1"
      assert packet.origpacket == "N0CALL>APRS,WIDE1-1:>hi"
      assert packet.resultcode == "success"
      assert packet.resultmsg == "OK"
      assert packet.alive == 1
      assert packet.posambiguity == 0
      assert packet.format == :uncompressed
      assert packet.messaging == 0
      assert packet.type == "status"
      assert packet.digipeaters == [%{call: "WIDE1-1", wasdigied: 0}]
    end

    test "a packet without a digipeater path has a bare header and no digipeaters" do
      packet = parse!("N0CALL>APRS:>hi")

      assert packet.header == "N0CALL>APRS"
      assert packet.origpacket == "N0CALL>APRS:>hi"
      assert packet.digipeaters == []
    end

    test "packet ids share one lowercase hex prefix and differ in their counter" do
      first = parse!("N0CALL>APRS:>hi").id
      second = parse!("N0CALL>APRS:>hi").id

      assert first =~ ~r/\A[0-9a-f]{16}[0-9A-F]+\z/
      assert second =~ ~r/\A[0-9a-f]{16}[0-9A-F]+\z/
      assert binary_part(first, 0, 16) == binary_part(second, 0, 16)
      refute first == second
    end

    test "a packet id is an eight byte lowercase hex prefix followed by the counter in uppercase hex" do
      # Pinned to one scheduler, whose unique integers only increase, so the
      # counter in each id lies between the two integers drawn around the parse.
      :erlang.process_flag(:scheduler, 1)

      ids =
        for _ <- 1..500 do
          before = :erlang.unique_integer([:positive])
          id = parse!("N0CALL>APRS:>hi").id
          {before, id, :erlang.unique_integer([:positive])}
        end

      prefix = :persistent_term.get({Aprs, :id_prefix})

      assert prefix =~ ~r/\A[0-9a-f]{16}\z/

      for {before, id, after_parse} <- ids do
        counter = String.replace_prefix(id, prefix, "")

        assert counter =~ ~r/\A[0-9A-F]+\z/
        assert String.to_integer(counter, 16) in before..after_parse//1
      end
    end

    test "an empty destination with no information field is rejected" do
      assert Aprs.parse("N0CALL>:") == {:error, :invalid_packet}
    end

    test "an empty destination with an information field is accepted" do
      assert parse!("N0CALL>:>hi").destination == ""
    end

    test "an information field of one line ending is empty" do
      assert parse!("N0CALL>APRS:\r").data_extended == %{data_type: :empty}
    end

    test "an exception raised while parsing is reported with its message" do
      key = {Aprs.Clock, :second}

      result =
        Enum.reduce_while(1..5, nil, fn _attempt, _acc ->
          :erlang.put(key, {div(:os.system_time(:microsecond), 1_000_000), :not_a_datetime})

          case Aprs.parse("N0CALL>APRS:>hi") do
            {:error, _} = error -> {:halt, error}
            other -> {:cont, other}
          end
        end)

      :erlang.erase(key)

      assert result == {:error, "Parse exception: " <> Exception.message(%BadMapError{term: :not_a_datetime})}
    end
  end

  describe "character encoding" do
    test "Latin-1 bytes between valid text are decoded in place" do
      packet = parse!(<<"N0CALL>APRS:>A", 0xE9, "B", 0xE9, "C">>)

      assert packet.information_field == ">AéBéC"
    end

    test "a Latin-1 byte at the start of the text keeps the text that follows it in order" do
      packet = parse!(<<"N0CALL>APRS:>", 0xE9, "AB">>)

      assert packet.information_field == ">éAB"
    end

    test "a truncated UTF-8 sequence at the end of valid text is decoded as Latin-1" do
      packet = parse!(<<"N0CALL>APRS:>hi", 0xC3>>)

      assert packet.information_field == ">hiÃ"
    end

    test "a truncated UTF-8 sequence after a Latin-1 byte is decoded as Latin-1" do
      packet = parse!(<<"N0CALL>APRS:>", 0xE9, "AB", 0xC3>>)

      assert packet.information_field == ">éABÃ"
    end
  end

  describe "trailing control characters" do
    test "carriage returns, line feeds and NULs are stripped from the end" do
      assert parse!("N0CALL>APRS:>hi\r\n\0").information_field == ">hi"
    end

    test "other control characters at the end are kept" do
      for byte <- [9, 11, 12, 14] do
        assert parse!(<<"N0CALL>APRS:>hi", byte>>).information_field == <<">hi", byte>>
      end
    end
  end

  describe "digipeater path" do
    test "a q-construct is never marked as used, even before a used digipeater" do
      packet = parse!("N0CALL>APRS,WIDE1-1,qAR,DIGI*:>hi")

      assert packet.digipeaters == [
               %{call: "WIDE1-1", wasdigied: 1},
               %{call: "qAR", wasdigied: 0},
               %{call: "DIGI", wasdigied: 1}
             ]
    end

    test "only a three character element starting with q is a q-construct" do
      assert parse!("N0CALL>APRS,qA,X*:>hi").digipeaters == [
               %{call: "qA", wasdigied: 1},
               %{call: "X", wasdigied: 1}
             ]

      assert parse!("N0CALL>APRS,qABC,X*:>hi").digipeaters == [
               %{call: "qABC", wasdigied: 1},
               %{call: "X", wasdigied: 1}
             ]

      assert parse!("N0CALL>APRS,ABC,X*:>hi").digipeaters == [
               %{call: "ABC", wasdigied: 1},
               %{call: "X", wasdigied: 1}
             ]
    end
  end

  describe "split_path/1" do
    test "rejects a path that is not a binary" do
      path = Enum.at([:not_a_path], 0)

      assert_raise FunctionClauseError, fn -> Aprs.split_path(path) end
    end
  end

  describe "data type indicator" do
    test "a legacy position indicator is found within the first 40 bytes" do
      assert Aprs.parse_datatype(String.duplicate("x", 39) <> "!4903.50N/07201.75W-") == :position
    end

    test "a legacy position indicator at byte 40 is not found" do
      assert Aprs.parse_datatype(String.duplicate("x", 40) <> "!4903.50N/07201.75W-") == :unknown_datatype
    end

    test "Mic-E indicators map to the current and old Mic-E types" do
      assert Aprs.parse_datatype("`abc") == :mic_e
      assert Aprs.parse_datatype("'abc") == :mic_e_old
      assert Aprs.parse_datatype(<<28, "abc">>) == :mic_e
      assert Aprs.parse_datatype(<<29, "abc">>) == :mic_e_old
    end

    test "control bytes next to the Mic-E indicators are unknown" do
      assert Aprs.parse_datatype(<<27, "abc">>) == :unknown_datatype
      assert Aprs.parse_datatype(<<30, "abc">>) == :unknown_datatype
    end
  end

  describe "reference parser type" do
    test "each data type maps to its reference parser type string" do
      cases = [
        {"N0CALL>APRS:!4903.50N/07201.75W-", "location"},
        {"N0CALL>APRS:=4903.50N/07201.75W-", "location"},
        {"N0CALL>APRS:/092345z4903.50N/07201.75W>", "location"},
        {"N0CALL>APRS:@092345z4903.50N/07201.75W>", "location"},
        {"N0CALL>APRS:!short", "location"},
        {"N0CALL>APRS:[EM12ab", "location"},
        {"N0CALL>T7SYWU:`(_fn\"Oj/", "location"},
        {"N0CALL>T7SYWU:'(_fn\"Oj/", "location"},
        {"N0CALL>T7SYWU-AB:`(_fn\"Oj/", "location"},
        {"N0CALL>APRS:$GPRMC,123519,A,4807.038,N,01131.000,E,022.4,084.4,230394,003.1,W*6A", "location"},
        {"N0CALL>APRS:_10090556c220s004g005t077r000p000P000h50b09900wRSW", "wx"},
        {"N0CALL>APRS:;OBJECT   *092345z4903.50N/07201.75W>", "object"},
        {"N0CALL>APRS:)ITEM!4903.50N/07201.75W>", "item"},
        {"N0CALL>APRS::N0CALL   :hello", "message"},
        {"N0CALL>APRS::N0CALL   :ack123", "messageack"},
        {"N0CALL>APRS::N0CALL   :rej12345", "messagerej"},
        {"N0CALL>APRS::N0CALL   :PARM.Battery,Btemp", "telemetry-message"},
        {"N0CALL>APRS:T#005,199,000,255,073,123,01101001", "telemetry"},
        {"N0CALL>APRS:>hi", "status"},
        {"N0CALL>APRS:<IGATE,MSG_CNT=1", "capabilities"},
        {"N0CALL>APRS:?APRS?", "query"},
        {"N0CALL>APRS:~x", "unknown_datatype"}
      ]

      for {raw, type} <- cases do
        assert {raw, parse!(raw).type} == {raw, type}
      end
    end
  end

  describe "reference parser fields" do
    test "position ambiguity is copied to posambiguity" do
      assert parse!("N0CALL>APRS:!4903.5 N/07201.75W-").posambiguity == 1
    end

    test "the DAO datum byte is copied to daodatumbyte" do
      assert parse!("N0CALL>APRS:!4903.50N/07201.75W-!w5L!").daodatumbyte == "W"
    end

    test "telemetry bits are copied to mbits" do
      assert parse!("N0CALL>APRS:T#005,199,000,255,073,123,01101001").mbits == "01101001"
    end

    test "a compressed position reports the compressed format" do
      assert parse!("N0CALL>APRS:!/5L!!<*e7>7P[").format == :compressed
    end

    test "a position with messaging sets the messaging flag" do
      assert parse!("N0CALL>APRS:=4903.50N/07201.75W-").messaging == 1
    end
  end

  describe "parse_data/3 by data type" do
    test "an empty information field has only a data type" do
      assert parse!("N0CALL>APRS:").data_extended == %{data_type: :empty}
    end

    test "an Agrelo DFjr report keeps its raw data" do
      assert parse!("N0CALL>APRS:%abc").data_extended == %{data_type: :agrelo_dfjr, raw_data: "abc"}
    end

    test "a positionless weather report carries its weather map and no position" do
      extended = parse!("N0CALL>APRS:_10090556c220s004g005t077r000p000P000h50b09900wRSW").data_extended

      assert extended.data_type == :weather
      assert extended.has_position == false
      assert extended.weather == Map.drop(extended, [:data_type, :weather, :has_position])
    end

    test "a DF report keeps its four DFS digits" do
      assert parse!("N0CALL>APRS:#DFS2360comment").data_extended.dfs == "2360"
    end

    test "an old Mic-E packet decodes its position" do
      packet = parse!("N0CALL>T7SYWU:'(_fn\"Oj/")

      assert packet.data_type == :mic_e_old
      assert packet.data_extended.latitude == 47.6625
      assert packet.data_extended.longitude == -112.129
    end

    test "a Mic-E destination with a non-numeric suffix is a Mic-E error" do
      assert parse!("N0CALL>T7SYWU-AB:`(_fn\"Oj/").data_type == :mic_e_error
    end

    test "a timestamped position without messaging" do
      extended = parse!("N0CALL>APRS:/092345z4903.50N/07201.75W>").data_extended

      assert extended.aprs_messaging? == false
      assert extended.messaging == 0
      assert extended.has_position == true
    end

    test "a timestamped position with messaging" do
      extended = parse!("N0CALL>APRS:@092345z4903.50N/07201.75W>").data_extended

      assert extended.aprs_messaging? == true
      assert extended.messaging == 1
      assert extended.has_position == true
    end

    test "an undecodable timestamped position has no position" do
      assert parse!("N0CALL>APRS:/092345zbad").data_extended == %{
               data_type: :timestamped_position_error,
               error: "Invalid timestamped position format",
               has_position: false
             }
    end

    test "a position without a symbol code" do
      extended = parse!("N0CALL>APRS:!4903.50N/07201.75W").data_extended

      assert extended.symbol_table_id == "/"
      assert extended.symbol_code == nil
      assert extended.latitude == 49.05833333333333
      assert extended.longitude == -72.02916666666667
    end

    test "positions with messaging report the messaging data type" do
      assert parse!("N0CALL>APRS:=4903.50N/07201.75W").data_type == :position_with_message
      assert parse!("N0CALL>APRS:=/5L!!<*e7>7P[").data_type == :position_with_message
    end
  end

  describe "compressed positions" do
    test "a compressed position reports its full field set" do
      assert parse!("N0CALL>APRS:!/5L!!<*e7>7P[").data_extended == %{
               format: :compressed,
               speed: 36.23201216883807,
               comment: "",
               data_type: :position,
               latitude: 49.5,
               longitude: -72.75000393777269,
               dao: nil,
               has_position: true,
               altitude: nil,
               compressed?: true,
               compression_info: %{origin: :software, gps_fix: :current, nmea_source: :rmc},
               compression_type: "[",
               messaging: 0,
               phg: nil,
               posambiguity: 0,
               position_ambiguity: 0,
               position_format: :compressed,
               posresolution: 0.291,
               symbol_code: ">",
               symbol_table_id: "/",
               course: 88
             }
    end

    test "a data extension in the comment of a compressed position stays in the comment" do
      assert parse!("N0CALL>APRS:!/5L!!<*e7>7P[090/010 hi").data_extended.comment == "090/010 hi"
    end

    test "a PHG marker followed by a non-digit among its four characters is not a PHG field" do
      for value <- ["x234", "1x34", "12x4", "123x"] do
        extended = parse!("N0CALL>APRS:!/5L!!<*e7>7P[PHG" <> value).data_extended

        assert extended.phg == nil
        assert extended.comment == "PHG" <> value
      end
    end

    test "a DAO in the comment of a compressed position refines the coordinates" do
      extended = parse!("N0CALL>APRS:!/5L!!<*e7>7P[hi!w5L!").data_extended

      assert extended.latitude == 49.50003663003663
      assert extended.longitude == -72.75008269235144
      assert extended.comment == "hi"
    end

    test "a PHG field after an unfinished PHG marker is still found" do
      extended = parse!("N0CALL>APRS:!/5L!!<*e7>7P[PHGPHG1234x").data_extended

      assert extended.phg == "1234"
      assert extended.comment == "PHGx"
    end

    test "a timestamped compressed position reports its messaging flag" do
      assert parse!("N0CALL>APRS:@092345z/5L!!<*e7>7P[hello!").data_extended.messaging == 1
      assert parse!("N0CALL>APRS:/092345z/5L!!<*e7>7P[hello!").data_extended.messaging == 0
    end

    test "weather on a compressed position is reported under weather and wx" do
      extended = parse!("N0CALL>APRS:!/5L!!<*e7_7P[090/010g015t072r000p000P000h50b10132").data_extended

      assert extended.weather.temperature == 72
      assert extended.wx == extended.weather
    end

    test "a latitude byte outside the base-91 range is an invalid compressed location" do
      assert parse!("N0CALL>APRS:!/ L!!<*e7>7P[").data_extended == %{
               data_type: :position_error,
               error_message: "Invalid compressed location",
               has_position: false
             }
    end
  end

  describe "uncompressed positions" do
    test "a position without a symbol code reports its full field set" do
      assert parse!("N0CALL>APRS:!4903.50N/07201.75W").data_extended == %{
               timestamp: nil,
               format: :uncompressed,
               speed: nil,
               data_type: :position,
               latitude: 49.05833333333333,
               longitude: -72.02916666666667,
               dao: nil,
               has_position: true,
               compressed?: false,
               messaging: 0,
               posambiguity: 0,
               position_ambiguity: 0,
               posresolution: 18.52,
               symbol_code: nil,
               symbol_table_id: "/",
               aprs_messaging?: false,
               course: nil
             }
    end

    test "a timestamped position reports the uncompressed format" do
      assert parse!("N0CALL>APRS:/092345z4903.50N/07201.75W>").data_extended.format == :uncompressed
    end

    test "weather on an uncompressed position is reported under weather and wx" do
      weather = "_090/010g015t072r000p000P000h50b10132"

      for prefix <- ["!", "@092345z"] do
        extended = parse!("N0CALL>APRS:" <> prefix <> "4903.50N/07201.75W" <> weather).data_extended

        assert extended.weather.temperature == 72
        assert extended.wx == extended.weather
      end
    end

    test "a timestamped position with a tab as its symbol table is accepted" do
      extended = parse!(<<"N0CALL>APRS:@092345z4903.5N", 9, "07201.75W>x">>).data_extended

      assert extended.symbol_table_id == "\t"
    end

    test "a timestamped position with a vertical tab as its symbol table is accepted" do
      extended = parse!(<<"N0CALL>APRS:@092345z4903.5N", 11, "07201.75W>x">>).data_extended

      assert extended.symbol_table_id == "\v"
    end

    test "a timestamped position with a line feed as its symbol table is rejected" do
      extended = parse!(<<"N0CALL>APRS:@092345z4903.5N", 10, "07201.75W>x">>).data_extended

      assert extended.data_type == :timestamped_position_error
    end

    test "a timestamped position with a tab as its symbol code is accepted" do
      extended = parse!(<<"N0CALL>APRS:@092345z4903.5N/07201.75W", 9, "x">>).data_extended

      assert extended.symbol_code == "\t"
    end

    test "a timestamped position with a vertical tab as its symbol code is accepted" do
      extended = parse!(<<"N0CALL>APRS:@092345z4903.5N/07201.75W", 11, "x">>).data_extended

      assert extended.symbol_code == "\v"
    end

    test "a timestamped position with a line feed as its symbol code is rejected" do
      extended = parse!(<<"N0CALL>APRS:@092345z4903.5N/07201.75W", 10, "x">>).data_extended

      assert extended.data_type == :timestamped_position_error
    end
  end

  describe "data extensions" do
    test "a course of 001 is kept and a course of 361 is dropped" do
      assert parse!("N0CALL>APRS:!4903.50N/07201.75W>001/010 hi").course == 1
      assert parse!("N0CALL>APRS:!4903.50N/07201.75W>360/010 hi").course == 360
      assert parse!("N0CALL>APRS:!4903.50N/07201.75W>361/010 hi").course == 0
      assert parse!("N0CALL>APRS:!4903.50N/07201.75W>000/010 hi").course == 0
    end

    test "each direction finding quality digit maps to its bearing accuracy" do
      accuracies = [nil, 240, 120, 64, 32, 16, 8, 4, 2, 1]
      ranges = [1.0, 2.0, 4.0, 8.0, 16.0, 32.0, 64.0, 128.0, 256.0, 512.0]

      for quality <- 0..9 do
        hits = quality
        range = rem(quality + 3, 10)
        nrq = "#{hits}#{range}#{quality}"
        extended = parse!("N0CALL>APRS:!4903.50N/07201.75W>090/010/270/#{nrq} hi").data_extended

        assert extended.df_quality == Enum.at(accuracies, quality)
        assert extended.df_range == Enum.at(ranges, range)
        assert extended.df_hits == hits
        assert extended.nrq == nrq
        assert extended.comment == "hi"
      end
    end
  end

  describe "parse_position_with_message_without_timestamp/1" do
    test "marks a position as one that supports messaging" do
      extended = Aprs.parse_position_with_message_without_timestamp("4903.50N/07201.75W-")

      assert extended.aprs_messaging? == true
      assert extended.latitude == 49.05833333333333
    end
  end

  describe "NMEA and Ultimeter data" do
    test "an RMC sentence reports its course and a position" do
      extended =
        parse!("N0CALL>APRS:$GPRMC,123519,A,4807.038,N,01131.000,E,022.4,084.4,230394,003.1,W*6A").data_extended

      assert extended.course == 84
      assert extended.has_position == true
    end

    test "a WPL sentence reports its waypoint name" do
      assert parse!("N0CALL>APRS:$GPWPL,4807.038,N,01131.000,E,WPTNME*5C").data_extended.waypoint_name == "WPTNME"
    end

    test "an Ultimeter packet reports its weather under wx too" do
      extended = parse!("N0CALL>APRS:$ULTW0000000002100000000027760129000A00000000").data_extended

      assert extended.wx.outdoor_temperature == 52.800000000000004
      assert extended.wx == extended.weather
    end
  end

  describe "messages" do
    test "a nine byte addressee may contain a colon" do
      extended = parse!("N0CALL>APRS::AB:DEFGHI:text").data_extended

      assert extended.addressee == "AB:DEFGHI"
      assert extended.message_text == "text"
    end

    test "a short addressee ends at the first colon" do
      extended = parse!("N0CALL>APRS::N0CALL:hi").data_extended

      assert extended.addressee == "N0CALL"
      assert extended.message_text == "hi"
    end

    test "the message number follows the last brace" do
      extended = parse!("N0CALL>APRS::N0CALL   :x{y{12").data_extended

      assert extended.message_text == "x{y"
      assert extended.message_number == "12"
    end

    test "a message number may be five characters long" do
      extended = parse!("N0CALL>APRS::N0CALL   :hi{12345").data_extended

      assert extended.message_text == "hi"
      assert extended.message_number == "12345"
    end

    test "a reply-ack may be five characters long" do
      extended = parse!("N0CALL>APRS::N0CALL   :hi{AB}12345").data_extended

      assert extended.message_number == "AB"
      assert extended.message_ack == "12345"
    end

    test "an empty reply-ack leaves the message number alone" do
      assert parse!("N0CALL>APRS::N0CALL   :hi{AB}").data_extended == %{
               data_type: :message,
               addressee: "N0CALL",
               message: "hi",
               message_text: "hi",
               message_number: "AB"
             }
    end

    test "a non-alphanumeric reply-ack makes the whole text a message without a number" do
      assert parse!("N0CALL>APRS::N0CALL   :hi{AB}!").data_extended == %{
               data_type: :message,
               addressee: "N0CALL",
               message: "hi{AB}!",
               message_text: "hi{AB}!"
             }
    end

    test "a six character reply-ack makes the whole text a message without a number" do
      assert parse!("N0CALL>APRS::N0CALL   :hi{AB}123456").data_extended == %{
               data_type: :message,
               addressee: "N0CALL",
               message: "hi{AB}123456",
               message_text: "hi{AB}123456"
             }
    end

    test "a telemetry definition message is a telemetry message" do
      assert parse!("N0CALL>APRS::N0CALL   :PARM.Battery,Btemp").data_extended == %{
               data_type: :telemetry_message,
               addressee: "N0CALL",
               message_text: "PARM.Battery,Btemp",
               message: "PARM.Battery,Btemp",
               raw_data: "Battery,Btemp",
               parameter_names: ["Battery", "Btemp"]
             }
    end
  end

  describe "comment fields" do
    test "a range at the start of the comment is decoded" do
      packet = parse!("N0CALL>APRS:!4903.50N/07201.75W-RNG0050 hi")

      assert packet.radiorange == 50
      assert packet.comment == "hi"
    end

    test "telemetry in a position comment is copied to mbits" do
      payload = "!!" <> String.duplicate("!!", 5) <> "!&"

      assert parse!("N0CALL>APRS:!4903.50N/07201.75W-|" <> payload <> "|").mbits == "10100000"
    end

    test "a lowercase altitude marker is decoded and its text stays in the comment" do
      packet = parse!("N0CALL>APRS:!4903.50N/07201.75W-pre/a=001234post")

      assert packet.altitude == 1234.0
      assert packet.comment == "prea=001234post"
    end

    test "an uppercase altitude marker is decoded and removed from the comment" do
      packet = parse!("N0CALL>APRS:!4903.50N/07201.75W-pre/A=001234post")

      assert packet.altitude == 1234.0
      assert packet.comment == "prepost"
    end

    test "a negative altitude is decoded" do
      assert parse!("N0CALL>APRS:!4903.50N/07201.75W-/A=-00100").altitude == -100.0
    end

    test "a negative altitude with four digits is not an altitude" do
      packet = parse!("N0CALL>APRS:!4903.50N/07201.75W-/A=-1234 x")

      assert packet.altitude == nil
      assert packet.comment == "A=-1234 x"
    end
  end

  describe "queries, user defined data and grid locators" do
    test "a query reports its type character and the rest" do
      assert parse!("N0CALL>APRS:?APRS?").data_extended == %{data_type: :query, query_type: "A", query_data: "PRS?"}
      assert parse!("N0CALL>APRS:?").data_extended == %{data_type: :query, query_type: nil, query_data: ""}
    end

    test "user defined data reports its identifier character and the rest" do
      assert parse!("N0CALL>APRS:{AB").data_extended == %{
               data_type: :user_defined,
               user_id: "A",
               experimental?: false,
               user_data: "B"
             }

      assert parse!("N0CALL>APRS:{").data_extended == %{
               data_type: :user_defined,
               user_id: nil,
               experimental?: false,
               user_data: ""
             }
    end

    test "a four character grid locator beacon reports its full field set" do
      assert parse!("N0CALL>APRS:[EM12 hi").data_extended == %{
               format: :maidenhead,
               comment: "hi",
               data_type: :maidenhead_grid,
               latitude: 32.5,
               longitude: -97.0,
               has_position: true,
               position_ambiguity: 0,
               grid_locator: "EM12"
             }
    end

    test "a six character grid locator beacon reports its full field set" do
      assert parse!("N0CALL>APRS:[EM12ab hi").data_extended == %{
               format: :maidenhead,
               comment: "hi",
               data_type: :maidenhead_grid,
               latitude: 32.0625,
               longitude: -97.95833333333333,
               has_position: true,
               position_ambiguity: 0,
               grid_locator: "EM12ab"
             }
    end
  end

  describe "third party traffic" do
    test "two leading braces in the tunneled packet are within the tunnel depth" do
      assert parse!("N0CALL>APRS:}}}A1>B:>hi").data_extended.data_type == :third_party_traffic
    end

    test "three leading braces in the tunneled packet exceed the tunnel depth" do
      assert parse!("N0CALL>APRS:}}}}W1AW>APRS:>hi").data_extended == %{error: "Maximum tunnel depth exceeded"}
    end

    test "a network tunnel inside third party traffic is decoded as a nested packet" do
      packet = parse!("N0CALL>APRS:}}A1>B:}}A2>B:>hi")

      assert nested_depth(packet.data_extended.third_party_packet) == 1
    end

    test "nested network tunnels stop at three levels" do
      packet = parse!("N0CALL>APRS:}}A1>B:}}A2>B:}}A3>B:}}A4>B:}}A5>B:>hi")

      assert nested_depth(packet.data_extended.third_party_packet) == 3
    end
  end
end
