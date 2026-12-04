defmodule Aprs.PHGHelpersLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case

  alias Aprs.PHGHelpers

  def digit?(d), do: is_integer(d) and d >= ?0 and d <= ?9

  def gain_value(d), do: elem(PHGHelpers.parse_phg_gain(d), 0)
  def strength_value(d), do: elem(PHGHelpers.parse_df_strength(d), 0)
  def power_value(d), do: elem(PHGHelpers.parse_phg_power(d), 0)
  def height_value(d), do: elem(PHGHelpers.parse_phg_height(d), 0)
  def directivity_value(d), do: elem(PHGHelpers.parse_phg_directivity(d), 0)

  laws "Aprs.PHGHelpers" do
    # The fallback clauses interpolate the offending byte into a message. Every
    # law below is restricted to codes that never reach them.
    cutoff(&String.Chars.to_string/1)

    law(gain_digit_decodes_to_its_numeric_value(d),
      requires: digit?(d),
      expects: gain_value(d) === d - ?0,
      proof: ~LEAN"""
      cases d <;> simp [«gain_digit_decodes_to_its_numeric_value:requires/1», «digit?/1»,
        Erlang.erlang.«is_integer/1»] at requires
      rename_i n
      obtain ⟨lo, hi⟩ := requires
      simp only [«gain_digit_decodes_to_its_numeric_value:ensures/1», «gain_value/1»]
      have digits : n = 48 ∨ n = 49 ∨ n = 50 ∨ n = 51 ∨ n = 52 ∨ n = 53 ∨ n = 54 ∨ n = 55 ∨
          n = 56 ∨ n = 57 := by omega
      rcases digits with rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl <;>
        simp [Elixir.Aprs.PHGHelpers.«parse_phg_gain/1», Erlang.erlang.«element/2»,
          Erlang.erlang.«=:=/2»]
      """
    )

    law(strength_digit_decodes_to_its_numeric_value(d),
      requires: digit?(d),
      expects: strength_value(d) === d - ?0,
      proof: ~LEAN"""
      cases d <;> simp [«strength_digit_decodes_to_its_numeric_value:requires/1», «digit?/1»,
        Erlang.erlang.«is_integer/1»] at requires
      rename_i n
      obtain ⟨lo, hi⟩ := requires
      simp only [«strength_digit_decodes_to_its_numeric_value:ensures/1», «strength_value/1»]
      have digits : n = 48 ∨ n = 49 ∨ n = 50 ∨ n = 51 ∨ n = 52 ∨ n = 53 ∨ n = 54 ∨ n = 55 ∨
          n = 56 ∨ n = 57 := by omega
      rcases digits with rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl <;>
        simp [Elixir.Aprs.PHGHelpers.«parse_df_strength/1», Erlang.erlang.«element/2»,
          Erlang.erlang.«=:=/2»]
      """
    )

    law(power_digit_decodes_to_its_square(d),
      requires: digit?(d),
      expects: power_value(d) === (d - ?0) * (d - ?0),
      proof: ~LEAN"""
      cases d <;> simp [«power_digit_decodes_to_its_square:requires/1», «digit?/1»,
        Erlang.erlang.«is_integer/1»] at requires
      rename_i n
      obtain ⟨lo, hi⟩ := requires
      simp only [«power_digit_decodes_to_its_square:ensures/1», «power_value/1»]
      have digits : n = 48 ∨ n = 49 ∨ n = 50 ∨ n = 51 ∨ n = 52 ∨ n = 53 ∨ n = 54 ∨ n = 55 ∨
          n = 56 ∨ n = 57 := by omega
      rcases digits with rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl <;>
        simp [Elixir.Aprs.PHGHelpers.«parse_phg_power/1», Erlang.erlang.«element/2»,
          Erlang.erlang.«=:=/2»]
      """
    )

    law(height_digit_doubles_from_ten_feet(d),
      requires: digit?(d),
      expects: height_value(d) === Bitwise.bsl(10, d - ?0),
      proof: ~LEAN"""
      cases d <;> simp [«height_digit_doubles_from_ten_feet:requires/1», «digit?/1»,
        Erlang.erlang.«is_integer/1»] at requires
      rename_i n
      obtain ⟨lo, hi⟩ := requires
      simp only [«height_digit_doubles_from_ten_feet:ensures/1», «height_value/1»]
      have digits : n = 48 ∨ n = 49 ∨ n = 50 ∨ n = 51 ∨ n = 52 ∨ n = 53 ∨ n = 54 ∨ n = 55 ∨
          n = 56 ∨ n = 57 := by omega
      rcases digits with rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl <;>
        simp [Elixir.Aprs.PHGHelpers.«parse_phg_height/1», Erlang.erlang.«element/2»,
          Erlang.erlang.«=:=/2», Erlang.erlang.«bsl/2»] <;> decide
      """
    )
  end
end
