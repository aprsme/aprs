# Law groups (test/laws) run the Lean toolchain, so they only run on request: `mix laws`.
ExUnit.start(exclude: [:laws])
