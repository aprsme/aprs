defmodule Aprs.Telemetry do
  @moduledoc """
  APRS telemetry parsing.
  """

  alias Aprs.TelemetryHelpers

  @doc """
  Parses APRS telemetry data or a colon-prefixed telemetry definition.
  """
  @spec parse(String.t()) :: map()
  def parse("T#" <> rest), do: parse_telemetry_data(rest)
  def parse("#" <> rest), do: parse_telemetry_data(rest)
  def parse(<<":PARM.", rest::binary>>), do: parse_definition("PARM." <> rest)
  def parse(<<":UNIT.", rest::binary>>), do: parse_definition("UNIT." <> rest)
  def parse(<<":EQNS.", rest::binary>>), do: parse_definition("EQNS." <> rest)
  def parse(<<":BITS.", rest::binary>>), do: parse_definition("BITS." <> rest)
  def parse(data), do: %{raw_data: data, data_type: :telemetry}

  @doc """
  Parses a PARM, UNIT, EQNS, or BITS telemetry definition.

  A leading colon is optional. EQNS definitions discard coefficients in a
  trailing group that contains fewer than three coefficients.
  """
  @spec parse_definition(String.t()) :: map() | nil
  def parse_definition(":PARM." <> rest), do: parse_definition("PARM." <> rest)
  def parse_definition(":UNIT." <> rest), do: parse_definition("UNIT." <> rest)
  def parse_definition(":EQNS." <> rest), do: parse_definition("EQNS." <> rest)
  def parse_definition(":BITS." <> rest), do: parse_definition("BITS." <> rest)

  def parse_definition("PARM." <> rest) do
    %{
      data_type: :telemetry_parameters,
      parameter_names: split_positional(rest),
      raw_data: rest
    }
  end

  def parse_definition("UNIT." <> rest) do
    %{
      data_type: :telemetry_units,
      units: split_positional(rest),
      raw_data: rest
    }
  end

  def parse_definition("EQNS." <> rest) do
    # A trailing group of fewer than three coefficients matches no pattern, so
    # the comprehension drops it.
    coefficient_groups = rest |> split_positional() |> Enum.chunk_every(3)

    equations =
      for [a, b, c] <- coefficient_groups do
        %{a: parse_coefficient(a), b: parse_coefficient(b), c: parse_coefficient(c)}
      end

    %{
      data_type: :telemetry_equations,
      equations: equations,
      raw_data: rest
    }
  end

  def parse_definition("BITS." <> rest) do
    case String.split(rest, ",", parts: 2) do
      [bits_sense, ""] -> parse_bits_data(bits_sense, [], rest)
      [bits_sense, title] -> parse_bits_data(bits_sense, [title], rest)
      [bits_sense] -> parse_bits_data(bits_sense, [], rest)
    end
  end

  def parse_definition(_definition), do: nil

  # The project title is free text that may itself contain commas.
  @spec parse_bits_data(String.t(), [String.t()], String.t()) :: map()
  defp parse_bits_data(bits_sense, project_names, rest) do
    %{
      data_type: :telemetry_bits,
      bits_sense: String.to_charlist(bits_sense),
      project_names: project_names,
      raw_data: rest
    }
  end

  # PARM, UNIT and EQNS fields are positional (A1 to A5, then B1 to B8), so an
  # empty field keeps its place. Empty fields at the end carry no channel.
  @spec split_positional(String.t()) :: [String.t()]
  defp split_positional(fields) do
    fields |> String.split(",") |> Enum.reverse() |> Enum.drop_while(&(&1 == "")) |> Enum.reverse()
  end

  # An empty coefficient means the channel has no equation term.
  @spec parse_coefficient(String.t()) :: float() | String.t() | nil
  defp parse_coefficient(""), do: nil
  defp parse_coefficient(coefficient), do: TelemetryHelpers.parse_coefficient(coefficient)

  @spec parse_telemetry_data(String.t()) :: map()
  defp parse_telemetry_data(rest) do
    case String.split(rest, ",") do
      [_sequence] ->
        %{raw_data: rest, data_type: :telemetry}

      [first | fields] ->
        {sequence, values} = split_mic_marker(first, fields)
        {analog_values, bits, comment} = split_telemetry_values(values)

        maybe_put(
          %{
            telemetry: %{seq: sequence, vals: Enum.map(analog_values, &parse_analog_value/1), bits: bits},
            data_type: :telemetry,
            raw_data: rest
          },
          mbits: bits,
          comment: comment
        )
    end
  end

  # The APRS spec writes Mic-E telemetry as `T#MIC199,...`: the marker is
  # `MIC`, and `199` is the first analog value, not part of the sequence.
  @spec split_mic_marker(String.t(), [String.t()]) :: {String.t(), [String.t()]}
  defp split_mic_marker("MIC" <> first_value, fields) when first_value != "", do: {"MIC", [first_value | fields]}
  defp split_mic_marker(sequence, fields), do: {sequence, fields}

  # Five analog values, then the eight digital bits, then an optional comment
  # that may follow the bits directly, after a space or after a comma.
  @spec split_telemetry_values([String.t()]) :: {[String.t()], String.t() | nil, String.t() | nil}
  defp split_telemetry_values(values) do
    case Enum.split(values, 5) do
      {analog_values, [bits_field | comment_fields]} ->
        split_bits_and_comment(analog_values, bits_field, comment_fields)

      {values, []} ->
        {analog_values, bits} = split_optional_bits(values)
        {analog_values, bits, nil}
    end
  end

  @spec split_bits_and_comment([String.t()], String.t(), [String.t()]) ::
          {[String.t()], String.t() | nil, String.t() | nil}
  # A ninth binary digit is a malformed digital value, not the start of a comment.
  defp split_bits_and_comment(analog_values, <<bits::binary-size(8), glued::binary>>, comment_fields) do
    if digital_bits?(bits) and not match?(<<bit, _::binary>> when bit in [?0, ?1], glued) do
      {analog_values, bits, comment_text(glued, comment_fields)}
    else
      {analog_values, nil, nil}
    end
  end

  defp split_bits_and_comment(analog_values, _bits_field, _comment_fields), do: {analog_values, nil, nil}

  @spec comment_text(String.t(), [String.t()]) :: String.t() | nil
  defp comment_text(glued, comment_fields) do
    text = Enum.join([glued | comment_fields], ",")

    case text |> String.trim_leading() |> String.trim_leading(",") |> String.trim_leading() do
      "" -> nil
      comment -> comment
    end
  end

  # The caller always has at least one value here, so the list is never empty.
  @spec split_optional_bits([String.t()]) :: {[String.t()], String.t() | nil}
  defp split_optional_bits(values) do
    {last_value, analog_values} = List.pop_at(values, -1)

    if digital_bits?(last_value), do: {analog_values, last_value}, else: {values, nil}
  end

  @spec digital_bits?(String.t()) :: boolean()
  defp digital_bits?(bits) when byte_size(bits) == 8, do: digital_bits_bytes?(bits)
  defp digital_bits?(_bits), do: false

  @spec digital_bits_bytes?(String.t()) :: boolean()
  defp digital_bits_bytes?(<<>>), do: true
  defp digital_bits_bytes?(<<bit, rest::binary>>) when bit in [?0, ?1], do: digital_bits_bytes?(rest)
  defp digital_bits_bytes?(_bits), do: false

  @spec parse_analog_value(String.t()) :: float() | nil
  defp parse_analog_value(value) do
    case Float.parse(value) do
      {number, _remainder} -> number
      :error -> nil
    end
  end

  @spec maybe_put(map(), keyword(String.t() | nil)) :: map()
  defp maybe_put(result, optional_fields) do
    for {key, value} <- optional_fields, value != nil, into: result, do: {key, value}
  end
end
