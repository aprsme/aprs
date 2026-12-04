defmodule Aprs.DeviceParserTest do
  use ExUnit.Case, async: true

  alias Aprs.DeviceParser

  describe "extract_device_identifier/1 for packet maps" do
    test "returns the first six destination characters for non-Mic-E packets" do
      assert DeviceParser.extract_device_identifier(%{destination: "APRSWX-12"}) == "APRSWX"
      assert DeviceParser.extract_device_identifier(%{destination: "SHORT"}) == "SHORT"
    end

    test "drops the destination SSID from a short destination" do
      assert DeviceParser.extract_device_identifier(%{destination: "APRS-1"}) == "APRS"
      assert DeviceParser.extract_device_identifier(%{destination: "APK004-1"}) == "APK004"
      assert DeviceParser.extract_device_identifier("N0CALL>APRS-3,WIDE1-1:>x") == "APRS"
    end

    test "identifies Kenwood handhelds from the Mic-E comment" do
      assert mic_e_device(:mic_e, ">status^") == "APK004"
      assert mic_e_device(:mic_e_old, ">status=") == "APK003"
      assert mic_e_device(:mic_e, ">status") == "APK002"
    end

    test "identifies Kenwood mobile radios from the Mic-E comment" do
      assert mic_e_device(:mic_e, "]status=") == "APK102"
      assert mic_e_device(:mic_e_old, "]status") == "APK101"
    end

    test "matches a specific suffix before the prefix-only device" do
      assert mic_e_device(:mic_e, ">status^") == "APK004"
      assert mic_e_device(:mic_e, "]status=") == "APK102"
      assert mic_e_device(:mic_e, ">status_#") == "APY008"
    end

    test "identifies Yaesu radios from a backtick DTI and comment suffix" do
      assert mic_e_device(:mic_e, "status_\"") == "APY350"
      assert mic_e_device(:mic_e, "status_#") == "APY008"
      assert mic_e_device(:mic_e, "status_$") == "APY01D"
      assert mic_e_device(:mic_e, "status_%") == "APY400"
      assert mic_e_device(:mic_e, "status_(") == "APY02D"
    end

    test "does not apply backtick-DTI Yaesu identifiers to apostrophe packets" do
      assert mic_e_device(:mic_e_old, "status_%") == nil
    end

    test "accepts a flattened Mic-E comment" do
      packet = %{data_type: :mic_e, destination: "T7SYWU", comment: ">status^"}

      assert DeviceParser.extract_device_identifier(packet) == "APK004"
    end

    test "does not fabricate a TOCALL from the encoded Mic-E destination" do
      assert mic_e_device(:mic_e, "unidentified") == nil

      assert DeviceParser.extract_device_identifier(%{
               data_type: :mic_e_old,
               destination: "T5TYR4"
             }) == nil
    end

    test "returns nil for unsupported values" do
      assert DeviceParser.extract_device_identifier(nil) == nil
      assert DeviceParser.extract_device_identifier(123) == nil
      assert DeviceParser.extract_device_identifier(%{}) == nil
      assert DeviceParser.extract_device_identifier(%{destination: 123}) == nil
    end

    test "identifies a comment that is exactly a Yaesu suffix" do
      assert mic_e_device(:mic_e, "_\"") == "APY350"
    end

    test "returns nil for a comment shorter than every device suffix" do
      assert mic_e_device(:mic_e, "_") == nil
    end

    test "identifies a mobile radio whose comment ends in a handheld suffix" do
      assert mic_e_device(:mic_e, "]status^") == "APK101"
      assert mic_e_device(:mic_e_old, "]status^") == "APK101"
    end

    test "returns nil when a Kenwood suffix appears without a Kenwood prefix" do
      assert mic_e_device(:mic_e, "status^") == nil
      assert mic_e_device(:mic_e, "status=") == nil
      assert mic_e_device(:mic_e_old, "status=") == nil
    end

    test "uses the destination for a non-Mic-E packet that carries a comment" do
      packet = %{data_type: :position, destination: "APDR15-1", data_extended: %{comment: ">status"}}
      assert DeviceParser.extract_device_identifier(packet) == "APDR15"
    end

    test "uses the destination for a non-Mic-E packet with a top-level comment" do
      packet = %{data_type: :position, destination: "APDR15-1", comment: ">status"}
      assert DeviceParser.extract_device_identifier(packet) == "APDR15"
    end

    test "uses the destination for a packet type with no comment" do
      assert DeviceParser.extract_device_identifier(%{data_type: :position, destination: "APDR15-1"}) == "APDR15"
    end

    test "identifies an old Mic-E radio from a top-level comment" do
      packet = %{data_type: :mic_e_old, destination: "T7SYWU", comment: ">status"}
      assert DeviceParser.extract_device_identifier(packet) == "APK002"
    end

    test "returns nil for a Mic-E packet without a comment" do
      assert DeviceParser.extract_device_identifier(%{data_type: :mic_e, destination: "T7SYWU"}) == nil
      assert DeviceParser.extract_device_identifier(%{data_type: :mic_e_old, destination: "T7SYWU"}) == nil
    end

    test "returns nil for a Mic-E packet whose comment is not a string" do
      packet = %{data_type: :mic_e, destination: "T7SYWU", data_extended: %{comment: nil}}
      assert DeviceParser.extract_device_identifier(packet) == nil
    end

    test "keeps a destination of exactly six characters" do
      assert DeviceParser.extract_device_identifier(%{destination: "APDR15"}) == "APDR15"
    end
  end

  describe "extract_device_identifier/1 for raw packets" do
    test "extracts a destination when the header includes a path" do
      assert DeviceParser.extract_device_identifier("CALLSIGN>APRSWX,WIDE1-1:payload") == "APRSWX"
    end

    test "extracts a destination when the header has no path" do
      assert DeviceParser.extract_device_identifier("CALLSIGN>APRSWX:payload") == "APRSWX"
    end

    test "limits a raw destination to six characters without Mic-E decoding" do
      assert DeviceParser.extract_device_identifier("CALLSIGN>T5TYR4:payload") == "T5TYR4"
    end

    test "returns nil for a malformed raw packet" do
      assert DeviceParser.extract_device_identifier("INVALID_PACKET_FORMAT") == nil
    end
  end

  describe "extract_device_identifier/1 for raw packet destinations" do
    test "takes a short destination that ends at the first path comma" do
      assert DeviceParser.extract_device_identifier("N0CALL>APZ,WIDE1-1:>status") == "APZ"
    end

    test "takes a short destination that ends at the information field" do
      assert DeviceParser.extract_device_identifier("N0CALL>APZ:>status") == "APZ"
    end

    test "truncates a long destination to six characters" do
      assert DeviceParser.extract_device_identifier("N0CALL>APDR15-1,WIDE1-1:>status") == "APDR15"
    end
  end

  defp mic_e_device(data_type, comment) do
    DeviceParser.extract_device_identifier(%{
      data_type: data_type,
      destination: "T7SYWU",
      data_extended: %{comment: comment}
    })
  end
end
