defmodule Aprs.ObjectMutationTest do
  use ExUnit.Case, async: true

  alias Aprs.Object

  @uncompressed "4903.50N/07201.75W>"
  @compressed_bytes "!!!!!!!!>!!!"

  describe "parse/1 without the data type indicator" do
    test "parses an object name, status and position from the first byte" do
      assert %{
               data_type: :object,
               object_name: "OBJECTNAM",
               live_killed: "*",
               alive: 1,
               timestamp: nil,
               position_format: :uncompressed,
               format: :uncompressed,
               latitude: latitude,
               longitude: longitude,
               symbol_table_id: "/",
               symbol_code: ">",
               comment: "hi"
             } = Object.parse("OBJECTNAM*1234567" <> @uncompressed <> "hi")

      assert_in_delta latitude, 49.05833, 0.0001
      assert_in_delta longitude, -72.02917, 0.0001
    end

    test "returns the raw data for input shorter than the 17 byte header" do
      assert Object.parse("OBJECTNAM*123456") == %{data_type: :object, raw_data: "OBJECTNAM*123456"}
    end

    test "parses a header of exactly 17 bytes with an empty comment" do
      assert %{object_name: "OBJECTNAM", comment: "", position_format: :unknown} = Object.parse("OBJECTNAM*1234567")
    end
  end

  describe "parse/1 header fields" do
    test "trims the padding from the object name" do
      assert %{object_name: "AB"} = Object.parse(";AB       *1234567" <> @uncompressed)
    end

    test "reports a live object as alive 1" do
      assert %{live_killed: "*", alive: 1} = Object.parse(";OBJECTNAM*1234567" <> @uncompressed)
    end

    test "reports a killed object as alive 0" do
      assert %{live_killed: "_", alive: 0} = Object.parse(";OBJECTNAM_1234567" <> @uncompressed)
    end

    test "reports an unrecognized status byte as alive 0" do
      assert %{live_killed: "?", alive: 0} = Object.parse(";OBJECTNAM?1234567" <> @uncompressed)
    end

    test "takes the position from the byte after the seven-byte timestamp" do
      assert %{timestamp: nil, symbol_table_id: "/", comment: "x"} =
               Object.parse(";OBJECTNAM*1234567" <> "4903.50N/07201.75W>x")
    end
  end

  describe "parse/1 position format by first byte" do
    for first <- ["0", "9"] do
      test "treats a position starting with #{first} as uncompressed" do
        data = ";OBJECTNAM*1234567" <> unquote(first) <> "000.00N/00000.00E>"
        assert %{position_format: :uncompressed, format: :uncompressed} = Object.parse(data)
      end
    end

    test "parses an uncompressed latitude of 0 degrees" do
      result = Object.parse(";OBJECTNAM*1234567" <> "0000.00N/00000.00E>")

      assert result.latitude == 0.0
      assert result.longitude == 0.0
      assert result.has_position
    end

    test "parses an uncompressed latitude of 90 degrees" do
      assert %{latitude: 90.0, longitude: 180.0, has_position: true} =
               Object.parse(";OBJECTNAM*1234567" <> "9000.00N/18000.00E>")
    end

    test "treats a full-length position starting with a colon as unknown" do
      data = ";OBJECTNAM*1234567" <> ":000.00N/00000.00E>"

      assert %{position_format: :unknown, format: :uncompressed, has_position: false} = Object.parse(data)
    end

    for first <- [":", "@", "[", "`", "k", "!", " ", "~"] do
      test "treats a position starting with #{inspect(first)} as unknown" do
        data = ";OBJECTNAM*1234567" <> unquote(first) <> @compressed_bytes

        assert %{position_format: :unknown, format: :uncompressed, has_position: false} = Object.parse(data)
      end
    end

    for first <- ["/", "\\", "A", "B", "Y", "Z", "a", "b", "i", "j"] do
      test "treats a position starting with #{inspect(first)} as compressed" do
        data = ";OBJECTNAM*1234567" <> unquote(first) <> @compressed_bytes

        assert %{position_format: :compressed, format: :compressed, symbol_table_id: symbol_table_id} =
                 Object.parse(data)

        assert symbol_table_id == unquote(first)
      end
    end

    test "parses a compressed position of exactly 13 bytes" do
      assert %{
               position_format: :compressed,
               comment: "",
               latitude: 90.0,
               longitude: -180.0,
               symbol_code: ">",
               compression_type: "!"
             } = Object.parse(";OBJECTNAM*1234567" <> "/" <> @compressed_bytes)
    end

    test "treats a compressed position of 12 bytes as unknown" do
      data = ";OBJECTNAM*1234567" <> "/!!!!!!!!>!!"

      assert %{position_format: :unknown, format: :uncompressed, comment: "!!!!!!!!>!!"} = Object.parse(data)
    end
  end

  describe "parse/1 compressed position fields" do
    test "reports posambiguity 0, the compressed resolution and the course for a compressed position" do
      result = Object.parse(";OBJECTNAM*1234567" <> "/" <> @compressed_bytes)

      assert %{posambiguity: 0, posresolution: 0.291, course: 360} = result
      assert result.speed == 0.0
    end

    test "reports no position when only the compressed latitude decodes" do
      assert %{latitude: 90.0, longitude: nil, has_position: false} =
               Object.parse(";OBJECTNAM*1234567/!!!!~~~~>!!!")
    end

    test "reports no position when only the compressed longitude decodes" do
      assert %{latitude: nil, longitude: -180.0, has_position: false} =
               Object.parse(";OBJECTNAM*1234567/~~~~!!!!>!!!")
    end

    test "reports a position when both compressed coordinates decode" do
      assert %{has_position: true} = Object.parse(";OBJECTNAM*1234567/" <> @compressed_bytes)
    end

    test "merges the decoded cs bytes with the position fields" do
      result = Object.parse(";OBJECTNAM*1234567/!!!!!!!!>!!1")

      assert result.altitude == 1.0
      assert result.compression_type == "1"
      assert result.position_format == :compressed
    end
  end

  describe "parse/1 uncompressed position fields" do
    test "reports the position resolution and zero ambiguity" do
      assert %{posambiguity: 0, posresolution: 18.52} = Object.parse(";OBJECTNAM*1234567" <> @uncompressed)
    end

    test "reports the ambiguity of a masked latitude" do
      assert %{posambiguity: 2, posresolution: 1852.0, has_position: true} =
               Object.parse(";OBJECTNAM*1234567" <> "4903.  N/07201.75W>")
    end

    test "reports no position for an uncompressed position with an invalid latitude" do
      data = ";OBJECTNAM*1234567" <> "9100.00N/07201.75W>"

      assert %{latitude: nil, longitude: nil, has_position: false, position_format: :uncompressed} =
               Object.parse(data)
    end

    test "keeps a truncated uncompressed position as an unknown format comment" do
      data = ";OBJECTNAM*1234567" <> "4903.50N/"

      assert %{
               position_format: :unknown,
               format: :uncompressed,
               comment: "4903.50N/",
               latitude: nil,
               longitude: nil,
               has_position: false
             } = Object.parse(data)
    end
  end

  describe "parse/1 unknown position" do
    test "marks an unrecognized position as the uncompressed format" do
      assert %{position_format: :unknown, format: :uncompressed, comment: "unknownformat"} =
               Object.parse(";OBJECTNAM*1234567unknownformat")
    end
  end
end
