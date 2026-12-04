defmodule Aprs.MicEDecodingTest do
  use ExUnit.Case, async: true

  alias Aprs.MicE

  # North latitude 0, east longitude, no longitude offset, no ambiguity.
  @neutral_destination "000P00"

  # Longitude 96 degrees 0.00 minutes, speed 0, course 0, symbol "j/".
  @neutral_info <<124, 28, 28, 28, 28, 28, ?j, ?/>>

  defp info(lon_deg_c, lon_min_c \\ 28, lon_hund_c \\ 28, sp_c \\ 28, dc_c \\ 28, se_c \\ 28) do
    <<lon_deg_c, lon_min_c, lon_hund_c, sp_c, dc_c, se_c, ?j, ?/>>
  end

  defp assert_coordinates(result, latitude, longitude) do
    assert_in_delta result.latitude, latitude, 1.0e-9
    assert_in_delta result.longitude, longitude, 1.0e-9
  end

  describe "parse/2 failures" do
    @failure %{
      latitude: nil,
      longitude: nil,
      has_position: false,
      error: "Failed to parse Mic-E packet",
      data_type: :mic_e_error
    }

    test "reports a nil destination" do
      assert MicE.parse(@neutral_info, nil) == %{
               latitude: nil,
               longitude: nil,
               has_position: false,
               error: "Destination is nil",
               data_type: :mic_e_error
             }
    end

    test "reports a nil destination for an old Mic-E packet" do
      assert MicE.parse(@neutral_info, nil, :mic_e_old).error == "Destination is nil"
    end

    test "rejects destinations that are not six characters long" do
      assert MicE.parse(@neutral_info, "000P0") == @failure
      assert MicE.parse(@neutral_info, "000P000") == @failure
      assert MicE.parse(@neutral_info, "") == @failure
    end

    test "rejects an information field of seven bytes and accepts eight" do
      assert MicE.parse(binary_part(@neutral_info, 0, 7), @neutral_destination) == @failure
      assert MicE.parse(@neutral_info, @neutral_destination).data_type == :mic_e
    end

    test "rejects a destination character that is not a Mic-E digit" do
      for invalid <- [?/, ?:, ?@, ?M, ?N, ?O, ?[, ?a, ?!] do
        destination = <<invalid>> <> "00P00"

        assert MicE.parse(@neutral_info, destination) == @failure
      end
    end

    test "rejects an invalid character in every destination position" do
      for position <- 0..5 do
        destination = @neutral_destination |> String.to_charlist() |> List.replace_at(position, ?M) |> List.to_string()

        assert MicE.parse(@neutral_info, destination) == @failure
      end
    end
  end

  describe "parse/3 result" do
    test "reports a position, the data type and the fixed fields" do
      result = MicE.parse(@neutral_info, @neutral_destination, :mic_e_old)

      assert result.has_position === true
      assert result.data_type == :mic_e_old
      assert result.format == :mice
      assert result.messaging == 0
      assert result.symbol_code == "j"
      assert result.symbol_table_id == "/"
      assert result.comment == ""
      assert result.altitude == nil
    end

    test "defaults the data type to a Mic-E packet" do
      assert MicE.parse(@neutral_info, @neutral_destination).data_type == :mic_e
    end

    test "omits the DAO, datum and telemetry keys when the comment has none" do
      result = MicE.parse(@neutral_info <> "plain", @neutral_destination)

      refute Map.has_key?(result, :dao)
      refute Map.has_key?(result, :daodatumbyte)
      refute Map.has_key?(result, :telemetry)
    end

    test "reports the DAO, datum and telemetry when the comment has them" do
      result = MicE.parse(@neutral_info <> "|ss11|!w52!", @neutral_destination)

      assert result.dao.datum == "W"
      assert result.daodatumbyte == "W"
      assert result.telemetry == %{seq: 7544, vals: [1472], bits: nil}
    end

    test "reports a position resolution that follows the ambiguity" do
      assert MicE.parse(@neutral_info, "000P00").posresolution == 18.52
      assert MicE.parse(@neutral_info, "000P0L").posresolution == 185.2
    end
  end

  describe "destination characters" do
    # {character, digit, message bit, message type, ambiguity}
    @decoded_characters Enum.concat([
                          for(d <- 0..9, do: {?0 + d, d, 0, nil, 0}),
                          for(d <- 0..9, do: {?A + d, d, 1, :custom, 0}),
                          [{?K, 0, 1, :custom, 1}, {?L, 0, 0, nil, 1}],
                          for(d <- 0..9, do: {?P + d, d, 1, :standard, 0}),
                          [{?Z, 0, 1, :standard, 1}]
                        ])

    test "decodes the message bit, type and ambiguity of every valid character in each message position" do
      for {char, _digit, bit, type, ambiguity} <- @decoded_characters, position <- 0..2 do
        destination =
          "000P00"
          |> String.to_charlist()
          |> List.replace_at(position, char)
          |> List.to_string()

        result = MicE.parse(@neutral_info, destination)
        expected_bits = [0, 0, 0] |> List.replace_at(position, bit) |> List.to_tuple()

        assert result.message_bits == expected_bits
        assert result.message_type == type
        assert result.position_ambiguity == ambiguity
      end
    end

    test "decodes the digit of every unambiguous character as the tens of degrees" do
      for {char, digit, _bit, _type, 0} <- @decoded_characters do
        result = MicE.parse(@neutral_info, <<char>> <> "00P00")

        assert_in_delta result.latitude, digit * 10, 1.0e-9
      end
    end

    test "decodes the digit of every unambiguous character as the units of degrees" do
      for {char, digit, _bit, _type, 0} <- @decoded_characters do
        result = MicE.parse(@neutral_info, "0" <> <<char>> <> "0P00")

        assert_in_delta result.latitude, digit, 1.0e-9
      end
    end

    test "decodes the digit of every unambiguous character as the tens of minutes" do
      for {char, digit, _bit, _type, 0} <- @decoded_characters do
        result = MicE.parse(@neutral_info, "00" <> <<char>> <> "P00")

        assert_in_delta result.latitude, digit * 10 / 60, 1.0e-9
      end
    end

    test "decodes the digit of every unambiguous character as the units of minutes" do
      for {char, digit, _bit, _type, 0} <- @decoded_characters do
        result = MicE.parse(@neutral_info, "000" <> <<char>> <> "00")

        assert_in_delta abs(result.latitude), digit / 60, 1.0e-9
      end
    end

    test "decodes the digit of every unambiguous character as the tens of hundredths" do
      for {char, digit, _bit, _type, 0} <- @decoded_characters do
        result = MicE.parse(@neutral_info, "000P" <> <<char>> <> "0")

        assert_in_delta result.latitude, digit * 10 / 100 / 60, 1.0e-9
      end
    end

    test "decodes the digit of every unambiguous character as the units of hundredths" do
      for {char, digit, _bit, _type, 0} <- @decoded_characters do
        result = MicE.parse(@neutral_info, "000P0" <> <<char>>)

        assert_in_delta result.latitude, digit / 100 / 60, 1.0e-9
      end
    end

    test "decodes every ambiguous character as the digit 0" do
      for char <- [?K, ?L, ?Z], position <- 0..4 do
        destination =
          "000P00"
          |> String.to_charlist()
          |> List.replace_at(position, char)
          |> List.to_string()

        assert_in_delta abs(MicE.parse(@neutral_info, destination).latitude), 0.05 / 60, 1.0e-9
      end
    end

    test "takes the message type from the first position that has one" do
      assert MicE.parse(@neutral_info, "A0PP00").message_type == :custom
      assert MicE.parse(@neutral_info, "AP0P00").message_type == :custom
      assert MicE.parse(@neutral_info, "PA0P00").message_type == :standard
      assert MicE.parse(@neutral_info, "P0AP00").message_type == :standard
      assert MicE.parse(@neutral_info, "0APP00").message_type == :custom
      assert MicE.parse(@neutral_info, "0PAP00").message_type == :standard
      assert MicE.parse(@neutral_info, "00AP00").message_type == :custom
      assert MicE.parse(@neutral_info, "00PP00").message_type == :standard
      assert MicE.parse(@neutral_info, "000P00").message_type == nil
    end

    test "reports all three message bits" do
      assert MicE.parse(@neutral_info, "AP0P00").message_bits == {1, 1, 0}
      assert MicE.parse(@neutral_info, "0APP00").message_bits == {0, 1, 1}
      assert MicE.parse(@neutral_info, "A0AP00").message_bits == {1, 0, 1}
      assert MicE.parse(@neutral_info, "KLZP00").message_bits == {1, 0, 1}
    end
  end

  describe "latitude" do
    test "combines degrees, minutes and hundredths of minutes" do
      result = MicE.parse(@neutral_info, "123456")

      assert_in_delta result.latitude, -(12 + 34.56 / 60), 1.0e-9
    end

    test "is south when the fourth character is a digit" do
      for char <- [?0, ?5, ?9] do
        result = MicE.parse(@neutral_info, "452" <> <<char>> <> "67")

        assert_in_delta result.latitude, -(45 + (20 + (char - ?0) + 0.67) / 60), 1.0e-9
      end
    end

    test "is south when the fourth character is L" do
      assert_in_delta MicE.parse(@neutral_info, "452L67").latitude, -(45 + 20.65 / 60), 1.0e-9
    end

    test "is north when the fourth character is P through Z" do
      for char <- Enum.to_list(?P..?Z) do
        assert MicE.parse(@neutral_info, "452" <> <<char>> <> "67").latitude > 0
      end
    end

    test "is north when the fourth character is A through K" do
      for char <- [?A, ?J, ?K] do
        assert MicE.parse(@neutral_info, "452" <> <<char>> <> "67").latitude > 0
      end
    end
  end

  describe "position ambiguity" do
    # Longitude 96 degrees 37.89 minutes. Every destination below is south and
    # east, and each L stands for the digit 0.
    @info_with_minutes <<124, 65, 117, 28, 28, 28, ?j, ?/>>

    for {destination, ambiguity, latitude_degrees, latitude_minutes, longitude_minutes} <- [
          {"452367", 0, 45, 23.67, 37.89},
          {"45236L", 1, 45, 23.65, 37.85},
          {"4523LL", 2, 45, 23.50, 37.50},
          {"452LLL", 3, 45, 25.00, 35.00},
          {"45LLLL", 4, 45, 30.00, 30.00},
          {"4LLLLL", 5, 40, 30.00, 30.00},
          {"LLLLLL", 6, 0, 30.00, 30.00}
        ] do
      test "centers latitude and longitude at ambiguity #{ambiguity}" do
        result = MicE.parse(@info_with_minutes, unquote(destination))

        assert result.position_ambiguity == unquote(ambiguity)

        assert_coordinates(
          result,
          -(unquote(latitude_degrees) + unquote(latitude_minutes) / 60),
          96 + unquote(longitude_minutes) / 60
        )
      end
    end

    test "counts ambiguous characters wherever they appear" do
      result = MicE.parse(@info_with_minutes, "K5Z3L7")

      assert result.position_ambiguity == 3
    end

    test "rounds the longitude hundredths down to tens before centering at ambiguity 1" do
      result = MicE.parse(info(124, 65, 28 + 41), "45236L")

      assert_in_delta result.longitude, 96 + 37.45 / 60, 1.0e-9
    end

    test "rounds the longitude minutes down to tens before centering at ambiguity 3" do
      result = MicE.parse(info(124, 28 + 59, 117), "452LLL")

      assert_in_delta result.longitude, 96 + 55 / 60, 1.0e-9
    end
  end

  describe "longitude" do
    test "is east when the sixth character is a digit, L or A through K" do
      for char <- [?0, ?9, ?L, ?A, ?J, ?K] do
        assert MicE.parse(@neutral_info, "000P0" <> <<char>>).longitude > 0
      end
    end

    test "is west when the sixth character is P through Z" do
      for char <- Enum.to_list(?P..?Z) do
        assert_in_delta MicE.parse(@neutral_info, "000P0" <> <<char>>).longitude, -96, 0.001
      end
    end

    test "adds 100 degrees when the fifth character is P through Z" do
      for char <- Enum.to_list(?P..?Z) do
        result = MicE.parse(info(28 + 5), "000P" <> <<char>> <> "0")

        assert_in_delta result.longitude, 105, 0.001
      end
    end

    test "adds no degrees when the fifth character is a digit, L or A through K" do
      for char <- [?0, ?9, ?L, ?A, ?J, ?K] do
        result = MicE.parse(info(28 + 5), "000P" <> <<char>> <> "0")

        assert_in_delta result.longitude, 5, 0.001
      end
    end

    # {longitude byte, offset destination, degrees}
    for {byte, destination, degrees} <- [
          {28, "000P00", 0},
          {207, "000P00", 179},
          {208, "000P00", 100},
          {217, "000P00", 109},
          {218, "000P00", 0},
          {227, "000P00", 9},
          {228, "000P00", 200},
          {28, "000PP0", 100},
          {107, "000PP0", 179},
          {108, "000PP0", 100},
          {117, "000PP0", 109},
          {118, "000PP0", 0},
          {127, "000PP0", 9},
          {128, "000PP0", 200}
        ] do
      test "decodes longitude byte #{byte} with destination #{destination} as #{degrees} degrees" do
        result = MicE.parse(info(unquote(byte)), unquote(destination))

        assert_in_delta result.longitude, unquote(degrees), 1.0e-9
      end
    end

    test "decodes minutes below 60 as they are" do
      assert_in_delta MicE.parse(info(124, 28 + 59), @neutral_destination).longitude, 96 + 59 / 60, 1.0e-9
      assert_in_delta MicE.parse(info(124, 28 + 1), @neutral_destination).longitude, 96 + 1 / 60, 1.0e-9
    end

    test "wraps minutes of 60 and above back to zero" do
      assert_in_delta MicE.parse(info(124, 28 + 60), @neutral_destination).longitude, 96, 1.0e-9
      assert_in_delta MicE.parse(info(124, 28 + 61), @neutral_destination).longitude, 96 + 1 / 60, 1.0e-9
    end

    test "decodes hundredths of minutes" do
      assert_in_delta MicE.parse(info(124, 28, 28 + 99), @neutral_destination).longitude, 96 + 0.99 / 60, 1.0e-9
    end
  end

  describe "speed" do
    test "combines the hundreds, tens and units of knots" do
      # sp = 47, dc = 36 gives 400 + 70 + 3 knots.
      result = MicE.parse(info(124, 28, 28, 28 + 47, 28 + 36), @neutral_destination)

      assert result.speed === 473.0
    end

    test "keeps a speed of 799 knots" do
      result = MicE.parse(info(124, 28, 28, 28 + 79, 28 + 90), @neutral_destination)

      assert result.speed === 799.0
    end

    test "wraps a speed of 800 knots to zero" do
      result = MicE.parse(info(124, 28, 28, 28 + 80, 28), @neutral_destination)

      assert result.speed === 0.0
    end

    test "wraps a speed of 801 knots to one" do
      result = MicE.parse(info(124, 28, 28, 28 + 80, 28 + 10), @neutral_destination)

      assert result.speed === 1.0
    end

    test "reports a speed of zero as a float" do
      assert MicE.parse(@neutral_info, @neutral_destination).speed === 0.0
    end
  end

  describe "course" do
    defp course(dc_c, se_c), do: MicE.parse(info(124, 28, 28, 28, dc_c, se_c), @neutral_destination).course

    test "combines the hundreds digit and the course byte" do
      assert course(28 + 3, 28 + 21) == 321
    end

    test "keeps a course of 1 and 360" do
      assert course(28, 28 + 1) == 1
      assert course(28 + 3, 28 + 60) == 360
    end

    test "reports a course of 0" do
      assert course(28, 28) === 0
    end

    test "reports 0 for courses from 361 through 399" do
      assert course(28 + 3, 28 + 61) === 0
      assert course(28 + 3, 28 + 99) === 0
    end

    test "subtracts 400 from courses 401 through 760" do
      assert course(28 + 4, 28 + 1) == 1
      assert course(28 + 4, 28 + 99) == 99
      assert course(28 + 7, 28 + 60) == 360
    end

    test "reports 0 for a course of exactly 400" do
      assert course(28 + 4, 28) === 0
    end

    test "reports 0 for courses above 760" do
      assert course(28 + 7, 28 + 61) === 0
      assert course(28 + 9, 28 + 99) === 0
    end

    test "reports 0 for a negative course" do
      assert course(28, 27) === 0
    end
  end

  describe "altitude" do
    test "decodes three base-91 bytes in metres and reports feet" do
      result = MicE.parse(@neutral_info <> "!!!}", @neutral_destination)

      assert_in_delta result.altitude, -10_000 * 3.280839895, 1.0e-6
    end

    test "weights the three bytes by 91 squared, 91 and 1" do
      assert_in_delta MicE.parse(@neutral_info <> "!\"#}", @neutral_destination).altitude, -9907 * 3.280839895, 1.0e-6
      assert_in_delta MicE.parse(@neutral_info <> "\"!!}", @neutral_destination).altitude, -1719 * 3.280839895, 1.0e-6
    end

    test "decodes the highest base-91 bytes" do
      result = MicE.parse(@neutral_info <> "{{{}", @neutral_destination)

      assert_in_delta result.altitude, 743_570 * 3.280839895, 1.0e-6
    end

    test "removes the altitude from the comment" do
      assert MicE.parse(@neutral_info <> "!!!}rest", @neutral_destination).comment == "rest"
    end

    test "ignores bytes just outside the base-91 range in each position" do
      for invalid <- [32, 124], pattern <- [<<invalid, ?!, ?!>>, <<?!, invalid, ?!>>, <<?!, ?!, invalid>>] do
        result = MicE.parse(@neutral_info <> pattern <> "}x", @neutral_destination)

        assert result.altitude == nil
      end
    end

    test "keeps the comment when the bytes before the brace are not an altitude" do
      assert MicE.parse(@neutral_info <> "!!|}x", @neutral_destination).comment == "!!|}x"
    end

    test "needs the closing brace" do
      assert MicE.parse(@neutral_info <> "!!!]x", @neutral_destination).altitude == nil
    end
  end

  describe "comment type codes" do
    defp comment(text), do: MicE.parse(@neutral_info <> text, @neutral_destination).comment

    test "keeps a leading device code and strips a second old-style code" do
      assert comment("''abc") == "'abc"
      assert comment("``abc") == "`abc"
      assert comment("`'abc") == "`abc"
      assert comment("'`abc") == "'abc"
      assert comment(">`abc") == ">abc"
      assert comment("]`abc") == "]abc"
    end

    test "keeps a single leading device code" do
      assert comment("'abc") == "'abc"
      assert comment("`abc") == "`abc"
      assert comment(">abc") == ">abc"
      assert comment("]abc") == "]abc"
    end

    test "does not treat neighboring bytes as device codes" do
      for byte <- [?&, ?(, ?_, ?a, ?=, ??, ?\\, ?^] do
        text = <<byte, byte, ?x>>

        assert comment(text) == text
        assert comment(<<byte, ?`, ?x>>) == <<byte, ?`, ?x>>
      end
    end

    test "strips a code only at the start of the comment" do
      assert comment("abc`def") == "abc`def"
    end
  end

  describe "trailing markers" do
    test "strips a marker that makes up the whole comment" do
      assert comment(" --") == ""
      assert comment("^ --") == ""
    end

    test "strips a marker in front of a line feed that makes up the rest of the comment" do
      assert comment(" --\n") == ""
      assert comment("^ --\n") == ""
    end

    test "keeps a comment shorter than the marker" do
      assert comment("-") == "-"
      assert comment("--") == "--"
    end

    test "trims a line feed that ends the comment" do
      assert comment("\n") == ""
      assert comment("a\n") == "a"
    end

    test "strips both markers when they follow each other" do
      assert comment("x --^ --") == "x"
      assert comment("x --^ --\n") == "x"
    end

    test "strips the caret marker without a leading caret in the comment" do
      assert comment("x^ --") == "x"
    end

    test "keeps a marker that is followed by more text on the next line" do
      assert comment("x --\ny") == "x --\ny"
    end

    test "keeps a device code in front of a stripped marker" do
      assert comment(">x --") == ">x"
    end
  end
end
