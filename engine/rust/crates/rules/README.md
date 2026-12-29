# Rules for every app

The website, iPhone and Android run these rules on the device without loading the timetable.
They cover [fares](../../../../docs/fares.md), [camera recognition](../../../../docs/ar-matching.md),
[the link of a trip](../../../../docs/shared-trips.md)
and [when to ask each engine](../../../client/README.md). For `sides`, pass the returned `state`
back with the next event for that request. Its fields are `server` and `local` (strings) and `late` (a boolean).

A question goes in as JSON and names its crate, `{"fares":{"advise":{…}}}`. The answer comes out as JSON: `{"is":…}`, or `{"wrong":"why"}` for a question nobody can read.

| Who | Asks through |
| --- | --- |
| Website | `apps/web/src/rules.ts`: `const ask = await loadRules()`, then `ask('fares', { advise: … })` at once. A file of its own (`rules-<hash>.wasm`), loaded when it is first needed; the site's build makes it (`apps/web/scripts/rules.mts`: `rustup target add wasm32-unknown-unknown`) |
| iPhone, Android | the engine's library they have (`crates/client/src/ffi.rs`, `kante_rules`; `Rules.swift`, `Rules.kt`), at any time, with no session |

To add a crate: a line in `Cargo.toml` and in `Question` (`src/lib.rs`), and a file beside `src/fares.rs` with its questions. Keep it small: no time zones' table, no regular expressions, nothing of the
engine's data model that the rules don't need. A crate that has to remember something between two questions keeps it here behind a lock, as `src/sight.rs` does: the phones ask from any thread.
A test of the website that needs the rules calls `withRules()` (`apps/web/tests/test-util.mts`) first.
