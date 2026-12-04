defmodule Aprs.Status do
  @moduledoc """
  APRS status parsing.
  """

  import Aprs.Guards

  alias Aprs.UtilityHelpers

  # Maidenhead field letters are A..R; subsquare letters are A..X.
  defguardp is_grid_field(b) when (b >= ?A and b <= ?R) or (b >= ?a and b <= ?r)
  defguardp is_grid_subsquare(b) when (b >= ?A and b <= ?X) or (b >= ?a and b <= ?x)
  defguardp is_base36(b) when is_digit(b) or (b >= ?A and b <= ?Z)
  # The ERP code continues past 9 through `:` to `@`, then A to Z.
  defguardp is_erp_code(b) when b >= ?0 and b <= ?Z

  @doc """
  Parse an APRS status report, with or without its `>` data type indicator.

  A leading `DDHHMM` timestamp, a four- or six-character Maidenhead locator
  with its symbol, and a trailing `^` beam heading and ERP are each decoded
  when present, and are absent from the returned map when they are not. What
  is left is `:status_text`.
  """
  @spec parse(String.t()) :: map()
  def parse(<<">", status::binary>>), do: parse_status(status)
  def parse(data) when is_binary(data), do: parse_status(data)

  @spec parse_status(binary()) :: map()
  defp parse_status(data) do
    {timestamp, data} = extract_timestamp(data)
    {grid_locator, symbol_table_id, symbol_code, data} = extract_grid_locator(data)
    {beam_heading, beam_power, status_text} = extract_beam(data)

    Map.reject(
      %{
        data_type: :status,
        status_text: String.trim(status_text),
        timestamp: timestamp,
        grid_locator: grid_locator,
        symbol_table_id: symbol_table_id,
        symbol_code: symbol_code,
        beam_heading: beam_heading,
        beam_power: beam_power
      },
      fn {_key, value} -> is_nil(value) end
    )
  end

  # parse_timestamp/1 accepts only six digits plus a z, h or / suffix.
  @spec extract_timestamp(binary()) :: {integer() | nil, binary()}
  defp extract_timestamp(<<candidate::binary-size(7), rest::binary>> = data) do
    case UtilityHelpers.parse_timestamp(candidate) do
      nil -> {nil, data}
      timestamp -> {timestamp, rest}
    end
  end

  defp extract_timestamp(data), do: {nil, data}

  @spec extract_grid_locator(binary()) ::
          {String.t() | nil, String.t() | nil, String.t() | nil, binary()}
  defp extract_grid_locator(<<a, b, d1, d2, rest::binary>> = data)
       when is_grid_field(a) and is_grid_field(b) and is_digit(d1) and is_digit(d2) do
    extend_grid_locator(<<a, b, d1, d2>>, rest, data)
  end

  defp extract_grid_locator(data), do: {nil, nil, nil, data}

  @spec extend_grid_locator(String.t(), binary(), binary()) ::
          {String.t() | nil, String.t() | nil, String.t() | nil, binary()}
  defp extend_grid_locator(grid, <<e, f, table, code, rest::binary>>, _data)
       when is_grid_subsquare(e) and is_grid_subsquare(f) do
    {grid <> <<e, f>>, <<table>>, <<code>>, rest}
  end

  defp extend_grid_locator(grid, <<table, code, rest::binary>>, _data) do
    {grid, <<table>>, <<code>>, rest}
  end

  defp extend_grid_locator(_grid, _rest, data), do: {nil, nil, nil, data}

  @spec extract_beam(binary()) :: {non_neg_integer() | nil, non_neg_integer() | nil, binary()}
  defp extract_beam(data) do
    # A negative size never matches, so a status shorter than three bytes has no beam.
    status_size = byte_size(data) - 3

    case data do
      <<status_text::binary-size(^status_size), ?^, heading, power>>
      when is_base36(heading) and is_erp_code(power) ->
        erp_index = power - ?0
        {base36_index(heading) * 10, erp_index * erp_index * 10, status_text}

      _ ->
        {nil, nil, data}
    end
  end

  @spec base36_index(byte()) :: non_neg_integer()
  defp base36_index(char) when is_digit(char), do: char - ?0
  defp base36_index(char), do: char - ?A + 10
end
