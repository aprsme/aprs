defmodule Aprs.NMEAHelpersMutationTest do
  use ExUnit.Case, async: true

  alias Aprs.NMEAHelpers

  @mph_per_unit 0.0621371192
  @zero_field "0000"

  defp ultw(fields), do: "ULTW" <> Enum.join(fields)

  defp weather_with(index, field) do
    fields = List.replace_at(List.duplicate(@zero_field, 12), index, field)
    assert {:ok, %{weather: weather}} = NMEAHelpers.parse_nmea_sentence(ultw(fields))
    weather
  end

  defp rmc(speed, course), do: "$GPRMC,123519,A,4807.038,N,01131.000,E,#{speed},#{course},230394,003.1,W*6A"
  defp vtg(speed, course), do: "$GPVTG,#{course},T,034.4,M,#{speed},N,010.2,K*48"

  describe "talker ids" do
    @rmc_body "RMC,123519,A,4807.038,N,01131.000,E,022.4,084.4,230394,003.1,W*6A"

    test "accepts A and Z as either talker letter" do
      for talker <- ["AA", "ZZ", "AZ", "ZA"] do
        assert {:ok, %{nmea_type: :rmc}} = NMEAHelpers.parse_nmea_sentence("$" <> talker <> @rmc_body)
      end
    end

    test "rejects a talker letter just outside A to Z, with and without the dollar sign" do
      for talker <- ["@P", "[P", "P@", "P[", "gp", "Pp", "1P", "P1"] do
        assert NMEAHelpers.parse_nmea_sentence("$" <> talker <> @rmc_body) ==
                 {:error, "Unsupported NMEA sentence type"}

        assert NMEAHelpers.parse_nmea_sentence(talker <> @rmc_body) == {:error, "Not an NMEA sentence"}
      end
    end
  end

  describe "GGA" do
    test "reports no fix for a truncated sentence whose fix quality is 0" do
      assert NMEAHelpers.parse_nmea_sentence("$GPGGA,123519,4807.038,N,01131.000,E,0") == {:error, "GGA no fix"}
    end

    test "reports no fix before validating the coordinates" do
      assert NMEAHelpers.parse_nmea_sentence("$GPGGA,123519,x,N,y,E,0,08,0.9,545.4,M") == {:error, "GGA no fix"}
    end

    test "rejects an altitude that is not a number" do
      assert NMEAHelpers.parse_nmea_sentence("$GPGGA,123519,4807.038,N,01131.000,E,1,08,0.9,abc,M,46.9,M,,*47") ==
               {:error, "Invalid GGA altitude"}
    end
  end

  describe "speed" do
    test "accepts a speed of 0" do
      assert {:ok, %{speed: speed}} = NMEAHelpers.parse_nmea_sentence(rmc("0.0", "084.4"))
      assert speed == 0.0
    end

    test "rejects a negative speed" do
      assert NMEAHelpers.parse_nmea_sentence(rmc("-0.5", "084.4")) == {:error, "Invalid speed"}
      assert NMEAHelpers.parse_nmea_sentence(vtg("-0.5", "084.4")) == {:error, "Invalid speed"}
    end

    test "rejects a speed that is not a number" do
      assert NMEAHelpers.parse_nmea_sentence(rmc("fast", "084.4")) == {:error, "Invalid speed"}
      assert NMEAHelpers.parse_nmea_sentence(rmc("12x", "084.4")) == {:error, "Invalid speed"}
    end

    test "leaves an empty speed unknown" do
      assert {:ok, %{speed: nil}} = NMEAHelpers.parse_nmea_sentence(rmc("", "084.4"))
    end
  end

  describe "course" do
    test "accepts 360 degrees" do
      assert {:ok, %{course: 360}} = NMEAHelpers.parse_nmea_sentence(rmc("1.0", "360.0"))
    end

    test "truncates a course just below 360" do
      assert {:ok, %{course: 359}} = NMEAHelpers.parse_nmea_sentence(rmc("1.0", "359.9"))
    end

    test "reports a course that truncates to 0 as 360" do
      assert {:ok, %{course: 360}} = NMEAHelpers.parse_nmea_sentence(rmc("1.0", "0.5"))
    end

    test "rejects a course outside 0 to 360" do
      for course <- ["360.5", "-0.5", "400.0"] do
        assert NMEAHelpers.parse_nmea_sentence(rmc("1.0", course)) == {:error, "Invalid course"}
        assert NMEAHelpers.parse_nmea_sentence(vtg("1.0", course)) == {:error, "Invalid course"}
      end
    end

    test "rejects a course that is not a number" do
      assert NMEAHelpers.parse_nmea_sentence(rmc("1.0", "north")) == {:error, "Invalid course"}
    end
  end

  describe "Ultimeter conversion" do
    test "converts every field of a payload with distinct values" do
      fields = [
        "0010",
        "0040",
        "0123",
        "0064",
        "2770",
        "00FA",
        "0190",
        "01F4",
        "016D",
        "059F",
        "00C8",
        "0020"
      ]

      assert {:ok, %{weather: weather}} = NMEAHelpers.parse_nmea_sentence(ultw(fields))

      assert_in_delta weather.wind_peak, 16 * @mph_per_unit, 1.0e-9
      assert weather.wind_direction == 90.0
      assert_in_delta weather.outdoor_temperature, 29.1, 1.0e-9
      assert_in_delta weather.rain_total, 1.0, 1.0e-9
      assert_in_delta weather.barometer, 1009.6, 1.0e-9
      assert_in_delta weather.indoor_temperature, 25.0, 1.0e-9
      assert_in_delta weather.outdoor_humidity, 40.0, 1.0e-9
      assert_in_delta weather.indoor_humidity, 50.0, 1.0e-9
      assert weather.date == 365
      assert weather.time == 1439
      assert_in_delta weather.rain_today, 2.0, 1.0e-9
      assert_in_delta weather.wind_average, 32 * @mph_per_unit, 1.0e-9
    end

    test "pads a 46-byte payload with 00 after its last two bytes" do
      payload = String.duplicate("0000", 11) <> "20"

      assert {:ok, %{weather: weather}} = NMEAHelpers.parse_nmea_sentence("ULTW" <> payload)
      assert_in_delta weather.wind_average, 8192 * @mph_per_unit, 1.0e-9
    end

    test "treats a field with a negative value as missing for unsigned quantities" do
      assert weather_with(0, "FFFF").wind_peak == nil
      assert weather_with(3, "FFFF").rain_total == nil
      assert weather_with(4, "FFFF").barometer == nil
      assert weather_with(10, "FFFF").rain_today == nil
      assert weather_with(11, "FFFF").wind_average == nil
    end

    test "keeps a zero value for unsigned quantities" do
      weather = weather_with(0, @zero_field)

      assert weather.wind_peak == 0.0
      assert weather.rain_total == 0.0
      assert weather.barometer == 0.0
      assert weather.rain_today == 0.0
      assert weather.wind_average == 0.0
    end

    test "reads the highest humidity as 100 percent and rejects 100.1" do
      assert_in_delta weather_with(6, "03E8").outdoor_humidity, 100.0, 1.0e-9
      assert weather_with(6, "03E9").outdoor_humidity == nil
      assert weather_with(7, "03E9").indoor_humidity == nil
    end

    test "reads a humidity of 0 and rejects a negative humidity" do
      assert weather_with(6, @zero_field).outdoor_humidity == 0.0
      assert weather_with(6, "FFFF").outdoor_humidity == nil
      assert weather_with(7, "FFFF").indoor_humidity == nil
    end

    test "reads wind direction from 0 up to 255 sixty-fourths" do
      assert weather_with(1, @zero_field).wind_direction == 0.0
      assert weather_with(1, "00FF").wind_direction == 358.59375
    end

    test "rejects a wind direction above 255 or below 0" do
      assert weather_with(1, "0100").wind_direction == nil
      assert weather_with(1, "FFFF").wind_direction == nil
    end

    test "accepts day 0 and 365 and rejects day 366 or a negative day" do
      assert weather_with(8, @zero_field).date == 0
      assert weather_with(8, "016D").date == 365
      assert weather_with(8, "016E").date == nil
      assert weather_with(8, "FFFF").date == nil
    end

    test "accepts minute 0 and 1439 and rejects minute 1440 or a negative minute" do
      assert weather_with(9, @zero_field).time == 0
      assert weather_with(9, "059F").time == 1439
      assert weather_with(9, "05A0").time == nil
      assert weather_with(9, "FFFF").time == nil
    end

    test "treats 7FFF as positive and 8000 as the lowest negative value" do
      assert_in_delta weather_with(2, "7FFF").outdoor_temperature, 3276.7, 1.0e-9
      assert_in_delta weather_with(2, "8000").outdoor_temperature, -3276.8, 1.0e-9
    end

    test "treats a dashed field as missing" do
      weather = weather_with(2, "----")

      assert weather.outdoor_temperature == nil
    end
  end
end
