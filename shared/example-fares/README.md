# Example fares

What travelling costs in 62 cases: trips somebody made, who they are, and what has to come out. The shared calculation (`engine/rust/crates/fares`, [docs/fares.md](../../docs/fares.md))
must answer every one of them exactly. Until the apps use it, each app's own calculation answers them too, so that a change made in only one place is noticed.

| Who | Test |
| --- | --- |
| Shared calculation | `engine/rust/crates/fares/tests/example_fares.rs` (in `engine/rust`: `cargo test -p kante-fares`) |
| Website | `apps/web/tests/test_example_fares.mts`, part of `npm test`; without `shown` |
| Android | `apps/android/app/src/test/kotlin/app/omniroute/santiago/fares/ExampleFaresTest.kt` |
| iPhone | `apps/ios/SantiagoTests/ExampleFaresTests.swift` (on a Mac: `apps/ios/scripts/test-logic.sh --filter ExampleFaresTests`) |

`examples.json` has three lists:

- `advice`: from `trips` and `profile`, as the website and Android keep them, at the time `now`: what to buy and what the days cost.
- `lastPaid`: what the last trip `from` … `to` … cost.
- `shown`: the price beside a journey's ticket, from today's fare (`quote`), the last trip's (`last`) and the travelcard.

`is` is the right answer. `differs` says which `apps` are known to answer something else, and what: of an advice only those parts, else the whole answer. `known` names the reason in
`known-differences.json`, which also says who is right.

Not compared: what an offer saves (`savings`: each app works it out in its screen), and the days one by one (`spending`) but on the iPhone, as the others have no such chart.

## When a test fails

- **You didn't mean to change it**: it is a bug.
- **The rules or prices changed**: write the new `is` from SBB's page, not from what the program says, and change the others too.
- **A known difference is gone**: take its `differs` out. That fails the test as well.
