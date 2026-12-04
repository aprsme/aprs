defmodule Aprs.PHGTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Aprs.PHG

  describe "parse/1" do
    test "parses valid PHG string" do
      result = PHG.parse("PHG2360")
      assert result.phg == "2360"
      assert result.data_type == :phg_data
    end

    test "parses valid DFS string" do
      result = PHG.parse("DFS2360")
      assert result.dfs == "2360"
      assert result.data_type == :df_report
    end

    test "returns error for invalid format" do
      result = PHG.parse("invalid")
      assert result.error == "Invalid PHG/DFS format"
      assert result.data_type == :phg_data
    end

    property "handles any string input without crashing" do
      check all s <- StreamData.string(:ascii, min_length: 1, max_length: 30) do
        result = PHG.parse(s)
        assert is_map(result)
        assert result.data_type in [:phg_data, :df_report]
      end
    end

    test "accepts height codes above 9 (APRS spec ch.7: ':' is 10240 feet)" do
      assert PHG.parse("PHG5:32") == %{phg: "5:32", data_type: :phg_data, raw_data: "PHG5:32"}
      assert PHG.parse("#PHG5:32/hello") == %{phg: "5:32", data_type: :phg_data, raw_data: "PHG5:32"}
      assert PHG.parse("DFS2;60") == %{dfs: "2;60", data_type: :df_report, raw_data: "DFS2;60"}
    end

    test "returns the PHG digits and the canonical raw string, dropping a leading # and trailing text" do
      assert PHG.parse("#PHG5132/comment") == %{phg: "5132", data_type: :phg_data, raw_data: "PHG5132"}
    end

    test "returns the DFS digits and the canonical raw string, dropping a leading # and trailing text" do
      assert PHG.parse("#DFS2360/comment") == %{dfs: "2360", data_type: :df_report, raw_data: "DFS2360"}
    end

    for {prefix, key, data_type} <- [{"PHG", :phg, :phg_data}, {"DFS", :dfs, :df_report}],
        position <- 0..3 do
      test "#{prefix} accepts 0 and 9 as digit #{position + 1}" do
        prefix = unquote(prefix)

        for digit <- ["0", "9"] do
          digits = String.duplicate("5", unquote(position)) <> digit <> String.duplicate("5", 3 - unquote(position))

          assert PHG.parse(prefix <> digits) == %{
                   unquote(key) => digits,
                   :data_type => unquote(data_type),
                   :raw_data => prefix <> digits
                 }
        end
      end

      test "#{prefix} rejects out-of-range bytes as digit #{position + 1}" do
        prefix = unquote(prefix)
        # The height code may be any ASCII character from 0 up (APRS spec ch.7).
        rejected = if unquote(position) == 1, do: ["/", <<127>>], else: ["/", ":"]

        for byte <- rejected do
          data =
            prefix <> String.duplicate("5", unquote(position)) <> byte <> String.duplicate("5", 3 - unquote(position))

          assert PHG.parse(data) == %{data_type: :phg_data, raw_data: data, error: "Invalid PHG/DFS format"}
        end
      end
    end

    test "returns error map for non-binary input" do
      result = PHG.parse(nil)
      assert result == %{data_type: :phg_data, error: "Invalid PHG data"}

      result = PHG.parse(123)
      assert result == %{data_type: :phg_data, error: "Invalid PHG data"}
    end
  end
end
