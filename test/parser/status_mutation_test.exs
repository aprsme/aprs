defmodule Aprs.StatusBoundaryTest do
  use ExUnit.Case, async: true

  alias Aprs.Status

  describe "parse/1 input" do
    test "raises on input that is not a binary" do
      assert_raise FunctionClauseError, ~r/Aprs\.Status\.parse\/1/, fn -> Status.parse(Function.identity(:status)) end
    end
  end

  describe "timestamp suffixes" do
    test "z, h and slash each end a timestamp" do
      for suffix <- ["z", "h", "/"] do
        assert %{timestamp: timestamp, status_text: "hello"} = Status.parse("092345" <> suffix <> "hello")
        assert is_integer(timestamp)
      end
    end

    test "other characters after six digits are status text" do
      for suffix <- [".", "0", "y", "Z", "H"] do
        data = "092345" <> suffix <> "hello"
        assert Status.parse(data) == %{data_type: :status, status_text: data}
      end
    end

    test "a non-digit in any of the six timestamp positions is status text" do
      for data <- ["x92345zhi", "0x2345zhi", "09x345zhi", "092x45zhi", "0923x5zhi", "09234xzhi"] do
        assert Status.parse(data) == %{data_type: :status, status_text: data}
      end
    end
  end

  describe "grid locator letters" do
    test "field letters run from A to R in either case" do
      for field <- ["AA", "RR", "aa", "rr", "Ar", "aR"] do
        assert %{grid_locator: grid} = Status.parse(field <> "00/-")
        assert grid == field <> "00"
      end
    end

    test "letters just outside A to R are not a field" do
      for field <- ["SA", "AS", "@A", "A@", "sa", "as", "`a", "a`"] do
        data = field <> "00/-"
        assert Status.parse(data) == %{data_type: :status, status_text: data}
      end
    end

    test "a digit in place of a field letter is not a field" do
      for data <- ["9M00/-", "M900/-", "MM0x/-", "MMx0/-"] do
        assert Status.parse(data) == %{data_type: :status, status_text: data}
      end
    end

    test "subsquare letters run from A to X in either case" do
      for sub <- ["AA", "XX", "aa", "xx", "Ax", "aX"] do
        assert %{grid_locator: grid, symbol_table_id: "/", symbol_code: "-", status_text: "t"} =
                 Status.parse("IO91" <> sub <> "/- t")

        assert grid == "IO91" <> sub
      end
    end

    test "a subsquare with one letter outside A to X is read as a four character locator" do
      for sub <- ["AY", "YA", "A@", "@A", "ay", "ya", "a`", "`a", "A0", "0A"] do
        <<table, code>> = sub

        assert Status.parse("IO91" <> sub <> "/- t") == %{
                 data_type: :status,
                 grid_locator: "IO91",
                 symbol_table_id: <<table>>,
                 symbol_code: <<code>>,
                 status_text: "/- t"
               }
      end
    end

    test "six character locator keeps its symbol and the text after it" do
      assert Status.parse("IO91SX/- text") == %{
               data_type: :status,
               grid_locator: "IO91SX",
               symbol_table_id: "/",
               symbol_code: "-",
               status_text: "text"
             }
    end

    test "a four character locator takes the next two bytes as its symbol" do
      assert Status.parse("IO91S0/- t") == %{
               data_type: :status,
               grid_locator: "IO91",
               symbol_table_id: "S",
               symbol_code: "0",
               status_text: "/- t"
             }
    end
  end

  describe "beam heading and power" do
    test "reads a heading and power of digits" do
      assert Status.parse("Hi^09") == %{data_type: :status, status_text: "Hi", beam_heading: 0, beam_power: 810}
    end

    test "reads the highest letters" do
      assert Status.parse("Hi^ZZ") == %{data_type: :status, status_text: "Hi", beam_heading: 350, beam_power: 17_640}
    end

    test "reads the lowest letters" do
      assert Status.parse("Hi^AA") == %{data_type: :status, status_text: "Hi", beam_heading: 100, beam_power: 2890}
    end

    test "a beam can be the whole status" do
      assert Status.parse("^B7") == %{data_type: :status, status_text: "", beam_heading: 110, beam_power: 490}
    end

    test "reads the ERP codes between 9 and A (APRS spec ch.16 table)" do
      expected = %{":" => 1000, ";" => 1210, "<" => 1440, "=" => 1690, ">" => 1960, "?" => 2250, "@" => 2560}

      for {code, watts} <- expected do
        assert %{beam_power: ^watts} = Status.parse("Hi^B" <> code)
      end
    end

    test "reads the ERP codes from A to K (APRS spec ch.16 table)" do
      assert %{beam_power: 2890} = Status.parse("^BA")
      assert %{beam_power: 7290} = Status.parse("^BK")
    end

    test "reads the other end of the ERP table (APRS spec ch.16 table)" do
      assert %{beam_power: 10} = Status.parse("^B1")
      assert %{beam_power: 810} = Status.parse("^B9")
    end

    test "a status shorter than three bytes has no beam" do
      assert Status.parse("^B") == %{data_type: :status, status_text: "^B"}
      assert Status.parse("B") == %{data_type: :status, status_text: "B"}
    end

    test "characters just outside digits and A to Z are not a beam" do
      for tail <- ["[A", "@A", "/A", ":A", "A[", "A/", "aA", "Aa"] do
        data = "Hi^" <> tail
        assert Status.parse(data) == %{data_type: :status, status_text: data}
      end
    end

    test "needs the caret three bytes from the end" do
      assert Status.parse("Hi^B7x") == %{data_type: :status, status_text: "Hi^B7x"}
      assert Status.parse("HiXB7") == %{data_type: :status, status_text: "HiXB7"}
    end
  end
end
