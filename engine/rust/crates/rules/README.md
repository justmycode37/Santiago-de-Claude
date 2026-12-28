# Rules for every app

Small rules that are written once for the website, the iPhone and Android, and are answered on the device: no server, none of the engine's data. This crate is only the door to them;
the rules are in crates of their own (`fares`: [docs/fares.md](../../../../docs/fares.md), `sight`, what the AR camera reads: [docs/ar-matching.md](../../../../docs/ar-matching.md); `share`, the link of a trip:
[docs/shared-trips.md](../../../../docs/shared-trips.md)).

A question goes in as JSON and names its crate, `{"fares":{"advise":{…}}}`. The answer comes out as JSON: `{"is":…}`, or `{"wrong":"why"}` for a question nobody can read.

| Who | Asks through |
| --- | --- |
| Website | `apps/web/src/rules.ts`: `const ask = await loadRules()`, then `ask('fares', { advise: … })` at once. A file of its own (`rules-<hash>.wasm`), loaded when it is first needed; the site's build makes it (`apps/web/scripts/rules.mts`: `rustup target add wasm32-unknown-unknown`) |
| iPhone, Android | the engine's library they have (`crates/client/src/ffi.rs`, `kante_rules`; `Rules.swift`, `Rules.kt`), at any time, with no session |

To add a crate: a line in `Cargo.toml` and in `Question` (`src/lib.rs`), and a file beside `src/fares.rs` with its questions. Keep it small: no time zones' table, no regular expressions, nothing of the
engine's data model that the rules don't need. A crate that has to remember something between two questions keeps it here behind a lock, as `src/sight.rs` does: the phones ask from any thread.
A test of the website that needs the rules calls `withRules()` (`apps/web/tests/test-util.mts`) first.
