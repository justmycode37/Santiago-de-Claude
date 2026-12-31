# Rules for every app

The website, iPhone and Android run these rules on the device without loading the timetable.
They cover [fares](../../../../docs/fares.md), [camera recognition](../../../../docs/ar-matching.md),
[the link of a trip](../../../../docs/shared-trips.md)
and [the local query session](../../../client/README.md).

| Question | What the caller keeps |
| --- | --- |
| `application` | Send an event and the window’s state. Dispatch effects in order through the generated AppWire types. Browser history stores the actual page payloads. |
| `architecture` and `scene` | Supply the survey and visible geometry. Render the returned walls, surfaces, terrain, buildings and bridges. |
| `identity` and `station-steps` | Provide platform and station identifiers and route geometry. Render instructions in the selected language. |
| `railway` | Keep the track graph handle and discard it when the version changes. `place` lays the vehicles of an answer on their tracks: [what a host does](../../../../docs/shared-logic.md#trains-on-their-tracks). |
| `incoming` | Supply the incoming link and execute the decoded intent. |
| `plan-flow` | Echo the opaque planner state and the matching request ID on completion. Retain the actual request, cursors and cancellation handles in the host. A new request supersedes older replies. |
| `live` | Keep the original legs in order. Poll times are seconds and announcement samples are milliseconds. Retain the returned announcement state per journey. |
| `join` | Supply feeder options and the trip being joined. Rust chooses stops, groups refresh requests and ranks feasible combinations. |
| `board` | Keep the input rows for the returned indices and cancellation memory per station. Times are seconds unless marked `ms`. |
| `formation` | Supply upstream vehicle data, platform sectors and interchange evidence. The host renders the parsed coaches, splits and ranked doors. |
| `search-intent` | Use the returned queries and categories in order. Hosts supply current Swiss time and the source of the map selection. |
| `place-store` | Pass the current saved-place or history records and the edit. Persist a successful result atomically. An unavailable rule gives no permission to overwrite records. |
| `saved-trips` | Retain the full trip payloads and apply returned indices to the original snapshot. |
| `now` | Supply pins, local history, times and available cards. Use the returned order and refresh decisions. |
| `reminders` | Store reminder state. Deliver, cancel or replace alarms using the platform scheduler. |
| `tracking` | Keep journey progress and position evidence in memory. Give Rust fresh clock and accuracy samples for arrivals, off-route checks and revised walks. |
| `vehicle-feed` | Report viewport eligibility, transport readiness, failures and elapsed milliseconds. Execute selected polls and retry delays. |
| `vehicle-map` | Open one `fleet` for each map, tell it every answer and its own clock, and hand its rows to the map's engine: [the vehicles of a map](../../../../docs/shared-logic.md#the-vehicles-of-a-map). |
| `roads` | Bring the map tiles that `tiles` asks for and give `lay` a thread. Rust lays buses on the roads in them, for the fleets of `vehicle-map`: [buses on their roads](../../../../docs/shared-logic.md#buses-on-their-roads). |
| `trails` | Send profiles, lifts, ways and current waits. Use the returned route legs, times, reachability or eligible stations. A null lift wait means closed. |
| `privacy` | Check the final plan or reverse lookup before downloading geographic files. Hosts attest fresh directory and incoming link provenance. Every page and retry needs a new decision. Keep the request local if the rules are unavailable. |
| `map-files` | Ask `file` for the name and shelf of each address before loading it; null passes through and is not kept. Ask `place` with every fix, `journey` with the followed ways, `ended`, `online` and `forget` when that happens: keep the returned `ahead` in memory, cancel `cancel`, then begin `start`. Without the permission for the position, `policy` names the shelves to delete at once. [Offline](../../../../docs/map-engine.md#offline) |
| `motion` | Keep independent opaque `filter` and `measure` state per sensor source in memory. Send positions as [latitude, longitude], milliseconds, horizontal accuracy in metres and optional m/s and degrees. A missing measurement fix ends a walk. Persist only the `record` summaries. |
| `hours` | Supply raw hours and Swiss wall time. Unknown, closed and uncertain public-holiday schedules differ. |
| `explore` | Send raw `hours` per trip row, civil days since 1970 and travel estimates. Rust checks seasonal schedules, visit duration and daylight before ranking. |
| `journey` | For a summary, send local calendar day numbers, arrival and departure seconds at each change, any requested stopover, boarding sectors and walk warnings. For live state, send seconds until departure, ordered ride times for progress, or boarding access codes for the row or a single ride. A confirmed boarding says nothing about the path to the platform. Display names remain on the host. |
| `boarding` | One state per trip. Send it back with each fix, or without one as time goes on. It says whether they already stand where the next ride is boarded. |
| `preferences` | On display reset, preserve history opt-out and revoke fare tracking. The vehicle overlay starts on. Send the raw travel switches, walking pace in km/h, limits in minutes and mode names. Store only normalized pace, limits, hill choice and selected modes. Keep implied accessibility values out of storage. The returned `options` use the protocol's enum values, metres per second and seconds of transfer margin. |
| `ranking` | The original public, saved and recent rows. Rust returns their indices in display order. |
| `ride` | Match and rank local trips against recent fixes. Keep the candidate order when reading indices and return the previous confirmation with the next fix. |
| `guidance` | One state per walk. Send it back with each fix or reply, with the step and version that produced the event. |
| `sight` | Supply a camera ID and frame times in seconds. Confirm live capture and check pending readings against fresh fixes. Send `forget` on close. |
| `sign-match` | Send sign text, the open station’s landmarks and known departures. Apply observations using the returned candidates and strengths. |
| `indoor` | Open with a station graph in local metres. Send sensor events in seconds with the returned ID. Use the returned estimate and floor probabilities. Before resuming a parked filter, send `retain` with `sameStation` (including the station day) and `elapsedMs`. An optional `limitMs` can shorten the ten-minute window. Close the session on expiry or disposal. A null reply means no usable session. |
| `own` | A tracker's number. Rust keeps its fixes and ways until `forget`. What it is told and what it answers: [the vehicle someone sits in](../../../../docs/own-vehicle.md). |
| `get-off` | One state per followed journey, also over the app's own end. The app books and says the notices. |
| `ways` | The station model and its handle. Reload the model on `expired`. Rust caches four graphs and applies preferences per walk. For a displayed walk, include the drawing geometry as `solid` on load and ask for `walk`. A prepared `floor` takes precedence. In `shape`, each `segs` entry references a graph segment, `starts` maps graph points to drawn points and `dists` gives cumulative graph metres at each drawn point. Without a shape use the graph line. For `revision`, send the old and new quays as `was` and `now`. Both `refresh` and `platform` invalidate directions. Only `platform` establishes a named platform change. `same` keeps the walk. |

These calls are local. The apps must keep the inputs out of transport requests as well.

Use the [generated workflow clients](../../../../tools/workflow-bindings.mts) for planning, joining trips, live updates, vehicle polling and station identity. Their JSON transport runs in the local WebAssembly module or the phone’s linked Rust library. The browser builds that module with `apps/web/scripts/rules.mts`. The separate query worker omits its exports.

## Keeping the clients aligned

The Rust [question enum](src/lib.rs) defines the public rule names. [Transport policy](src/transport.rs)
defines deadlines in milliseconds and the allowlist of session-only operation names. The
[startup example](examples/startup_policy.rs) emits settings, retention limits and local session policies. Run `node tools/shared.mts`
from the repository root after changing any of these. It requires Cargo and the locked Rust dependencies. The web, Swift and Kotlin bindings can use this information before
the timetable opens. `npm run check` detects stale generated files. The [binding generator](../../../../tools/application-bindings.mts) uses the Rust schema for application events and replies. Many other payloads still use hand-written JSON adapters, so a change
to an optional field, coordinate order or unit needs coverage through the host adapters.

Keep the rules module independent of timetable data. Pass small state values back with the next event where possible.
For a stateful camera or tracker, release its handle on close. A browser test can use `withRules()` and await
`loadRules()` before invoking synchronous adapters. Android unit tests use `SharedRules.use()` to send the same
JSON through the Rust example executable. Both test runners build the implementation once per run.
