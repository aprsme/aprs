defmodule Aprs.PositionCommentEdgesTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Aprs.Object
  alias Aprs.PositionComment

  @object_head ";LEADER   *092345z4903.50N/07201.75W>"

  describe "parse/1 without a comment" do
    test "a position with no comment is returned untouched" do
      position = %{data_type: :item, latitude: 1.0}

      assert PositionComment.parse(position) == position
    end
  end

  describe "course and speed" do
    test "a course inside the compass range is extracted" do
      object = Object.parse(@object_head <> "088/036Text")

      assert object.course == 88
      assert object.speed == 36.0
      assert object.comment == "Text"
    end

    test "a course over 360 degrees is not a course and stays in the comment" do
      object = Object.parse(@object_head <> "999/036Text")

      assert object.comment == "999/036Text"
      refute Map.has_key?(object, :course)
      refute Map.has_key?(object, :speed)
    end

    property "three digits are a course only when they are a compass bearing" do
      check all course <- integer(0..999),
                speed <- integer(0..999) do
        field = pad(course) <> "/" <> pad(speed)
        object = Object.parse(@object_head <> field <> "Text")

        if course <= 360 do
          assert object.course in 1..360
          assert object.speed == speed * 1.0
          assert object.comment == "Text"
        else
          assert object.comment == field <> "Text"
          refute Map.has_key?(object, :course)
        end
      end
    end
  end

  describe "altitude" do
    test "six digits after the marker are an altitude" do
      object = Object.parse(@object_head <> "/A=001234 tail")

      assert object.altitude == 1234.0
      assert object.comment == "tail"
    end

    test "seven digits after the marker are not an altitude" do
      object = Object.parse(@object_head <> "/A=1234567 tail")

      assert object.comment == "A=1234567 tail"
      refute Map.has_key?(object, :altitude)
    end

    property "an altitude marker is honoured only for five or six in-range digits" do
      check all digits <- integer(1..9),
                value <- string(?0..?9, length: digits) do
        object = Object.parse(@object_head <> "/A=" <> value <> " tail")

        cond do
          digits in 5..6 and String.to_integer(value) <= 500_000 ->
            assert object.altitude == String.to_integer(value) * 1.0
            assert object.comment == "tail"

          digits in 5..6 ->
            assert object.comment == "/A=" <> value <> " tail"
            refute Map.has_key?(object, :altitude)

          true ->
            assert object.comment == "A=" <> value <> " tail"
            refute Map.has_key?(object, :altitude)
        end
      end
    end
  end

  describe "four digit markers" do
    test "PHG with four digits is extracted" do
      object = Object.parse(@object_head <> "PHG5360 tail")

      assert object.phg == "5360"
      assert object.comment == "tail"
    end

    test "PHG followed by a fifth digit is not a PHG value" do
      object = Object.parse(@object_head <> "PHG12345 tail")

      assert object.phg == nil
      assert object.comment == "PHG12345 tail"
    end

    test "PHG followed by letters is not a PHG value" do
      object = Object.parse(@object_head <> "PHGab tail padding")

      assert object.phg == nil
      assert object.comment == "PHGab tail padding"
    end

    test "RNG with four digits is a radio range" do
      object = Object.parse(@object_head <> "RNG0050 tail")

      assert object.radiorange == 50
      assert object.comment == "tail"
    end

    test "RNG followed by a fifth digit is not a radio range" do
      object = Object.parse(@object_head <> "RNG12345 tail")

      refute Map.has_key?(object, :radiorange)
      assert object.comment == "RNG12345 tail"
    end
  end

  describe "parse/1 on a position map" do
    @thousandth 0.001 / 60

    test "extracts weather for the weather symbol" do
      result = PositionComment.parse(position("c220s004g005t077 hi", symbol_code: "_"))

      assert %{wind_direction: 220, wind_speed: 4, wind_gust: 5, temperature: 77} = result.weather
      assert result.comment == "hi"
    end

    test "does not read a course from a weather station comment" do
      result = PositionComment.parse(position("088/036 hi", symbol_code: "_"))

      refute Map.has_key?(result, :course)
      refute Map.has_key?(result, :speed)
      assert result.weather.wind_direction == 88
    end

    test "leaves the weather alone for other symbols" do
      result = PositionComment.parse(position("c220s004g005t077"))

      refute Map.has_key?(result, :weather)
      assert result.comment == "c220s004g005t077"
    end

    test "runs the pipeline on a map without a symbol code" do
      result = PositionComment.parse(%{comment: " /A=001234 hi"})

      assert result == %{
               comment: "hi",
               altitude: 1234.0,
               latitude: nil,
               longitude: nil,
               has_position: false,
               phg: nil
             }
    end

    test "returns a map whose comment is not a binary untouched" do
      with_symbol = %{comment: nil, symbol_code: ">"}
      without_symbol = %{comment: nil}

      assert PositionComment.parse(with_symbol) == with_symbol
      assert PositionComment.parse(without_symbol) == without_symbol
    end

    test "applies DAO precision to the coordinates" do
      result = PositionComment.parse(position("!W52! hi"))

      assert_in_delta result.latitude, 49.0 + 5 * @thousandth, 1.0e-12
      assert_in_delta result.longitude, -72.0 - 2 * @thousandth, 1.0e-12
      assert result.daodatumbyte == "W"
      assert result.comment == "hi"
    end

    test "applies DAO precision when the map has no ambiguity field" do
      result = PositionComment.parse(Map.delete(position("!W52!"), :posambiguity))

      assert_in_delta result.latitude, 49.0 + 5 * @thousandth, 1.0e-12
    end

    test "keeps an ambiguous position as decoded despite a DAO extension" do
      result = PositionComment.parse(position("!W52!", posambiguity: 1))

      assert result.latitude == 49.0
      assert result.longitude == -72.0
    end

    test "reports nil coordinates for a map without a position" do
      result = PositionComment.parse(%{comment: "!W52!", symbol_code: ">"})

      assert result.latitude == nil
      assert result.longitude == nil
      assert result.has_position == false
    end

    test "sets has_position from the coordinates" do
      assert PositionComment.parse(position("", has_position: false)).has_position == true
      assert PositionComment.parse(position("", longitude: nil)).has_position == false
    end

    test "replaces fields already on the map with values from the comment" do
      result = PositionComment.parse(position("/A=001234", altitude: 1.0))

      assert result.altitude == 1234.0
    end
  end

  describe "course and speed on a position map" do
    test "accepts a course of 360 degrees" do
      assert %{course: 360, speed: 10.0, comment: "hi"} = PositionComment.parse(position("360/010hi"))
    end

    test "rejects a course of 361 degrees" do
      result = PositionComment.parse(position("361/010hi"))

      refute Map.has_key?(result, :course)
      assert result.comment == "361/010hi"
    end

    test "reports a course of 000 as 360 degrees" do
      assert %{course: 360} = PositionComment.parse(position("000/010hi"))
    end

    test "keeps a course of 001 as 1 degree" do
      assert %{course: 1, speed: 10.0} = PositionComment.parse(position("001/010hi"))
    end

    test "rejects a course and speed field with a non-digit in any digit position" do
      for field <- [" 88/036", "0 8/036", "08 /036", "088/ 36", "088/0 6", "088/03 "] do
        result = PositionComment.parse(position(field <> "hi"))

        refute Map.has_key?(result, :course)
        refute Map.has_key?(result, :speed)
        assert result.comment == String.trim(field <> "hi")
      end
    end

    test "rejects a course field that starts with a slash" do
      result = PositionComment.parse(position("x/88/036hi"))

      refute Map.has_key?(result, :course)
      assert result.comment == "x/88/036hi"
    end
  end

  describe "altitude on a position map" do
    test "accepts the lowest and highest altitudes" do
      assert %{altitude: -10_000.0, comment: "hi"} = PositionComment.parse(position("/A=-10000 hi"))
      assert %{altitude: 500_000.0, comment: "hi"} = PositionComment.parse(position("/A=500000 hi"))
    end

    test "leaves altitudes just outside the range in the comment" do
      for raw <- ["/A=-10001 hi", "/A=500001 hi"] do
        result = PositionComment.parse(position(raw))

        refute Map.has_key?(result, :altitude)
        assert result.comment == raw
      end
    end

    test "reads a negative altitude" do
      assert %{altitude: -100.0} = PositionComment.parse(position("/A=-00100"))
    end

    test "rejects a negative altitude with four digits" do
      result = PositionComment.parse(position("/A=-0010 hi"))

      refute Map.has_key?(result, :altitude)
      assert result.comment == "A=-0010 hi"
    end

    test "rejects an altitude with four digits" do
      result = PositionComment.parse(position("/A=1234 hi"))

      refute Map.has_key?(result, :altitude)
      assert result.comment == "A=1234 hi"
    end

    test "reads a five digit altitude" do
      assert %{altitude: 12_345.0} = PositionComment.parse(position("/A=12345"))
    end

    test "rejects an altitude with seven digits" do
      refute Map.has_key?(PositionComment.parse(position("/A=1234567")), :altitude)
    end

    test "finds an altitude after a marker without one" do
      result = PositionComment.parse(position("/A=12 x/A=001234 hi"))

      assert result.altitude == 1234.0
      assert result.comment == "A=12 x hi"
    end

    test "finds an altitude right after a marker without one" do
      assert %{altitude: 1234.0, comment: "A="} = PositionComment.parse(position("/A=/A=001234"))
    end

    test "keeps text in front of the altitude" do
      assert %{altitude: 1234.0, comment: "abc  hi"} = PositionComment.parse(position("abc /A=001234 hi"))
    end

    test "cuts the comment delimiter that follows an altitude" do
      assert %{altitude: 1234.0, comment: "Hello"} = PositionComment.parse(position("/A=001234/Hello"))
    end
  end

  describe "four digit markers on a position map" do
    test "rejects a PHG value that starts with a letter" do
      result = PositionComment.parse(position("PHGx234 hi"))

      assert result.phg == nil
      assert result.comment == "PHGx234 hi"
    end

    test "finds a PHG value after a marker without one" do
      assert %{phg: "5360", comment: "PHGx PHG"} = PositionComment.parse(position("PHGx PHGPHG5360"))
    end

    test "reads a PHG value at the very end of the comment" do
      assert %{phg: "5360", comment: ""} = PositionComment.parse(position("PHG5360"))
    end

    test "finds a radio range after a marker without one" do
      assert %{radiorange: 50, comment: "RNG"} = PositionComment.parse(position("RNGRNG0050"))
    end
  end

  defp position(comment, overrides \\ []) do
    Enum.into(overrides, %{
      comment: comment,
      symbol_code: ">",
      position_format: :uncompressed,
      latitude: 49.0,
      longitude: -72.0,
      posambiguity: 0
    })
  end

  defp pad(value), do: value |> Integer.to_string() |> String.pad_leading(3, "0")
end
