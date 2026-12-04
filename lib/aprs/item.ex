defmodule Aprs.Item do
  @moduledoc """
  APRS item parsing.
  """

  import Aprs.Guards

  @doc """
  Parse an APRS item report, data type indicator included.

  The name runs to the `!` (live) or `_` (killed) status byte, and the rest is
  parsed as an uncompressed or compressed position followed by the shared
  comment pipeline. Returns `:item_name`/`:itemname`, `:live_killed`, `:alive`
  and the position fields; a report whose name cannot be delimited comes back
  as `:raw_data` alone.
  """
  @spec parse(String.t()) :: map()
  def parse(<<item_indicator, item_name_and_data::binary>>) when item_indicator in [?%, ?)] do
    case split_item(item_name_and_data) do
      {:ok, item_name, live_killed, position_data} ->
        item_name = String.trim(item_name)

        parsed_position =
          position_data
          |> parse_item_position()
          |> Aprs.PositionComment.parse()

        Map.merge(
          %{
            item_name: item_name,
            itemname: item_name,
            live_killed: live_killed,
            alive: alive_flag(live_killed),
            data_type: :item
          },
          parsed_position
        )

      :error ->
        %{
          item_name: item_name_and_data,
          raw_data: <<item_indicator>> <> item_name_and_data,
          data_type: :item
        }
    end
  end

  def parse(data) do
    case scan_latitude(data) do
      {:ok, latitude, longitude} ->
        %{latitude: parsed_latitude, longitude: parsed_longitude} =
          Aprs.Position.parse_aprs_position(latitude, longitude)

        %{raw_data: data, data_type: :item, latitude: parsed_latitude, longitude: parsed_longitude}

      :error ->
        %{raw_data: data, data_type: :item}
    end
  end

  # `!` is a live item, `_` a killed one.
  @spec alive_flag(String.t()) :: 0 | 1
  defp alive_flag("!"), do: 1
  defp alive_flag(_live_killed), do: 0

  # Greedy separator semantics choose the last longitude on the same line
  # after the first latitude that has any following longitude. The last
  # longitude in a run of digits is the one with five whole digits, so longer
  # runs never need a separate case.
  @spec scan_latitude(binary()) :: {:ok, binary(), binary()} | :error
  defp scan_latitude(<<_byte, rest::binary>> = data) do
    case coordinate_at(data, [4, 5], [?N, ?S]) do
      {:ok, latitude, after_latitude} ->
        coordinates_after_latitude(latitude, last_longitude(after_latitude, nil), rest)

      :error ->
        scan_latitude(rest)
    end
  end

  defp scan_latitude(<<>>), do: :error

  @spec coordinates_after_latitude(binary(), binary() | nil, binary()) ::
          {:ok, binary(), binary()} | :error
  defp coordinates_after_latitude(latitude, longitude, _rest) when is_binary(longitude) do
    {:ok, latitude, longitude}
  end

  defp coordinates_after_latitude(_latitude, nil, rest), do: scan_latitude(rest)

  @spec last_longitude(binary(), binary() | nil) :: binary() | nil
  defp last_longitude(<<?\n, _::binary>>, candidate), do: candidate

  defp last_longitude(<<_byte, rest::binary>> = data, candidate) do
    case coordinate_at(data, [5], [?E, ?W]) do
      {:ok, longitude, _after_longitude} -> last_longitude(rest, longitude)
      :error -> last_longitude(rest, candidate)
    end
  end

  defp last_longitude(<<>>, candidate), do: candidate

  # A coordinate is the whole digits, a period, one or more fraction digits and
  # a hemisphere byte. Returns the coordinate text and the bytes after it.
  @spec coordinate_at(binary(), [pos_integer()], [byte()]) :: {:ok, binary(), binary()} | :error
  defp coordinate_at(data, whole_digit_counts, hemispheres) do
    with {whole_digits, <<?., after_period::binary>>} <- digit_run(data, 0),
         true <- whole_digits in whole_digit_counts,
         {fraction_digits, <<hemisphere, rest::binary>>} when fraction_digits > 0 <- digit_run(after_period, 0),
         true <- hemisphere in hemispheres do
      {:ok, binary_part(data, 0, whole_digits + fraction_digits + 2), rest}
    else
      _ -> :error
    end
  end

  @spec digit_run(binary(), non_neg_integer()) :: {non_neg_integer(), binary()}
  defp digit_run(<<digit, rest::binary>>, count) when is_digit(digit), do: digit_run(rest, count + 1)
  defp digit_run(rest, count), do: {count, rest}

  # The status byte is the `!` or `_` among the first ten bytes whose following
  # bytes rank highest; the earliest wins a tie.
  @spec split_item(String.t()) :: {:ok, String.t(), String.t(), String.t()} | :error
  defp split_item(data), do: pick_status(data, status_indexes(data, 0), nil)

  @spec status_indexes(String.t(), non_neg_integer()) :: [non_neg_integer()]
  defp status_indexes(data, index) when index < 10 and index < byte_size(data) do
    later_indexes = status_indexes(data, index + 1)

    if :binary.at(data, index) in [?!, ?_] do
      [index | later_indexes]
    else
      later_indexes
    end
  end

  defp status_indexes(_data, _index), do: []

  @spec pick_status(String.t(), [non_neg_integer()], {non_neg_integer(), {boolean(), boolean()}} | nil) ::
          {:ok, String.t(), String.t(), String.t()} | :error
  defp pick_status(_data, [], nil), do: :error

  defp pick_status(data, [], {index, _rank}) do
    {:ok, binary_part(data, 0, index), binary_part(data, index, 1), position_after(data, index)}
  end

  defp pick_status(data, [index | later_indexes], best) do
    rank = status_rank(data, index)

    case best do
      {_best_index, best_rank} when best_rank >= rank -> pick_status(data, later_indexes, best)
      _ -> pick_status(data, later_indexes, {index, rank})
    end
  end

  # Item names may not contain `!` or `_`, but a compressed position can, so the
  # split is chosen by what actually follows the candidate status byte. An
  # uncompressed prefix outranks a compressed one, which outranks neither; the
  # two prefixes never match the same bytes.
  @spec status_rank(String.t(), non_neg_integer()) :: {boolean(), boolean()}
  defp status_rank(data, status_index) do
    position = position_after(data, status_index)
    {uncompressed_position_prefix?(position), compressed_position_prefix?(position)}
  end

  @spec position_after(String.t(), non_neg_integer()) :: String.t()
  defp position_after(data, status_index) do
    binary_part(data, status_index + 1, byte_size(data) - status_index - 1)
  end

  @spec uncompressed_position_prefix?(String.t()) :: boolean()
  defp uncompressed_position_prefix?(<<latitude::binary-size(8), _table, longitude::binary-size(9), _::binary>>) do
    Aprs.Position.valid_latitude_format?(latitude) and Aprs.Position.valid_longitude_format?(longitude)
  end

  defp uncompressed_position_prefix?(_position), do: false

  @spec compressed_position_prefix?(String.t()) :: boolean()
  defp compressed_position_prefix?(<<table, coordinates::binary-size(8), code, cs1, cs2, type, _::binary>>)
       when is_compressed_table(table) and code >= 33 and code <= 126 and cs1 >= 32 and cs2 >= 32 and type >= 32 do
    base91_run?(coordinates)
  end

  defp compressed_position_prefix?(_position_data), do: false

  @spec base91_run?(binary()) :: boolean()
  defp base91_run?(<<>>), do: true
  defp base91_run?(<<byte, rest::binary>>) when is_base91(byte), do: base91_run?(rest)
  defp base91_run?(_data), do: false

  @spec parse_item_position(String.t()) :: map()
  defp parse_item_position(<<first_byte, _::binary>> = position_data) when is_digit(first_byte) do
    parse_uncompressed_position(position_data)
  end

  defp parse_item_position(<<first_byte, _::binary>> = position_data)
       when byte_size(position_data) >= 13 and is_compressed_table(first_byte) do
    position_data
    |> parse_compressed_position()
    |> ensure_valid_position(position_data)
  end

  defp parse_item_position(position_data) do
    %{comment: position_data, position_format: :unknown}
  end

  @spec ensure_valid_position(map(), String.t()) :: map()
  defp ensure_valid_position(%{latitude: latitude, longitude: longitude} = result, _position_data)
       when is_number(latitude) and is_number(longitude) do
    result
  end

  defp ensure_valid_position(_result, position_data) do
    %{comment: position_data, position_format: :unknown}
  end

  @spec parse_uncompressed_position(String.t()) :: map()
  defp parse_uncompressed_position(
         <<latitude::binary-size(8), symbol_table_id::binary-size(1), longitude::binary-size(9),
           symbol_code::binary-size(1), comment::binary>>
       ) do
    %{latitude: parsed_latitude, longitude: parsed_longitude, ambiguity: ambiguity} =
      Aprs.Position.parse_aprs_position(latitude, longitude)

    %{
      latitude: parsed_latitude,
      longitude: parsed_longitude,
      symbol_table_id: symbol_table_id,
      symbol_code: symbol_code,
      comment: comment,
      phg: nil,
      position_format: :uncompressed,
      format: :uncompressed,
      posambiguity: ambiguity,
      posresolution: Aprs.UtilityHelpers.position_resolution(ambiguity)
    }
  end

  defp parse_uncompressed_position(position_data) do
    %{comment: position_data, position_format: :unknown}
  end

  @spec parse_compressed_position(String.t()) :: map()
  defp parse_compressed_position(
         <<symbol_table_id::binary-size(1), latitude_compressed::binary-size(4), longitude_compressed::binary-size(4),
           symbol_code::binary-size(1), cs::binary-size(2), compression_type::binary-size(1), comment::binary>>
       ) do
    latitude = decode_coordinate(latitude_compressed, &Aprs.CompressedPositionHelpers.convert_compressed_lat/1)
    longitude = decode_coordinate(longitude_compressed, &Aprs.CompressedPositionHelpers.convert_compressed_lon/1)

    base_data = %{
      latitude: latitude,
      longitude: longitude,
      symbol_table_id: symbol_table_id,
      symbol_code: symbol_code,
      comment: comment,
      position_format: :compressed,
      format: :compressed,
      compression_type: compression_type,
      posambiguity: 0,
      posresolution: Aprs.UtilityHelpers.compressed_position_resolution()
    }

    Map.merge(
      base_data,
      Aprs.CompressedPositionHelpers.convert_compressed_cs(cs, compression_type)
    )
  end

  @spec decode_coordinate(String.t(), (String.t() -> {:ok, float()} | {:error, String.t()})) :: float() | nil
  defp decode_coordinate(value, converter) do
    case converter.(value) do
      {:ok, coordinate} -> coordinate
      {:error, _reason} -> nil
    end
  end
end
