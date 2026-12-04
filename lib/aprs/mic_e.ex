defmodule Aprs.MicE do
  @moduledoc """
  Parses Mic-E encoded APRS packets.
  """

  import Aprs.Guards, only: [is_base91: 1, is_digit: 1]

  # Destination characters P through Z: the standard message digits 0 to 9 and
  # the north, west and +100 degree flags.
  defguardp is_p_to_z(c) when c in [?P, ?Q, ?R, ?S, ?T, ?U, ?V, ?W, ?X, ?Y, ?Z]

  @metres_to_feet 3.280839895

  @typep digit_info ::
           {non_neg_integer(), 0 | 1, 0 | 1, nil | :custom | :standard}

  @typep dest_info :: %{
           lat_degrees: non_neg_integer(),
           lat_minutes: non_neg_integer(),
           lat_hundredths: non_neg_integer(),
           south?: boolean(),
           position_ambiguity: non_neg_integer(),
           west?: boolean(),
           longitude_plus_100?: boolean(),
           message_bits: {0 | 1, 0 | 1, 0 | 1},
           message_type: nil | :custom | :standard | :unknown
         }

  @typep info_field :: %{
           lon_degrees: integer(),
           lon_minutes: non_neg_integer(),
           lon_hundredths: integer(),
           speed: float(),
           course: non_neg_integer(),
           symbol_code: String.t(),
           symbol_table_id: String.t(),
           comment: String.t(),
           altitude: float() | nil,
           dao: Aprs.DAO.t() | nil,
           telemetry: map() | nil
         }

  @doc """
  Parse a Mic-E information field against its destination callsign.

  The destination carries the latitude, the message bits, the longitude offset
  and the hemispheres, so it is required; a `nil` destination gives a map with
  `data_type: :mic_e_error`. The information field supplies the longitude,
  speed, course and symbol, and the comment supplies the altitude, the device
  identifier, a DAO extension and base-91 telemetry.
  """
  @spec parse(binary(), String.t() | nil) :: map()
  def parse(data, destination), do: parse(data, destination, :mic_e)

  @doc """
  Parse a Mic-E information field against its destination callsign, tagging the
  result with `data_type` (`:mic_e` or `:mic_e_old`).

  See `parse/2`.
  """
  @spec parse(binary(), String.t() | nil, :mic_e | :mic_e_old) :: map()
  def parse(_data, nil, _data_type), do: error_result("Destination is nil")

  def parse(data, destination, data_type) do
    with %{} = dest_info <- parse_destination(destination),
         %{} = info_info <- parse_information(data, dest_info.longitude_plus_100?) do
      ambiguity = dest_info.position_ambiguity

      lat =
        dest_info.lat_degrees +
          (dest_info.lat_minutes + dest_info.lat_hundredths / 100) / 60

      lat = if dest_info.south?, do: -lat, else: lat

      {lon_min, lon_hmin} = apply_centering(info_info.lon_minutes, info_info.lon_hundredths, ambiguity)

      lon =
        info_info.lon_degrees + (lon_min + lon_hmin / 100) / 60

      lon = if dest_info.west?, do: -lon, else: lon
      {lat, lon} = Aprs.DAO.apply_precision(lat, lon, info_info.dao, ambiguity)

      result = %{
        latitude: lat,
        longitude: lon,
        has_position: true,
        message_bits: dest_info.message_bits,
        message_type: dest_info.message_type,
        speed: info_info.speed,
        course: info_info.course,
        symbol_code: info_info.symbol_code,
        symbol_table_id: info_info.symbol_table_id,
        comment: info_info.comment,
        altitude: info_info.altitude,
        data_type: data_type,
        format: :mice,
        messaging: 0,
        position_ambiguity: ambiguity,
        posresolution: Aprs.UtilityHelpers.position_resolution(ambiguity)
      }

      optional = [dao: info_info.dao, daodatumbyte: info_info.dao && info_info.dao.datum, telemetry: info_info.telemetry]

      for {key, value} <- optional, value != nil, into: result, do: {key, value}
    else
      _error -> error_result("Failed to parse Mic-E packet")
    end
  end

  @spec error_result(String.t()) :: map()
  defp error_result(message) do
    %{latitude: nil, longitude: nil, has_position: false, error: message, data_type: :mic_e_error}
  end

  # A destination that is not six valid Mic-E characters gives nil.
  @spec parse_destination(binary()) :: dest_info() | nil
  defp parse_destination(<<c1, c2, c3, c4, c5, c6>>) do
    with {d1, ambiguous1, bit1, type1} <- decode_digit(c1),
         {d2, ambiguous2, bit2, type2} <- decode_digit(c2),
         {d3, ambiguous3, bit3, type3} <- decode_digit(c3),
         {d4, ambiguous4, _, _} <- decode_digit(c4),
         {d5, ambiguous5, _, _} <- decode_digit(c5),
         {d6, ambiguous6, _, _} <- decode_digit(c6) do
      lat_minutes = d3 * 10 + d4
      lat_hundredths = d5 * 10 + d6
      ambiguity = ambiguous1 + ambiguous2 + ambiguous3 + ambiguous4 + ambiguous5 + ambiguous6

      {lat_minutes, lat_hundredths} = apply_centering(lat_minutes, lat_hundredths, ambiguity)

      %{
        lat_degrees: d1 * 10 + d2,
        lat_minutes: lat_minutes,
        lat_hundredths: lat_hundredths,
        south?: is_digit(c4) or c4 == ?L,
        position_ambiguity: ambiguity,
        west?: is_p_to_z(c6),
        longitude_plus_100?: is_p_to_z(c5),
        message_bits: {bit1, bit2, bit3},
        message_type: message_type([type1, type2, type3])
      }
    else
      :error -> nil
    end
  end

  defp parse_destination(_destination), do: nil

  # Letters A to K mark custom message bits and P to Z standard ones. A mixture
  # of the two makes the message type unknown (APRS spec, chapter 10).
  @spec message_type([nil | :custom | :standard]) :: nil | :custom | :standard | :unknown
  defp message_type(types) do
    case types |> Enum.reject(&is_nil/1) |> Enum.uniq() do
      [] -> nil
      [type] -> type
      _mixed -> :unknown
    end
  end

  # FAP centering: replace the digits that the ambiguity level blanks out with
  # the middle of the area they leave open. Latitude and longitude share it.
  @spec apply_centering(non_neg_integer(), non_neg_integer(), non_neg_integer()) ::
          {non_neg_integer(), non_neg_integer()}
  defp apply_centering(minutes, hundredths, ambiguity) do
    case ambiguity do
      0 -> {minutes, hundredths}
      1 -> {minutes, div(hundredths, 10) * 10 + 5}
      2 -> {minutes, 50}
      3 -> {div(minutes, 10) * 10 + 5, 0}
      _ -> {30, 0}
    end
  end

  @spec decode_digit(byte()) :: digit_info() | :error
  defp decode_digit(c) when is_digit(c), do: {c - ?0, 0, 0, nil}
  defp decode_digit(c) when c >= ?A and c <= ?J, do: {c - ?A, 0, 1, :custom}
  defp decode_digit(?K), do: {0, 1, 1, :custom}
  defp decode_digit(?L), do: {0, 1, 0, nil}
  defp decode_digit(c) when c >= ?P and c <= ?Y, do: {c - ?P, 0, 1, :standard}
  defp decode_digit(?Z), do: {0, 1, 1, :standard}
  defp decode_digit(_), do: :error

  # An information field shorter than eight bytes gives nil.
  @spec parse_information(binary(), boolean()) :: info_field() | nil
  defp parse_information(data, plus_100?) do
    case data do
      <<lon_deg_c, lon_min_c, lon_hmin_c, sp_c, dc_c, se_c, symbol_code, symbol_table_id, comment::binary>> ->
        comment_info = parse_comment(comment)

        %{
          lon_degrees: decode_lon_deg(lon_deg_c, plus_100?),
          lon_minutes: decode_lon_min(lon_min_c),
          lon_hundredths: lon_hmin_c - 28,
          speed: decode_speed(sp_c, dc_c),
          course: decode_course(dc_c, se_c),
          symbol_code: <<symbol_code>>,
          symbol_table_id: <<symbol_table_id>>,
          comment: comment_info.comment,
          altitude: comment_info.altitude,
          dao: comment_info.dao,
          telemetry: comment_info.telemetry
        }

      _too_short ->
        nil
    end
  end

  @spec decode_lon_deg(byte(), boolean()) :: integer()
  defp decode_lon_deg(lon_deg_c, plus_100?) do
    base = lon_deg_c - 28

    apply_longitude_adjustment(if plus_100?, do: base + 100, else: base)
  end

  # Degrees 180 to 189 stand for 100 to 109 and 190 to 199 for 0 to 9.
  @spec apply_longitude_adjustment(integer()) :: integer()
  defp apply_longitude_adjustment(longitude) when longitude < 180, do: longitude
  defp apply_longitude_adjustment(longitude) when longitude <= 189, do: longitude - 80
  defp apply_longitude_adjustment(longitude) when longitude <= 199, do: longitude - 190
  defp apply_longitude_adjustment(longitude), do: longitude

  @spec decode_lon_min(byte()) :: non_neg_integer()
  defp decode_lon_min(lon_min_c) do
    normalize_minutes(lon_min_c - 28)
  end

  @spec normalize_minutes(integer()) :: integer()
  defp normalize_minutes(m) when m >= 60, do: m - 60
  defp normalize_minutes(m), do: m

  @spec decode_speed(byte(), byte()) :: float()
  defp decode_speed(sp_c, dc_c) do
    sp = sp_c - 28
    dc = dc_c - 28
    speed = div(sp, 10) * 100 + rem(sp, 10) * 10 + div(dc, 10)

    :erlang.float(normalize_speed(speed))
  end

  @spec decode_course(byte(), byte()) :: non_neg_integer()
  defp decode_course(dc_c, se_c) do
    dc = dc_c - 28
    se = se_c - 28
    course = rem(dc, 10) * 100 + se
    normalize_course(course)
  end

  @spec normalize_speed(non_neg_integer()) :: non_neg_integer()
  defp normalize_speed(speed) when speed >= 800, do: speed - 800
  defp normalize_speed(speed), do: speed

  @spec normalize_course(integer()) :: non_neg_integer()
  defp normalize_course(course) when course >= 401 and course <= 760, do: course - 400

  # A course of 0 or 400, and every out-of-range course, gives 0, the Mic-E
  # value for an unknown course.
  defp normalize_course(course) when course >= 1 and course <= 360, do: course
  defp normalize_course(_invalid_course), do: 0

  @new_type_codes [?>, ?]]
  @old_type_codes [?`, ?']

  @spec parse_comment(binary()) :: %{
          altitude: float() | nil,
          comment: String.t(),
          dao: Aprs.DAO.t() | nil,
          telemetry: map() | nil
        }
  defp parse_comment(comment) do
    {device_type, rest} = extract_new_type_code(comment)
    rest = strip_old_type_code(rest)
    {altitude, rest} = extract_mic_e_altitude(rest)
    {telemetry, rest} = Aprs.TelemetryFromComment.extract_telemetry_from_comment(rest)
    {dao, rest} = Aprs.DAO.parse(rest)

    cleaned_comment = prepend_type_code(device_type, clean_trailing_markers(rest))

    %{
      altitude: altitude,
      comment: cleaned_comment,
      dao: dao,
      telemetry: telemetry
    }
  end

  @spec extract_new_type_code(binary()) :: {String.t() | nil, binary()}
  defp extract_new_type_code(<<code, rest::binary>>) when code in @new_type_codes do
    {<<code>>, rest}
  end

  defp extract_new_type_code(<<code, rest::binary>>) when code in @old_type_codes do
    {<<code>>, rest}
  end

  defp extract_new_type_code(comment), do: {nil, comment}

  @spec strip_old_type_code(binary()) :: binary()
  defp strip_old_type_code(<<code, rest::binary>>) when code in @old_type_codes, do: rest
  defp strip_old_type_code(rest), do: rest

  @spec extract_mic_e_altitude(binary()) :: {float() | nil, binary()}
  defp extract_mic_e_altitude(<<a1, a2, a3, ?}, rest::binary>>) when is_base91(a1) and is_base91(a2) and is_base91(a3) do
    altitude_metres = (a1 - 33) * 91 * 91 + (a2 - 33) * 91 + (a3 - 33) - 10_000
    {altitude_metres * @metres_to_feet, rest}
  end

  defp extract_mic_e_altitude(rest), do: {nil, rest}

  # Prepend device type code to cleaned comment
  @spec prepend_type_code(String.t() | nil, String.t()) :: String.t()
  defp prepend_type_code(nil, cleaned), do: String.trim(cleaned)
  defp prepend_type_code(code, cleaned), do: String.trim_trailing(code <> cleaned)

  # FAP only strips "^ --" and " --". The reference parser's `$` also matches in
  # front of a single trailing line feed, so that line feed is dropped first. The
  # comment is trimmed afterwards anyway.
  @spec clean_trailing_markers(String.t()) :: String.t()
  defp clean_trailing_markers(str) do
    str
    |> String.replace_suffix("\n", "")
    |> String.replace_suffix("^ --", "")
    |> String.replace_suffix(" --", "")
  end
end
