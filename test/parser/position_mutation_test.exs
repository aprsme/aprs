defmodule Aprs.PositionBoundaryTest do
  use ExUnit.Case, async: true

  alias Aprs.Position

  @lat "4903.50N"
  @lon "07201.75W"

  defp replace_at(string, index, char),
    do: binary_part(string, 0, index) <> char <> binary_part(string, index + 1, byte_size(string) - index - 1)

  describe "valid_latitude_format?/1" do
    test "accepts the sample latitude" do
      assert Position.valid_latitude_format?(@lat)
    end

    test "accepts digits from 0 to 9 and rejects their neighbors in both degree positions" do
      for index <- [0, 1] do
        for ok <- ["0", "9"], do: assert(Position.valid_latitude_format?(replace_at(@lat, index, ok)))
        for bad <- ["/", ":"], do: refute(Position.valid_latitude_format?(replace_at(@lat, index, bad)))
      end
    end

    test "accepts minute tens from 0 to 7 or a space and rejects 8 and the neighbors of 0" do
      for ok <- ["0", "7", " "], do: assert(Position.valid_latitude_format?(replace_at(@lat, 2, ok)))
      for bad <- ["/", "8", "9", ":"], do: refute(Position.valid_latitude_format?(replace_at(@lat, 2, bad)))
    end

    test "accepts digits or a space in the minute units and both fraction positions" do
      for index <- [3, 5, 6] do
        for ok <- ["0", "9", " "], do: assert(Position.valid_latitude_format?(replace_at(@lat, index, ok)))
        for bad <- ["/", ":", "x"], do: refute(Position.valid_latitude_format?(replace_at(@lat, index, bad)))
      end
    end

    test "requires a period before the fraction" do
      refute Position.valid_latitude_format?(replace_at(@lat, 4, ","))
      refute Position.valid_latitude_format?(replace_at(@lat, 4, "/"))
      refute Position.valid_latitude_format?(replace_at(@lat, 4, "-"))
    end

    test "accepts N, n, S and s and rejects the neighbors of each" do
      for ok <- ["N", "n", "S", "s"], do: assert(Position.valid_latitude_format?(replace_at(@lat, 7, ok)))

      for bad <- ["M", "O", "m", "o", "R", "T", "r", "t", "E", "W"],
          do: refute(Position.valid_latitude_format?(replace_at(@lat, 7, bad)))
    end

    test "rejects fields that are not eight bytes long" do
      refute Position.valid_latitude_format?("903.50N")
      refute Position.valid_latitude_format?("04903.50N")
    end
  end

  describe "valid_longitude_format?/1" do
    test "accepts the sample longitude" do
      assert Position.valid_longitude_format?(@lon)
    end

    test "accepts digits from 0 to 9 and rejects their neighbors in all three degree positions" do
      for index <- [0, 1, 2] do
        for ok <- ["0", "9"], do: assert(Position.valid_longitude_format?(replace_at(@lon, index, ok)))
        for bad <- ["/", ":"], do: refute(Position.valid_longitude_format?(replace_at(@lon, index, bad)))
      end
    end

    test "accepts minute tens from 0 to 7 or a space and rejects 8 and the neighbors of 0" do
      for ok <- ["0", "7", " "], do: assert(Position.valid_longitude_format?(replace_at(@lon, 3, ok)))
      for bad <- ["/", "8", "9", ":"], do: refute(Position.valid_longitude_format?(replace_at(@lon, 3, bad)))
    end

    test "accepts digits or a space in the minute units and both fraction positions" do
      for index <- [4, 6, 7] do
        for ok <- ["0", "9", " "], do: assert(Position.valid_longitude_format?(replace_at(@lon, index, ok)))
        for bad <- ["/", ":", "x"], do: refute(Position.valid_longitude_format?(replace_at(@lon, index, bad)))
      end
    end

    test "requires a period before the fraction" do
      refute Position.valid_longitude_format?(replace_at(@lon, 5, ","))
      refute Position.valid_longitude_format?(replace_at(@lon, 5, "/"))
      refute Position.valid_longitude_format?(replace_at(@lon, 5, "-"))
    end

    test "accepts E, e, W and w and rejects the neighbors of each" do
      for ok <- ["E", "e", "W", "w"], do: assert(Position.valid_longitude_format?(replace_at(@lon, 8, ok)))

      for bad <- ["D", "F", "d", "f", "V", "X", "v", "x", "N", "S"],
          do: refute(Position.valid_longitude_format?(replace_at(@lon, 8, bad)))
    end

    test "rejects fields that are not nine bytes long" do
      refute Position.valid_longitude_format?("7201.75W")
      refute Position.valid_longitude_format?("007201.75W")
    end
  end

  describe "parse_aprs_position/2 hemispheres" do
    test "reads every hemisphere letter in either case" do
      for {lat_dir, sign} <- [{"N", 1}, {"n", 1}, {"S", -1}, {"s", -1}] do
        assert %{latitude: lat} = Position.parse_aprs_position("1030.00" <> lat_dir, "00000.00E")
        assert lat == sign * 10.5
      end

      for {lon_dir, sign} <- [{"E", 1}, {"e", 1}, {"W", -1}, {"w", -1}] do
        assert %{longitude: lon} = Position.parse_aprs_position("0000.00N", "01030.00" <> lon_dir)
        assert lon == sign * 10.5
      end
    end

    test "rejects hemisphere letters that belong to the other axis" do
      assert %{latitude: nil, longitude: nil} = Position.parse_aprs_position("1030.00E", "01030.00W")
      assert %{latitude: nil, longitude: nil} = Position.parse_aprs_position("1030.00N", "01030.00S")
    end
  end

  describe "parse_aprs_position/2 limits" do
    test "accepts the largest minutes below the pole and antimeridian" do
      assert %{latitude: lat, longitude: lon} = Position.parse_aprs_position("8959.99N", "17959.99E")
      assert_in_delta lat, 89 + 59.99 / 60, 1.0e-9
      assert_in_delta lon, 179 + 59.99 / 60, 1.0e-9
    end

    test "rejects any minutes past the pole" do
      assert %{latitude: nil, longitude: nil} = Position.parse_aprs_position("9000.01N", "00000.00E")
    end

    test "rejects any minutes past the antimeridian" do
      assert %{latitude: nil, longitude: nil} = Position.parse_aprs_position("0000.00N", "18000.01E")
    end

    test "rejects minutes of 60 or more that carry a latitude past the pole" do
      assert %{latitude: nil, longitude: nil} = Position.parse_aprs_position("8960.01N", "00000.00E")
    end

    test "rejects minutes of 60 or more that carry a longitude past the antimeridian" do
      assert %{latitude: nil, longitude: nil} = Position.parse_aprs_position("0000.00N", "17960.01E")
    end

    test "rejects a latitude whose longitude is malformed" do
      assert %{latitude: nil, longitude: nil, ambiguity: 0} = Position.parse_aprs_position("4903.50N", "bad")
    end

    test "rejects a longitude whose latitude is malformed" do
      assert %{latitude: nil, longitude: nil, ambiguity: 0} = Position.parse_aprs_position("bad", "07201.75W")
    end

    test "returns exact decimal degrees for the sample position" do
      assert %{latitude: lat, longitude: lon, ambiguity: 0} = Position.parse_aprs_position("4903.50N", "07201.75W")
      assert_in_delta lat, 49 + 3.5 / 60, 1.0e-12
      assert_in_delta lon, -(72 + 1.75 / 60), 1.0e-12
    end
  end

  describe "parse_aprs_position/2 ambiguity" do
    test "level 0 uses all four minute digits" do
      assert %{ambiguity: 0, latitude: lat, longitude: lon} = Position.parse_aprs_position("4912.34N", "07256.78E")
      assert_in_delta lat, 49 + 12.34 / 60, 1.0e-12
      assert_in_delta lon, 72 + 56.78 / 60, 1.0e-12
    end

    test "level 1 uses minutes to a tenth and adds 0.05" do
      assert %{ambiguity: 1, latitude: lat, longitude: lon} = Position.parse_aprs_position("4912.3 N", "07256.7 E")
      assert_in_delta lat, 49 + 12.35 / 60, 1.0e-12
      assert_in_delta lon, 72 + 56.75 / 60, 1.0e-12
    end

    test "level 2 uses whole minutes and adds 0.5" do
      assert %{ambiguity: 2, latitude: lat, longitude: lon} = Position.parse_aprs_position("4912.  N", "07256.  E")
      assert_in_delta lat, 49 + 12.5 / 60, 1.0e-12
      assert_in_delta lon, 72 + 56.5 / 60, 1.0e-12
    end

    test "level 3 uses the tens of minutes plus 5" do
      assert %{ambiguity: 3, latitude: lat, longitude: lon} = Position.parse_aprs_position("491 .  N", "0721 .  E")
      assert_in_delta lat, 49 + 15.0 / 60, 1.0e-12
      assert_in_delta lon, 72 + 15.0 / 60, 1.0e-12
    end

    test "level 3 on non-zero tens of minutes" do
      assert %{ambiguity: 3, latitude: lat, longitude: lon} = Position.parse_aprs_position("493 .  N", "0725 .  E")
      assert_in_delta lat, 49 + 35.0 / 60, 1.0e-12
      assert_in_delta lon, 72 + 55.0 / 60, 1.0e-12
    end

    test "level 4 centers on the half degree" do
      assert %{ambiguity: 4, latitude: 49.5, longitude: 72.5} = Position.parse_aprs_position("49  .  N", "072  .  E")
    end

    test "level 4 centers a southern western position" do
      assert %{ambiguity: 4, latitude: -49.5, longitude: -72.5} = Position.parse_aprs_position("49  .  S", "072  .  W")
    end

    test "latitude ambiguity also applies to the longitude digits" do
      assert %{ambiguity: 2, longitude: lon} = Position.parse_aprs_position("4912.  N", "07256.78E")
      assert_in_delta lon, 72 + 56.5 / 60, 1.0e-12
    end

    test "returns floats at every level" do
      for lat <- ["4912.34N", "4912.3 N", "4912.  N", "491 .  N", "49  .  N"] do
        assert %{latitude: la, longitude: lo} = Position.parse_aprs_position(lat, "07256.78E")
        assert is_float(la)
        assert is_float(lo)
      end
    end

    test "a space in the minute tens counts as zero" do
      assert %{ambiguity: 0, latitude: lat} = Position.parse_aprs_position("49 5.00N", "00000.00E")
      assert_in_delta lat, 49 + 5.0 / 60, 1.0e-12
    end
  end
end
