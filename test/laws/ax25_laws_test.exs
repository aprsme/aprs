defmodule Aprs.AX25LawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case

  alias Aprs.AX25

  def not_binary?(x), do: not is_binary(x)

  laws "Aprs.AX25" do
    law(empty_callsign_is_invalid_packet,
      expects: AX25.parse_callsign("") === {:error, :invalid_packet},
      proof: ~LEAN"""
      simp [«empty_callsign_is_invalid_packet:ensures/0», Elixir.Aprs.AX25.«parse_callsign/1»,
        Erlang.erlang.«=:=/2»]
      """
    )

    law(non_binary_callsign_is_rejected(x),
      requires: not_binary?(x),
      expects: AX25.parse_callsign(x) === {:error, "Invalid callsign format"},
      proof: ~LEAN"""
      cases x <;> simp [«non_binary_callsign_is_rejected:ensures/1», «non_binary_callsign_is_rejected:requires/1»,
        «not_binary?/1», Elixir.Aprs.AX25.«parse_callsign/1», Erlang.erlang.«is_binary/1»,
        Erlang.erlang.«=:=/2», Erlang.erlang.«not/1»] at requires ⊢
      split at requires <;> simp_all <;> split <;> simp_all
      """
    )
  end
end
