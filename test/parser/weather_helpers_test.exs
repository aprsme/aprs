defmodule Aprs.WeatherHelpersTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Aprs.WeatherHelpers

  @empty %{
    wind_direction: nil,
    wind_speed: nil,
    wind_gust: nil,
    temperature: nil,
    rain_1h: nil,
    rain_24h: nil,
    rain_since_midnight: nil,
    humidity: nil,
    pressure: nil,
    luminosity: nil,
    snow: nil
  }

  describe "extract_timestamp_and_data/1" do
    test "extracts an eight-digit MDHM timestamp only at the start and leaves the c marker" do
      assert WeatherHelpers.extract_timestamp_and_data("10090556c220s004") ==
               {"10090556", "c220s004"}

      assert WeatherHelpers.extract_timestamp_and_data("x10090556c220s004") ==
               {nil, "x10090556c220s004"}
    end

    test "falls back to six digits followed by h, z, or slash" do
      assert WeatherHelpers.extract_timestamp_and_data("prefix123456z090/001") ==
               {"123456z", "prefix090/001"}

      assert WeatherHelpers.extract_timestamp_and_data("123456h090/001") ==
               {"123456h", "090/001"}

      assert WeatherHelpers.extract_timestamp_and_data("123456/090/001") ==
               {"123456/", "090/001"}
    end

    test "does not treat c as a fallback six-digit timestamp marker" do
      assert WeatherHelpers.extract_timestamp_and_data("x123456c220s004") ==
               {nil, "x123456c220s004"}
    end

    property "extracts and removes a six-digit timestamp" do
      check all digits <- integer(0..999_999),
                marker <- member_of(["h", "z", "/"]),
                prefix_bytes <- list_of(member_of(?A..?F), max_length: 8),
                suffix_bytes <- list_of(member_of(?A..?F), max_length: 8) do
        prefix = List.to_string(prefix_bytes)
        suffix = List.to_string(suffix_bytes)
        timestamp = String.pad_leading(Integer.to_string(digits), 6, "0") <> marker

        assert WeatherHelpers.extract_timestamp_and_data(prefix <> timestamp <> suffix) ==
                 {timestamp, prefix <> suffix}
      end
    end
  end

  describe "scan_weather_data/1" do
    test "consumes slash-form wind and all standard tokens in one walk" do
      {weather, remainder} =
        WeatherHelpers.scan_weather_data("_123/045g015t090r001p002P003h00b10161L400s025#123v12 comment")

      assert weather == %{
               wind_direction: 123,
               wind_speed: 45,
               wind_gust: 15,
               temperature: 90,
               rain_1h: 0.01,
               rain_24h: 0.02,
               rain_since_midnight: 0.03,
               humidity: 100,
               pressure: 1016.1,
               luminosity: 400,
               snow: 2.5
             }

      assert remainder == " comment"
    end

    test "treats the s immediately after positionless c wind as speed" do
      {weather, remainder} = WeatherHelpers.scan_weather_data("c220s004g005wRSW")

      assert weather.wind_direction == 220
      assert weather.wind_speed == 4
      assert weather.wind_gust == 5
      assert weather.snow == nil
      assert remainder == "wRSW"
    end

    test "treats s as snow when it is not part of positionless wind" do
      {weather, ""} = WeatherHelpers.scan_weather_data("s004")

      assert weather.wind_speed == nil
      assert weather.snow == 0.4
    end

    test "consumes missing-value tokens without assigning values" do
      {weather, "station"} =
        WeatherHelpers.scan_weather_data(".../...g...t...r...p...P...h..b.....L...s...station")

      assert Enum.all?(weather, fn {_key, value} -> is_nil(value) end)
    end

    test "normalises invalid directions and rejects out-of-range temperatures" do
      {weather, ""} = WeatherHelpers.scan_weather_data("999/001t151")

      assert weather.wind_direction == 0
      assert weather.temperature == nil
    end

    test "adds one thousand for lowercase luminosity" do
      {weather, ""} = WeatherHelpers.scan_weather_data("l100")

      assert weather.luminosity == 1100
    end

    test "preserves the rest of the input once the comment begins" do
      {weather, remainder} = WeatherHelpers.scan_weather_data("t072ESP8266-P123-L524")

      assert weather.temperature == 72
      assert weather.rain_since_midnight == nil
      assert weather.luminosity == nil
      assert remainder == "ESP8266-P123-L524"
    end
  end

  describe "missing values written as spaces (APRS spec ch.12)" do
    test "reads the fields after positionless wind and gust written as spaces" do
      assert WeatherHelpers.scan_weather_data("c   s   g   t   P012Jim") ==
               {%{@empty | rain_since_midnight: 0.12}, "Jim"}
    end

    test "skips a gust written as spaces and keeps the fields after it" do
      assert WeatherHelpers.scan_weather_data("220/004g   t077r000") ==
               {%{@empty | wind_direction: 220, wind_speed: 4, temperature: 77, rain_1h: 0.0}, ""}
    end

    test "skips every field that can be written as spaces" do
      data = "   /   g   t   r   p   P   h  b     L   s   "
      assert WeatherHelpers.scan_weather_data(data) == {@empty, ""}
    end

    test "reads a value after a field written as spaces" do
      assert WeatherHelpers.scan_weather_data("t   h50b10132") ==
               {%{@empty | humidity: 50, pressure: 1013.2}, ""}
    end
  end

  describe "timestamp edge cases" do
    test "ignores an eight-digit timestamp when any of its bytes is not a digit" do
      for position <- 0..7 do
        data = "10090556c220s004" |> String.to_charlist() |> List.replace_at(position, ?x) |> List.to_string()

        assert WeatherHelpers.extract_timestamp_and_data(data) == {nil, data}
      end
    end

    test "extract_timestamp/1 and remove_timestamp/1 return the two halves" do
      assert WeatherHelpers.extract_timestamp("123456z090/001") == "123456z"
      assert WeatherHelpers.remove_timestamp("123456z090/001") == "090/001"
      assert WeatherHelpers.extract_timestamp("090/001") == nil
    end

    @tag input: 123
    test "rejects non-binary input in the public function", %{input: input} do
      assert_raise FunctionClauseError, ~r"Aprs\.WeatherHelpers\.extract_timestamp_and_data/1", fn ->
        WeatherHelpers.extract_timestamp_and_data(input)
      end
    end
  end

  describe "scan_weather_data/1 field boundaries" do
    @tag input: nil
    test "rejects non-binary input", %{input: input} do
      assert_raise FunctionClauseError, ~r"Aprs\.WeatherHelpers\.scan_weather_data/1", fn ->
        WeatherHelpers.scan_weather_data(input)
      end
    end

    test "leaves a field with a non-digit in its value as comment text" do
      for data <- [
            "x23/045",
            "x23/...",
            ".../x23",
            "cx23s004",
            "tx23",
            "t-x5",
            "rx23",
            "px23",
            "Px23",
            "hx2",
            "bx2345",
            "Lx23",
            "lx23",
            "sx23",
            "#x",
            "vx",
            "vx1",
            "v+x"
          ] do
        assert WeatherHelpers.scan_weather_data(data) == {@empty, data}
      end
    end

    test "leaves an unknown marker followed by dots as comment text" do
      assert WeatherHelpers.scan_weather_data("a...") == {@empty, "a..."}
    end

    test "consumes a missing lowercase luminosity" do
      assert WeatherHelpers.scan_weather_data("l...") == {@empty, ""}
    end

    test "reads positionless wind direction digits in order" do
      assert WeatherHelpers.scan_weather_data("c123s004") ==
               {%{@empty | wind_direction: 123, wind_speed: 4}, ""}
    end

    test "reads a slash speed after positionless wind direction in digit order" do
      assert WeatherHelpers.scan_weather_data("c220/123") ==
               {%{@empty | wind_direction: 220, wind_speed: 123}, ""}
    end

    test "stops after positionless wind direction when the speed has a non-digit" do
      assert WeatherHelpers.scan_weather_data("c220sx23") == {%{@empty | wind_direction: 220}, "sx23"}
      assert WeatherHelpers.scan_weather_data("c220/x23") == {%{@empty | wind_direction: 220}, "/x23"}
    end

    test "skips a missing positionless wind speed" do
      assert WeatherHelpers.scan_weather_data("c220s...g005") ==
               {%{@empty | wind_direction: 220, wind_gust: 5}, ""}
    end

    test "reads a negative temperature" do
      assert WeatherHelpers.scan_weather_data("t-05h50") == {%{@empty | temperature: -5, humidity: 50}, ""}
    end

    test "accepts 150 degrees as the highest temperature" do
      assert WeatherHelpers.scan_weather_data("t150") == {%{@empty | temperature: 150}, ""}
    end

    test "reports a direction of 360 as 0" do
      assert WeatherHelpers.scan_weather_data("360/005") == {%{@empty | wind_direction: 0, wind_speed: 5}, ""}
    end

    test "skips counter and voltage digits up to the first non-digit" do
      for data <- ["#12x", "v12x", "v+12x", "v-12x"] do
        assert WeatherHelpers.scan_weather_data(data) == {@empty, "x"}
      end
    end
  end

  describe "scan_weather_data/1 digit positions" do
    @field_widths [{"g", 3}, {"t", 3}, {"r", 3}, {"p", 3}, {"P", 3}, {"L", 3}, {"l", 3}, {"s", 3}, {"h", 2}, {"b", 5}]

    test "leaves a field as comment text when any of its digits is not a digit" do
      for {marker, width} <- @field_widths, position <- 0..(width - 1) do
        digits = "1" |> String.duplicate(width) |> String.to_charlist() |> List.replace_at(position, ?x) |> to_string()
        data = marker <> digits

        assert WeatherHelpers.scan_weather_data(data) == {@empty, data}
      end
    end

    test "leaves a leading direction and speed as comment text when any of its digits is not a digit" do
      for position <- [0, 1, 2, 4, 5, 6] do
        data = "123/456" |> String.to_charlist() |> List.replace_at(position, ?x) |> to_string()

        assert WeatherHelpers.scan_weather_data(data) == {@empty, data}
      end
    end

    test "leaves a leading direction before a dotted speed as comment text when a digit is not a digit" do
      for position <- 0..2 do
        data = "123/..." |> String.to_charlist() |> List.replace_at(position, ?x) |> to_string()

        assert WeatherHelpers.scan_weather_data(data) == {@empty, data}
      end
    end

    test "leaves a dotted direction before a speed as comment text when a digit is not a digit" do
      for position <- 4..6 do
        data = ".../456" |> String.to_charlist() |> List.replace_at(position, ?x) |> to_string()

        assert WeatherHelpers.scan_weather_data(data) == {@empty, data}
      end
    end

    test "leaves a positionless wind direction as comment text when any of its digits is not a digit" do
      for position <- 1..3 do
        data = "c123" |> String.to_charlist() |> List.replace_at(position, ?x) |> to_string()

        assert WeatherHelpers.scan_weather_data(data) == {@empty, data}
      end
    end

    test "stops after the positionless wind direction when any speed digit is not a digit" do
      for lead <- ["s", "/"], position <- 0..2 do
        speed = "123" |> String.to_charlist() |> List.replace_at(position, ?x) |> to_string()

        assert WeatherHelpers.scan_weather_data("c220" <> lead <> speed) ==
                 {%{@empty | wind_direction: 220}, lead <> speed}
      end
    end

    test "reads asymmetric digits in order for each three-digit field" do
      assert WeatherHelpers.scan_weather_data("r012p120P201") ==
               {%{@empty | rain_1h: 0.12, rain_24h: 1.2, rain_since_midnight: 2.01}, ""}

      assert WeatherHelpers.scan_weather_data("g123t045s789L012") ==
               {%{@empty | wind_gust: 123, temperature: 45, snow: 78.9, luminosity: 12}, ""}
    end

    test "reads a negative temperature of two or three digits" do
      assert WeatherHelpers.scan_weather_data("t-15") == {%{@empty | temperature: -15}, ""}
      assert WeatherHelpers.scan_weather_data("t-99") == {%{@empty | temperature: -99}, ""}
      assert WeatherHelpers.scan_weather_data("t-100") == {%{@empty | temperature: -100}, ""}
      assert WeatherHelpers.scan_weather_data("t-101") == {%{@empty | temperature: nil}, ""}
    end

    test "keeps a wind direction of 359 and reports 360 as 0" do
      assert WeatherHelpers.scan_weather_data("359/001") == {%{@empty | wind_direction: 359, wind_speed: 1}, ""}
      assert WeatherHelpers.scan_weather_data("c359s001") == {%{@empty | wind_direction: 359, wind_speed: 1}, ""}
    end
  end

  describe "legacy timestamp digit positions" do
    test "ignores a seven-byte timestamp when any of its digits is not a digit" do
      for marker <- ["h", "z", "/"], position <- 0..5 do
        data = ("123456" |> String.to_charlist() |> List.replace_at(position, ?x) |> to_string()) <> marker

        assert WeatherHelpers.extract_timestamp_and_data(data) == {nil, data}
      end
    end

    test "finds a timestamp after leading bytes and removes only the timestamp" do
      assert WeatherHelpers.extract_timestamp_and_data("ab123456zrest") == {"123456z", "abrest"}
    end
  end

  describe "field compatibility helpers" do
    test "read their value from the shared scanner" do
      data = "123/045g015t090r001p002P003h00b10161l400s025"

      assert WeatherHelpers.parse_wind_direction(data) == 123
      assert WeatherHelpers.parse_wind_speed(data) == 45
      assert WeatherHelpers.parse_wind_gust(data) == 15
      assert WeatherHelpers.parse_temperature(data) == 90
      assert WeatherHelpers.parse_rainfall_1h(data) == 0.01
      assert WeatherHelpers.parse_rainfall_24h(data) == 0.02
      assert WeatherHelpers.parse_rainfall_since_midnight(data) == 0.03
      assert WeatherHelpers.parse_humidity(data) == 100
      assert WeatherHelpers.parse_pressure(data) == 1016.1
      assert WeatherHelpers.parse_luminosity(data) == 1400
      assert WeatherHelpers.parse_snow(data) == 2.5
    end
  end
end
