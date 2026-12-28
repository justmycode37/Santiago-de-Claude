# Example fares

What travelling costs in 72 cases: trips somebody made, who they are, and what has to come out. The shared calculation (`engine/rust/crates/fares`, [docs/fares.md](../../docs/fares.md))
must answer every one of them exactly. The apps' tests ask with their own types, or read these answers and say them in their words.

| Who | Test |
| --- | --- |
| Shared calculation | `engine/rust/crates/fares/tests/example_fares.rs` (in `engine/rust`: `cargo test -p kante-fares`) |
| Website | `apps/web/tests/test_example_fares.mts`, part of `npm test` |
| Android | `apps/android/app/src/test/kotlin/app/omniroute/santiago/fares/ExampleFaresTest.kt` |
| iPhone | `apps/ios/SantiagoTests/ExampleFaresTests.swift` (on a Mac: `apps/ios/scripts/test-logic.sh --filter ExampleFaresTests`) |

`examples.json` has three lists:

- `advice`: from `trips` and `profile`, as the apps keep them, at the time `now`: what to buy and what the days cost.
- `lastPaid`: what the last trip `from` … `to` … cost.
- `shown`: the price beside a journey's ticket, from today's fare (`quote`), the last trip's (`last`) and the travelcard.

`is` is the right answer.

## When a test fails

- **You didn't mean to change it**: it is a bug.
- **The rules or prices changed**: write the new `is` from SBB's page, not from what the program says.
