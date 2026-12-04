defmodule Aprs.ItemMutationTest do
  use ExUnit.Case, async: true

  alias Aprs.Item

  @uncompressed "4903.50N/07201.75W>"
  @compressed_bytes "!!!!!!!!>!!!"

  # The status byte chosen for an item is visible as the name it leaves behind.
  defp split(data) do
    result = Item.parse(")" <> data)
    {result[:item_name], result[:live_killed]}
  end

  describe "parse/1 status byte window" do
    test "accepts a live status byte at the tenth byte" do
      assert {"ABCDEFGHI", "!"} = split("ABCDEFGHI!" <> @uncompressed)
    end

    test "accepts a killed status byte at the tenth byte" do
      assert {"ABCDEFGHI", "_"} = split("ABCDEFGHI_" <> @uncompressed)
    end

    test "ignores a live status byte at the eleventh byte" do
      data = "ABCDEFGHIJ!" <> @uncompressed

      assert Item.parse(")" <> data) == %{item_name: data, raw_data: ")" <> data, data_type: :item}
    end

    test "ignores a killed status byte at the eleventh byte" do
      data = "ABCDEFGHIJ_" <> @uncompressed

      assert Item.parse(")" <> data) == %{item_name: data, raw_data: ")" <> data, data_type: :item}
    end

    test "accepts a status byte at the first byte" do
      assert %{item_name: "", live_killed: "!", alive: 1, latitude: latitude} = Item.parse(")!" <> @uncompressed)
      assert_in_delta latitude, 49.05833, 0.0001
    end

    test "returns the raw data when the item has no status byte" do
      assert Item.parse(")ABC") == %{item_name: "ABC", raw_data: ")ABC", data_type: :item}
    end
  end

  describe "parse/1 status byte ranking" do
    test "picks the earliest status byte when no candidate is followed by a position" do
      assert {"AB", "_"} = split("AB_CD!zzz")
    end

    test "picks the earliest status byte when the candidates are followed by text of equal rank" do
      assert {"AB", "!"} = split("AB!CD_zzz")
    end

    test "picks a status byte followed by an uncompressed position over an earlier one without" do
      assert {"AB_CD", "!"} = split("AB_CD!" <> @uncompressed)
    end

    test "picks a status byte followed by a compressed position over an earlier one without" do
      assert {"xy_kl", "!"} = split("xy_kl!/abcdefgh>!!!tail")
    end

    test "picks an uncompressed position over an earlier compressed position" do
      assert {"AB_/xx", "!"} = split("AB_/xx!" <> @uncompressed)
    end

    test "picks a compressed position over a later status byte followed by nothing" do
      assert {"xy", "_"} = split("xy_/abcdefgh>!!!")
    end

    test "keeps the earlier of two status bytes that are both followed by an uncompressed position" do
      assert {"AB", "!"} = split("AB!" <> @uncompressed <> "!" <> @uncompressed)
    end

    test "keeps the earlier of two status bytes that are both followed by a compressed position" do
      assert {"xy", "_"} = split("xy_/abcdefgh>!!!kl!/abcdefgh>!!!")
    end
  end

  describe "parse/1 uncompressed position prefix" do
    test "recognizes a valid latitude and longitude after the status byte" do
      assert {"xy_", "!"} = split("xy_!" <> @uncompressed)
    end

    test "recognizes a position of exactly 18 bytes" do
      assert {"xy_", "!"} = split("xy_!4903.50N/07201.75W")
    end

    test "rejects a position one byte short of 18" do
      assert {"xy", "_"} = split("xy_!4903.50N/07201.75")
    end

    test "rejects a position with a valid latitude and an invalid longitude" do
      assert {"xy", "_"} = split("xy_!4903.50N/07201.75X>")
    end

    test "rejects a position with an invalid latitude and a valid longitude" do
      assert {"xy", "_"} = split("xy_!4903.50X/07201.75W>")
    end

    test "rejects text that is too short to hold a position" do
      assert {"xy", "_"} = split("xy_!zz")
    end
  end

  describe "parse/1 compressed position prefix" do
    for {label, bytes} <- [
          {"the lowest code byte", "/abcdefgh!   "},
          {"the highest code byte", "/abcdefgh~   "},
          {"the lowest cs and type bytes", "/abcdefgh>   "},
          {"a backslash symbol table", "\\abcdefgh>xxx"},
          {"the lowest uppercase symbol table", "Aabcdefgh>xxx"},
          {"the highest uppercase symbol table", "Zabcdefgh>xxx"},
          {"the lowest lowercase symbol table", "aabcdefgh>xxx"},
          {"the highest lowercase symbol table", "jabcdefgh>xxx"},
          {"the highest base91 coordinate byte", "/{{{{{{{{>xxx"},
          {"exactly 13 bytes", "/abcdefgh>xxx"}
        ] do
      test "recognizes #{label}" do
        assert {"xy_", "!"} = split("xy_!" <> unquote(bytes))
      end
    end

    for {label, bytes} <- [
          {"a code byte below the printable range", "/abcdefgh   x"},
          {"a code byte of DEL", "/abcdefgh\x7Fxxx"},
          {"a cs byte below 32 in the first position", "/abcdefgh>\x1Fxx"},
          {"a cs byte below 32 in the second position", "/abcdefgh>x\x1Fx"},
          {"a type byte below 32", "/abcdefgh>xx\x1F"},
          {"a coordinate byte above base91", "/abcdefg|>xxx"},
          {"a coordinate byte below base91", "/abcdefg >xxx"},
          {"a symbol table before the uppercase range", "@abcdefgh>xxx"},
          {"a symbol table between the uppercase and lowercase ranges", "[abcdefgh>xxx"},
          {"a symbol table after the lowercase range", "kabcdefgh>xxx"},
          {"only 12 bytes", "/abcdefgh>xx"}
        ] do
      test "rejects #{label}" do
        assert {"xy", "_"} = split("xy_!" <> unquote(bytes))
      end
    end
  end

  describe "parse/1 position format by first byte" do
    for first <- ["0", "9"] do
      test "treats a position starting with #{first} as uncompressed" do
        data = ")GATE!" <> unquote(first) <> "000.00N/00000.00E>"
        assert %{position_format: :uncompressed, format: :uncompressed} = Item.parse(data)
      end
    end

    test "parses an uncompressed latitude of 0 degrees" do
      result = Item.parse(")GATE!0000.00N/00000.00E>")

      assert result.latitude == 0.0
      assert result.longitude == 0.0
      assert result.has_position
    end

    test "parses an uncompressed latitude of 90 degrees" do
      assert %{latitude: 90.0, longitude: 180.0, has_position: true} = Item.parse(")GATE!9000.00N/18000.00E>")
    end

    test "treats a full-length position starting with a colon as unknown" do
      assert %{position_format: :unknown, has_position: false} = Item.parse(")GATE!:000.00N/00000.00E>")
    end

    for first <- ["@", "[", "`", "k", " ", "~"] do
      test "treats a position starting with #{inspect(first)} as unknown" do
        data = ")GATE!" <> unquote(first) <> @compressed_bytes
        assert %{position_format: :unknown, has_position: false} = Item.parse(data)
      end
    end

    for first <- ["/", "\\", "A", "B", "Y", "Z", "a", "b", "i", "j"] do
      test "treats a position starting with #{inspect(first)} as compressed" do
        data = ")GATE!" <> unquote(first) <> @compressed_bytes

        assert %{position_format: :compressed, format: :compressed, symbol_table_id: symbol_table_id} =
                 Item.parse(data)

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
               compression_type: "!",
               has_position: true
             } = Item.parse(")GATE!/" <> @compressed_bytes)
    end

    test "treats a compressed position of 12 bytes as unknown" do
      assert %{position_format: :unknown, comment: "!!!!!!!!>!!"} = Item.parse(")GATE!/!!!!!!!!>!!")
    end
  end

  describe "parse/1 position fields" do
    test "reports the format, ambiguity, resolution and course of a compressed position" do
      result = Item.parse(")GATE!/" <> @compressed_bytes)

      assert %{format: :compressed, posambiguity: 0, posresolution: 0.291, course: 360} = result
      assert result.speed == 0.0
    end

    test "keeps a compressed position with only a latitude as an unknown format comment" do
      assert %{position_format: :unknown, comment: "!!!!~~~~>!!!c", latitude: nil, has_position: false} =
               Item.parse(")GATE!/!!!!~~~~>!!!c")
    end

    test "keeps a compressed position with only a longitude as an unknown format comment" do
      assert %{position_format: :unknown, comment: "~~~~!!!!>!!!c", longitude: nil, has_position: false} =
               Item.parse(")GATE!/~~~~!!!!>!!!c")
    end

    test "reports the format, resolution and zero ambiguity of an uncompressed position" do
      assert %{format: :uncompressed, posambiguity: 0, posresolution: 18.52} = Item.parse(")GATE!" <> @uncompressed)
    end

    test "reports the ambiguity of a masked latitude" do
      assert %{posambiguity: 2, posresolution: 1852.0, has_position: true} =
               Item.parse(")GATE!4903.  N/07201.75W>")
    end

    test "reports no position for an uncompressed position with an invalid latitude" do
      assert %{latitude: nil, longitude: nil, has_position: false, position_format: :uncompressed} =
               Item.parse(")GATE!9100.00N/07201.75W>")
    end

    test "merges the decoded cs bytes with the compressed position fields" do
      result = Item.parse(")GATE!/!!!!!!!!>!!1")

      assert result.altitude == 1.0
      assert result.compression_type == "1"
    end

    test "trims the padding from the item name and reports the name under both keys" do
      assert %{item_name: "AB", itemname: "AB", live_killed: "!", alive: 1, data_type: :item} =
               Item.parse(")AB       !" <> @uncompressed)
    end

    test "reports a killed item as alive 0 with its status byte" do
      assert %{live_killed: "_", alive: 0} = Item.parse(")GATE_" <> @uncompressed)
    end
  end

  describe "parse/1 coordinate scan" do
    test "reads southern and eastern hemispheres" do
      item = Item.parse("4903.50S/07201.75E")

      assert_in_delta item.latitude, -49.058333, 0.000001
      assert_in_delta item.longitude, 72.029167, 0.000001
    end

    test "returns only the raw data and data type when there is no coordinate" do
      assert Item.parse("no coordinates") == %{raw_data: "no coordinates", data_type: :item}
    end

    test "returns the raw data with the parsed coordinates when a pair is found" do
      assert %{raw_data: "x4903.50N 07201.75W", data_type: :item, latitude: latitude, longitude: longitude} =
               Item.parse("x4903.50N 07201.75W")

      assert_in_delta latitude, 49.058333, 0.000001
      assert_in_delta longitude, -72.029167, 0.000001
    end

    test "accepts coordinates with a single fraction digit" do
      item = Item.parse("4903.5N 07201.7W")

      assert Map.has_key?(item, :latitude)
      assert item.latitude == nil
      assert item.longitude == nil
    end

    test "rejects a latitude with three degree digits" do
      assert Item.parse("490.50N 07201.75W") == %{raw_data: "490.50N 07201.75W", data_type: :item}
    end

    test "rejects a latitude with no fraction digit" do
      assert Item.parse("4903.N 07201.75W") == %{raw_data: "4903.N 07201.75W", data_type: :item}
    end

    test "rejects a longitude with four degree digits" do
      assert Item.parse("4903.50N 0720.75W") == %{raw_data: "4903.50N 0720.75W", data_type: :item}
    end

    test "rejects a longitude with no fraction digit" do
      assert Item.parse("4903.50N 07201.W") == %{raw_data: "4903.50N 07201.W", data_type: :item}
    end

    test "rejects lowercase hemisphere bytes" do
      assert Item.parse("4903.50n 07201.75w") == %{raw_data: "4903.50n 07201.75w", data_type: :item}
    end

    test "rejects a latitude with an eastern hemisphere byte" do
      assert Item.parse("4903.50E 07201.75W") == %{raw_data: "4903.50E 07201.75W", data_type: :item}
    end

    test "rejects a longitude with a northern hemisphere byte" do
      assert Item.parse("4903.50N 07201.75N") == %{raw_data: "4903.50N 07201.75N", data_type: :item}
    end

    test "uses the last longitude on the line after the latitude" do
      item = Item.parse("4903.50N 07201.75W 07301.50W")

      assert_in_delta item.longitude, -73.025, 0.000001
    end

    test "uses a longitude before a line feed rather than one after it" do
      item = Item.parse("4903.50N 07201.75W\n07301.50W")

      assert_in_delta item.longitude, -72.029167, 0.000001
    end

    test "ignores a longitude that only appears after a line feed" do
      assert Item.parse("4903.50N\n07201.75W") == %{raw_data: "4903.50N\n07201.75W", data_type: :item}
    end

    test "uses the four-digit latitude of a longer digit run" do
      item = Item.parse("12345.67N 07201.75W")

      assert item.latitude == nil
    end

    test "reads a longitude with more than five degree digits from its last five digits" do
      item = Item.parse("4903.50N 107201.75W")

      assert_in_delta item.longitude, -72.029167, 0.000001
    end
  end
end
