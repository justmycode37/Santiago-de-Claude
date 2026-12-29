# Rules for every app

The website, iPhone and Android run these rules on the device without loading the timetable.
They cover [fares](../../../../docs/fares.md), [camera recognition](../../../../docs/ar-matching.md),
[the link of a trip](../../../../docs/shared-trips.md)
and [when to ask each engine](../../../client/README.md). For `sides`, pass the returned `state`
back with the next event for that request. Its fields are `server` and `local` (strings) and `late` (a boolean).

| Question | What the caller keeps |
| --- | --- |
| `boarding` | One state per trip. Send it back with each fix, or without one as time goes on. It says whether they already stand where the next ride is boarded. |
| `ranking` | The original public, saved and recent rows. Rust returns their indices in display order. |
| `ride` | Match and rank local trips against recent fixes. Keep the candidate order when reading indices and return the previous confirmation with the next fix. |
| `guidance` | One state per walk. Send it back with each fix or reply, with the step and version that produced the event. |
| `sight` | A camera identifier. Send `forget` when closing that camera to discard its detections and text. |
| `own` | A tracker's number. Rust keeps its fixes and ways until `forget`. What it is told and what it answers: [the vehicle someone sits in](../../../../docs/own-vehicle.md). |
| `get-off` | One state per followed journey, also over the app's own end. The app books and says the notices. |
| `ways` | The station model and its handle. Reload the model on `expired`. Rust caches four graphs and applies preferences per walk. |

These calls are local. The apps must keep the inputs out of transport requests as well.

A question goes in as JSON and names its crate, `{"fares":{"advise":{…}}}`. The answer comes out as JSON: `{"is":…}`, or `{"wrong":"why"}` for a question nobody can read.

| Who | Asks through |
| --- | --- |
| Website | `apps/web/src/rules.ts`: `const ask = await loadRules()`, then `ask('fares', { advise: … })` at once. A file of its own (`rules-<hash>.wasm`), loaded when it is first needed; the site's build makes it (`apps/web/scripts/rules.mts`: `rustup target add wasm32-unknown-unknown`) |
| iPhone, Android | the engine's library they have (`crates/client/src/ffi.rs`, `kante_rules`; `Rules.swift`, `Rules.kt`), at any time, with no session |

To add a crate: a line in `Cargo.toml` and in `Question` (`src/lib.rs`), and a file beside `src/fares.rs` with its questions. Keep it small: no time zones' table, no regular expressions, nothing of the
engine's data model that the rules don't need. A crate that has to remember something between two questions keeps it here behind a lock, as `src/sight.rs` does: the phones ask from any thread.
A test of the website that needs the rules calls `withRules()` (`apps/web/tests/test-util.mts`) first.
