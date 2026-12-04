defmodule Aprs.KISSHelpersMutationTest do
  use ExUnit.Case, async: true

  alias Aprs.KISSHelpers

  describe "kiss_to_tnc2/1" do
    test "strips the frame header and trailing frame end" do
      assert KISSHelpers.kiss_to_tnc2(<<0xC0, 0x00, "ABC", 0xC0>>) == "ABC"
    end

    test "unescapes an escaped frame end byte" do
      assert KISSHelpers.kiss_to_tnc2(<<0xC0, 0x00, "a", 0xDB, 0xDC, "b", 0xC0>>) == <<"a", 0xC0, "b">>
    end

    test "unescapes an escaped escape byte" do
      assert KISSHelpers.kiss_to_tnc2(<<0xC0, 0x00, "a", 0xDB, 0xDD, "b", 0xC0>>) == <<"a", 0xDB, "b">>
    end

    test "unescapes both escapes in one frame" do
      frame = <<0xC0, 0x00, 0xDB, 0xDC, 0xDB, 0xDD, 0xC0>>

      assert KISSHelpers.kiss_to_tnc2(frame) == <<0xC0, 0xDB>>
    end

    test "decodes an escaped escape byte followed by a literal transpose byte as two bytes" do
      assert KISSHelpers.kiss_to_tnc2(<<0xC0, 0x00, 0xDB, 0xDD, 0xDC, 0xC0>>) == <<0xDB, 0xDC>>
    end

    test "leaves neighboring byte values untouched" do
      payload = <<0xDA, 0xDC, 0xDC, 0xDC, 0xDB, 0xDB, 0xDB, 0xDE, 0xDA, 0xDD, 0xDC, 0xDD>>

      assert KISSHelpers.kiss_to_tnc2(<<0xC0, 0x00>> <> payload <> <<0xC0>>) == payload
    end

    test "accepts a data frame for any TNC port except 12, whose command byte is a frame end" do
      for port <- Enum.to_list(0..11) ++ [13, 14, 15] do
        assert KISSHelpers.kiss_to_tnc2(<<0xC0, port * 16, "abc", 0xC0>>) == "abc"
      end
    end

    test "accepts repeated frame end bytes before the frame" do
      assert KISSHelpers.kiss_to_tnc2(<<0xC0, 0xC0, 0xC0, 0x00, "a", 0xC0>>) == "a"
    end

    test "rejects a frame whose command is not a data frame" do
      for command <- [0x01, 0x02, 0x06, 0xFF, 0x13] do
        assert %{error_code: :packet_invalid} = KISSHelpers.kiss_to_tnc2(<<0xC0, command, "abc", 0xC0>>)
      end
    end

    test "rejects a frame without the data frame header" do
      assert KISSHelpers.kiss_to_tnc2("notkiss") == %{error_code: :packet_invalid, error_message: "Unknown error"}
    end
  end

  describe "tnc2_to_kiss/1" do
    test "wraps a plain payload in a data frame" do
      assert KISSHelpers.tnc2_to_kiss("ABC") == <<0xC0, 0x00, "ABC", 0xC0>>
    end

    test "escapes a frame end byte" do
      assert KISSHelpers.tnc2_to_kiss(<<"a", 0xC0, "b">>) == <<0xC0, 0x00, "a", 0xDB, 0xDC, "b", 0xC0>>
    end

    test "escapes an escape byte" do
      assert KISSHelpers.tnc2_to_kiss(<<"a", 0xDB, "b">>) == <<0xC0, 0x00, "a", 0xDB, 0xDD, "b", 0xC0>>
    end

    test "escapes both special bytes without escaping the inserted escapes again" do
      assert KISSHelpers.tnc2_to_kiss(<<0xC0, 0xDB>>) == <<0xC0, 0x00, 0xDB, 0xDC, 0xDB, 0xDD, 0xC0>>
    end

    test "leaves neighboring byte values untouched" do
      payload = <<0xBF, 0xC1, 0xDA, 0xDC, 0xDD, 0xDE>>

      assert KISSHelpers.tnc2_to_kiss(payload) == <<0xC0, 0x00>> <> payload <> <<0xC0>>
    end

    test "round-trips every byte value" do
      payload = :binary.list_to_bin(Enum.to_list(0..255))

      assert payload |> KISSHelpers.tnc2_to_kiss() |> KISSHelpers.kiss_to_tnc2() == payload
    end
  end
end
