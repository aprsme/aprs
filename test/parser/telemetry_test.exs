defmodule Aprs.TelemetryTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Aprs.Telemetry

  describe "parse/1" do
    test "returns a map with :data_type for valid input" do
      result = Telemetry.parse("T#123,456,789,012,345,678,10101010")

      assert is_map(result)
      assert Map.has_key?(result, :data_type)
    end

    property "always returns a map with :data_type for any string" do
      check all s <- StreamData.string(:ascii, min_length: 1, max_length: 30) do
        result = Telemetry.parse(s)

        assert is_map(result)
        assert Map.has_key?(result, :data_type)
      end
    end

    test "parses five analog values and an optional digital value" do
      result = Telemetry.parse("T#123,1,2,3,4,5,10101010")

      assert result == %{
               data_type: :telemetry,
               mbits: "10101010",
               raw_data: "123,1,2,3,4,5,10101010",
               telemetry: %{
                 seq: "123",
                 vals: [1.0, 2.0, 3.0, 4.0, 5.0],
                 bits: "10101010"
               }
             }
    end

    test "ignores fields after the digital value" do
      result = Telemetry.parse("T#123,1,2,3,4,5,10101010,extra,more")

      assert result.telemetry == %{seq: "123", vals: [1.0, 2.0, 3.0, 4.0, 5.0], bits: "10101010"}
      assert result.mbits == "10101010"
    end

    test "ignores fields after a sixth value that is not digital" do
      result = Telemetry.parse("T#123,1,2,3,4,5,6,7")

      assert result.telemetry == %{seq: "123", vals: [1.0, 2.0, 3.0, 4.0, 5.0], bits: nil}
      refute Map.has_key?(result, :mbits)
    end

    test "treats a digital value of seven or nine binary digits as no digital value" do
      for bits <- ["1010101", "101010101"] do
        result = Telemetry.parse("T#123,1,2,3,4,5," <> bits)

        assert result.telemetry == %{seq: "123", vals: [1.0, 2.0, 3.0, 4.0, 5.0], bits: nil}
        refute Map.has_key?(result, :mbits)
      end
    end

    test "parses one to five analog values without padding missing channels" do
      result = Telemetry.parse("T#123,1,2,3")

      assert result == %{
               data_type: :telemetry,
               raw_data: "123,1,2,3",
               telemetry: %{seq: "123", vals: [1.0, 2.0, 3.0], bits: nil}
             }

      refute Map.has_key?(result, :mbits)

      with_bits = Telemetry.parse("T#124,9,11110000")

      assert with_bits.telemetry == %{
               seq: "124",
               vals: [9.0],
               bits: "11110000"
             }

      assert with_bits.mbits == "11110000"
    end

    test "parses five analog values when the digital value is absent" do
      result = Telemetry.parse("T#123,1,2,3,4,5")

      assert result.telemetry == %{
               seq: "123",
               vals: [1.0, 2.0, 3.0, 4.0, 5.0],
               bits: nil
             }

      refute Map.has_key?(result, :mbits)
    end

    test "splits the Mic-E telemetry marker from the first value (APRS spec ch.13 example)" do
      result = Telemetry.parse("T#MIC199,000,255,073,123,01101001")

      assert result.telemetry == %{
               seq: "MIC",
               vals: [199.0, 0.0, 255.0, 73.0, 123.0],
               bits: "01101001"
             }

      assert result.mbits == "01101001"
    end

    test "keeps a bare Mic-E marker as the sequence" do
      assert Telemetry.parse("T#MIC,1,2,3,4,5").telemetry == %{seq: "MIC", vals: [1.0, 2.0, 3.0, 4.0, 5.0], bits: nil}
    end

    test "reads a comment glued to the digital bits" do
      assert Telemetry.parse("T#005,1,2,3,4,5,01101001Comment").telemetry.bits == "01101001"
      assert Telemetry.parse("T#005,1,2,3,4,5,01101001Comment").comment == "Comment"
    end

    test "reads a comment separated from the digital bits by a space" do
      result = Telemetry.parse("T#005,1,2,3,4,5,01101001 Battery low")

      assert result.telemetry.bits == "01101001"
      assert result.comment == "Battery low"
    end

    test "reads a comment after a comma, including commas inside it" do
      result = Telemetry.parse("T#005,1,2,3,4,5,01101001,Battery low, replace soon")

      assert result.telemetry.bits == "01101001"
      assert result.comment == "Battery low, replace soon"
    end

    test "has no comment key when nothing follows the bits" do
      refute Map.has_key?(Telemetry.parse("T#005,1,2,3,4,5,01101001"), :comment)
    end

    test "uses nil for unparseable analog values" do
      result = Telemetry.parse("T#001,abc,0.0,12.5")

      assert result.telemetry.vals == [nil, 0.0, 12.5]
    end

    test "keeps sequence-only telemetry as raw data" do
      assert Telemetry.parse("T#123") == %{raw_data: "123", data_type: :telemetry}
    end

    test "parses #-prefixed telemetry when the T is already stripped" do
      result = Telemetry.parse("#123,1,2,3,4,5,10101010")

      assert result.data_type == :telemetry
      assert result.telemetry.seq == "123"
    end

    test "delegates colon-prefixed telemetry definitions" do
      assert Telemetry.parse(":PARM.A,B,C,D,E") == %{
               data_type: :telemetry_parameters,
               parameter_names: ["A", "B", "C", "D", "E"],
               raw_data: "A,B,C,D,E"
             }

      assert Telemetry.parse(":UNIT.V,A,degC").units == ["V", "A", "degC"]
      assert Telemetry.parse(":BITS.101010,foo,bar").project_names == ["foo,bar"]
    end

    test "parses empty :BITS. definition" do
      assert Telemetry.parse(":BITS.") == %{
               data_type: :telemetry_bits,
               bits_sense: [],
               project_names: [],
               raw_data: ""
             }
    end

    test "parses unknown data as raw telemetry" do
      assert Telemetry.parse("random data") == %{
               data_type: :telemetry,
               raw_data: "random data"
             }
    end
  end

  describe "parse_definition/1" do
    test "accepts definitions with or without a leading colon" do
      expected = %{
        data_type: :telemetry_parameters,
        parameter_names: ["Battery", "Temp", "Light"],
        raw_data: "Battery,Temp,Light"
      }

      assert Telemetry.parse_definition("PARM.Battery,Temp,Light") == expected
      assert Telemetry.parse_definition(":PARM.Battery,Temp,Light") == expected
    end

    test "discards a trailing partial equation" do
      assert Telemetry.parse_definition("EQNS.0,1,2,0,1") == %{
               data_type: :telemetry_equations,
               equations: [%{a: 0.0, b: 1.0, c: 2.0}],
               raw_data: "0,1,2,0,1"
             }
    end

    test "keeps empty parameter names so later channels stay in position" do
      assert Telemetry.parse_definition("PARM.Battery,Btemp,,Pres") == %{
               data_type: :telemetry_parameters,
               parameter_names: ["Battery", "Btemp", "", "Pres"],
               raw_data: "Battery,Btemp,,Pres"
             }
    end

    test "drops empty trailing parameter names" do
      assert Telemetry.parse_definition("PARM.Battery,,Temp,").parameter_names == ["Battery", "", "Temp"]
    end

    test "keeps empty unit labels so later channels stay in position" do
      assert Telemetry.parse_definition("UNIT.Volts,,Deg.F,") == %{
               data_type: :telemetry_units,
               units: ["Volts", "", "Deg.F"],
               raw_data: "Volts,,Deg.F,"
             }
    end

    test "keeps empty equation coefficients as nil so later channels stay in position" do
      assert Telemetry.parse_definition("EQNS.0,5.2,0,,,,3,4.39,49") == %{
               data_type: :telemetry_equations,
               equations: [
                 %{a: 0.0, b: 5.2, c: 0.0},
                 %{a: nil, b: nil, c: nil},
                 %{a: 3.0, b: 4.39, c: 49.0}
               ],
               raw_data: "0,5.2,0,,,,3,4.39,49"
             }
    end

    test "reads a coefficient written without a leading zero (APRS spec ch.13 example)" do
      assert [%{b: 0.53}] = Telemetry.parse_definition("EQNS.0,.53,-32").equations
      assert [%{b: -0.5}] = Telemetry.parse_definition("EQNS.0,-.5,1").equations
    end

    test "keeps commas inside the project title" do
      assert Telemetry.parse_definition("BITS.10110000,Big Balloon, Part 2") == %{
               data_type: :telemetry_bits,
               bits_sense: ~c"10110000",
               project_names: ["Big Balloon, Part 2"],
               raw_data: "10110000,Big Balloon, Part 2"
             }
    end

    test "has no project title when the field is empty" do
      assert Telemetry.parse_definition("BITS.11111111,").project_names == []
      assert Telemetry.parse_definition("BITS.11111111").project_names == []
    end

    test "returns nil for an unknown definition" do
      assert Telemetry.parse_definition("UNKNOWN.value") == nil
    end
  end
end
