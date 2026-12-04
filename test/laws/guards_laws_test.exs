defmodule Aprs.GuardsLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case

  import Aprs.Guards

  def digit?(b), do: is_digit(b)
  def base91?(b), do: is_base91(b)

  laws "Aprs.Guards" do
    law(is_digit_matches_ascii_zero_to_nine(b),
      requires: is_integer(b),
      expects: digit?(b) === (b >= 48 and b <= 57),
      proof: ~LEAN"""
      cases b <;> simp [«is_digit_matches_ascii_zero_to_nine:requires/1», Erlang.erlang.«is_integer/1»] at requires
      rename_i n
      simp only [«is_digit_matches_ascii_zero_to_nine:ensures/1», «digit?/1»]
      by_cases h1 : 48 ≤ n <;> by_cases h2 : n ≤ 57 <;> simp [h1, h2, Erlang.erlang.«=:=/2»]
      """
    )

    law(is_base91_matches_bang_to_open_brace(b),
      requires: is_integer(b),
      expects: base91?(b) === (b >= 33 and b <= 123),
      proof: ~LEAN"""
      cases b <;> simp [«is_base91_matches_bang_to_open_brace:requires/1», Erlang.erlang.«is_integer/1»] at requires
      rename_i n
      simp only [«is_base91_matches_bang_to_open_brace:ensures/1», «base91?/1»]
      by_cases h1 : 33 ≤ n <;> by_cases h2 : n ≤ 123 <;> simp [h1, h2, Erlang.erlang.«=:=/2»]
      """
    )
  end
end
