defmodule Aprs.TelemetryHelpers do
  @moduledoc """
  Telemetry helpers for APRS.
  """

  @doc """
  Parse one `EQNS.` coefficient, returning the string unchanged when it is not
  a number. A coefficient may omit the zero before the decimal point (`.53`).

  ## Examples

      iex> Aprs.TelemetryHelpers.parse_coefficient("1.5")
      1.5

      iex> Aprs.TelemetryHelpers.parse_coefficient(".53")
      0.53

      iex> Aprs.TelemetryHelpers.parse_coefficient("abc")
      "abc"

  """
  @spec parse_coefficient(String.t()) :: float() | String.t()
  def parse_coefficient(coefficient) do
    case Float.parse(add_leading_zero(coefficient)) do
      {number, _remainder} -> number
      :error -> coefficient
    end
  end

  # The APRS spec writes coefficients such as `.53`, which Float.parse rejects.
  @spec add_leading_zero(String.t()) :: String.t()
  defp add_leading_zero("." <> _ = coefficient), do: "0" <> coefficient
  defp add_leading_zero("-." <> fraction), do: "-0." <> fraction
  defp add_leading_zero("+." <> fraction), do: "0." <> fraction
  defp add_leading_zero(coefficient), do: coefficient
end
