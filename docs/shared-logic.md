# Santiago’s shared Rust client

The three apps share a Rust query engine and application rules. Native apps link one library per architecture. The browser loads [rules](../engine/rust/crates/rules/README.md) separately so it can display saved data without a timetable. Its [worker](../engine/client/README.md) runs the same Rust session as the phones. Platform stores still coordinate some workflows and adapt their own models.

## Where a decision belongs

| Decision | Rust owns | The host supplies or executes |
| --- | --- | --- |
| [Application state](../engine/rust/crates/rules/src/application.rs) | Navigation stacks, journey ownership, back actions, browser history effects, GPS demand and fix admission | Window state, IDs of views, browser history payloads, device events and effects |
| [Incoming links](../engine/rust/crates/rules/src/incoming.rs) and [identity](../engine/rust/crates/rules/src/identity.rs) | Parsed actions, canonical station and platform keys, labels and sectors | URL handoff, permission prompts and translated strings |
| [Planning](../engine/rust/crates/rules/src/plan_flow.rs) | Request construction, retry, restore, pagination, cancellation, response reconciliation and loss of file permissions | User selections, source evidence, opaque cursors, cancellation handles, storage and rendering |
| [Live journeys](../engine/rust/crates/rules/src/live.rs) | Due legs, retry delays, reminder intervals, stale notices and which changes to announce | Clock samples, connection state, timers, trip objects and localized speech |
| [Following](../engine/rust/crates/rules/src/tracking/follow.rs), [walk rerouting](../engine/rust/crates/rules/src/guidance.rs) and [other vehicles](../engine/rust/crates/rules/src/ride/watch.rs) | Fix history that matters (last place on the way, or off it), when to look around, reroute or plan on, retry delays, which reply still counts, offers and when they lapse, the vehicle that replaces a planned one | Fixes in order, facts of the trips and journeys, the opaque state, local queries, storage of the trip itself, wording |
| [Query session](../engine/rust/crates/client/src/session.rs) | Release activation, private file restrictions, search stages, live data freshness, estimates and memory pressure | Timers, cancellation, file IO and resource limits |
| [Journey timeline](../engine/rust/crates/rules/src/timeline.rs) | Through rides, display steps, where each via is and whose row says it, live calls and restored stops, step times, stays, changes, the walks between refreshed rides, the walks a moved platform leaves to be routed again, whether the answer for a walk asked for earlier still fits, another vehicle of the line, the part of a trip a leg covers, where a plan from on board begins | Protobuf legs, trips and coordinates in; the returned indexes applied to those records, observed times and GPS place, drawing and words |
| [Journey](../engine/rust/crates/rules/src/journey.rs) and [station changes](../engine/rust/crates/rules/src/ways/transfer.rs) | Plan answers, row warnings, countdowns, next stop, platform replacement, path selection and access evidence | Protobuf rows, selected graph revision, map drawing, translations and screen reader output |
| [Board](../engine/rust/crates/rules/src/board.rs) and [formation](../engine/rust/crates/rules/src/formation.rs) | Departure order, cancellation memory, refresh timing, six-row pages, expiry, coach placement, doors and transfer ranking | Board and formation transport, train and platform drawing, widgets |
| [Search](../engine/rust/crates/rules/src/search_intent.rs) and [Now](../engine/rust/crates/rules/src/now.rs) | Aliases, intent, ordered queries, categories, result ranking, pins and return-trip suggestions | Search field, Swiss clock, platform index and per-user data |
| [Saved places and history](../engine/rust/crates/rules/src/place_store.rs), [trips](../engine/rust/crates/rules/src/saved_trips.rs) and [preferences](../engine/rust/crates/rules/src/preferences.rs) | Identity, validation, retention, undo, renewal, defaults and reset semantics | Platform storage transactions, opaque attachments, cross-tab events and permission prompts |
| [Fares](../engine/rust/crates/rules/src/fares.rs) | Quotes, fare periods, ledger rows, caps and deletion instructions | Published rates, local records, currency and dates for display |
| [Rail geometry](../engine/rust/crates/rules/src/railway.rs) and [map scenes](../engine/rust/crates/rules/src/scene.rs) | Track graphs and matching, profiles, building and bridge geometry, terrain meshes and indexing | Map files, native map projection, renderer coordinates, GPU resources and view-dependent detail |
| [Map engine](map-engine.md) | Every pixel of the map: style, tiles, names, camera and gestures (the apps move over to it step by step) | A surface, fingers, files, the time of the next frame |
| [Station architecture](../engine/rust/crates/rules/src/architecture.rs) and [directions](../engine/rust/crates/rules/src/station_steps.rs) | Wall openings, floor meshes, route geometry, instruction boundaries and station progress | Original surveys, visible levels, camera, textures and localized instructions |
| [Reminders](../engine/rust/crates/rules/src/reminders.rs), [motion](../engine/rust/crates/rules/src/motion.rs) and [tracking](../engine/rust/crates/rules/src/tracking.rs) | When to alert, snooze, move or cancel, GPS filtering, jumps, arrival, off-route recovery and revised walking time | Sensors, live snapshots, background grants, alarms, notification delivery |
| [Vehicles](../engine/rust/crates/rules/src/vehicle_map.rs) and [camera](../engine/rust/crates/sight/src/) | Position sampling, interpolation, nearest vehicles, per-camera sign history, side-of-road evidence and boarding decisions | Capture, OCR, native rendering, surveyed runs, display cadence |
| [Indoor navigation](../engine/rust/crates/rules/src/indoor.rs) and [signs](../engine/rust/crates/rules/src/sign_match.rs) | Position and floor probabilities, motion, pressure and GPS evidence, station sign interpretation and confidence | Station geometry, coordinates, sensor readings, OCR, confirmation and display |
| [Outdoor trips](../engine/rust/crates/rules/src/trails.rs) and [Explore](../engine/rust/crates/rules/src/explore.rs) | Profiles, network construction, lift availability, travel times, grade limits, graph search, opening hours, holiday uncertainty, daylight and visit ranking | Area data, local GPX reading, location and map overlays |

The [Rust registry](../engine/rust/crates/rules/src/lib.rs), [transport policy](../engine/rust/crates/rules/src/transport.rs) and [preferences](../engine/rust/crates/rules/src/preferences.rs) supply names, local-only method lists, deadlines and defaults. Run `node tools/shared.mts` to regenerate the clients. `npm run check` fails on stale output.

### Following on another platform

A host keeps two opaque states per journey followed, the follower's and the ride watch's, and drops both with the journey.

1. Send each fix, or none, to `tracking.follow`. Draw its view and carry out its effects. `walk.budget` asks for a walk. Return the reply as `answer` with its ID, whatever came of it. An `anchor` means the walk is to be drawn.
2. Send the same fixes to `ride.watch` as `observe`, with the rides planned and the trips last found. Send each trip whole, as the engine answered it (`trip`: its line, whether it is cancelled, its path, where its calls lie on it and the calls). Which stretch they may be on, what it does not serve and what cannot be placed is decided here. `look` asks for the vehicles in a box, which `ride.pick` narrows down to the trips to read. `plan` asks for the way on from a trip. `replace` puts that trip in place of a planned ride.
3. Return `looked` and `planned` with the ID given. Show an offer only while `offer` names it.
4. When it is accepted send `take`. `switch` installs the journey offered. Otherwise ask what must be asked, send `refresh`, plan again and return that as `planned`. Then `switch` installs it and `rejected` says that it no longer helps.
5. Tell the ride watch what happens to it:

   | Event | When |
   | --- | --- |
   | `dismiss` | The offer is declined. That vehicle is left alone for the rest of the trip. |
   | `replan` | The trip goes on by another journey to the same place. What was declined stays so. |
   | `cancel` | Another way is being planned, so a plan under way must not come on top of it. |
   | `routing` | The settings plans are made with changed. Offers and failures from before no longer count. |
   | `clock` | The app's clock was put right. Fixes and offers judged by the old one no longer count. |
   | `suspend` | Lookups stop without an answer, as the app goes out of sight or its service ends. An offer already accepted goes on. |

6. On `routing` and `clock`, also drop the walk being asked for and the `reroute` state. On `clock`, start the follower's state anew with `restore` and move the moments the host keeps by the same amount.
7. Keep what the reply knows of the rides (`permanent`, `riding`, `early`, `gone`, `passed`) with the journey, on disk where the app may be ended. Return it as `restore` whenever there is no state: after a restart and after `clock`.
8. Where the app can notify in the background, ask `live.news` with the `state` it returned last time, `unseen` while nobody sees the journey, and for each ride whether they are in it (`aboard`) or past it (`behind`). Show `alerts` anew when `alerted` or `withdrawn` is set, with a sound only for `alerted`, take the notice away when none is left, and drop each at its `until`.

`observe` is `active` only while the follower's view says `watch`. That needs `startsElsewhere`: whether the start was picked instead of being where the traveller is.

Another way to the destination begins where the follower's `onward.start` says: `vehicle` is on from the one in `aboard`, `position` where they are, `stop` at the one in `last`, `restart` where `restart` says. `null` means that nothing is known yet: wait for a position. That needs each ride's `sequences` (its calls by their numbers in the trip) and the traveller's `pace` (m/s).

All of these queries, and what is asked again after a failure, stay on the device.

### Crossing the boundary

Each window supplies its own state to the [application reducer](../engine/rust/crates/rules/src/application.rs). It returns the new state and ordered actions to execute. Rust decides whether to close a screen or restore a viewport. The host maps an ID to a real screen or camera and performs the action. Only the host knows which native views still exist. The same user can have several windows.

The [application generator](../tools/application-bindings.mts) reads Rust schemas for navigation, location and history. The [workflow generator](../tools/workflow-bindings.mts) produces typed Swift, Kotlin and TypeScript clients for planning, joining a trip, journey timelines, live journeys, station identity and vehicle feeds. A new client builds a journey from `assemble` and `layout`, writes a refreshed trip in with `update`, and asks `itinerary` as its clock or position moves. That one answer has the time of each leg, the time left at each change, and where each via is. A host that keeps rows of its own asks `retime`, `connection` and `locate` for the same rules one by one. When a platform moves, `moved` returns the ride ends to draw anew and the walks to route again, and says whether the old directions must go. `late` weighs the answer when it comes: keep it, keep it and ask again, or drop it. For a plan from on board, `aboard` returns the part of the trip its first ride covers and when the journey sets out. Rust chooses the exact journey version when older and incoming rows have the same ID. The clients apply those indexes to their original payloads.

The engine uses protobuf. A clean `npm ci` generates the web protobuf client and the Apple build generates its own Swift client. Mesh batches use a packed binary interface. Many other rules still use handwritten JSON adapters. Hosts decode the transport and act on Rust decisions. External records, unavailable libraries, cancelled requests and storage failures need explicit handling.

Run `npm run shared` after changing a contract. The [boundary check](../tools/check-rust-boundary.mts) checks handwritten calls against [per-file counts](../tools/rust-boundary.txt). After deleting adapters, lower those counts with `node tools/check-rust-boundary.mts --shrink`. This check uses TypeScript symbols and Swift and Kotlin source scans. It cannot detect every change to the meaning of an existing call.

## Why the rewrite is difficult

The baseline at `9f50fd122` contained 469,459 lines across the three client source trees, excluding generated directories. That includes UI, data and comments. The rewrite reuses the existing routing algorithms, data builders and rendering systems. Retired server requests have no compatibility route. Readers operate on current records. Saved places and search history that are not in the current format are discarded: they are not shown, and the next change writes the list without them. An unreadable saved journey may be hidden but is preserved on disk, and editing its damaged container can fail. In particular, Android trips without a save time cannot be listed as current bookmarks.

A single journey can outlive the screen, lose its network, resume from a saved snapshot, receive a late platform change and trigger an OS alarm. Only a matching request ID may settle an outstanding planner operation. A fresh network connection cannot grant permission to send a saved location. A previous walk cannot justify an exact transfer margin after its endpoints move.

The host still owns asynchronous resources. In particular, the browser can show a screen before WebAssembly loads and a phone can lose its engine under memory pressure. Edits that require validation must preserve the original records when rules are unavailable. History deletion and opting out need to work independently. Resetting preferences preserves an existing history opt-out and turns fare tracking off. Imported GPX tracks stay on the device even when elevations are missing.

## Device and server responsibilities

The [schema](../engine/proto/kante/v1/engine.proto) separates two network methods from twelve in-process methods. The server registers only `GetMeta` and `GetFormation`. It also serves release files, common live overlays, web assets and link previews. It handles upstream credentials, matches live reports to the timetable and rate-limits requests. A release builder still needs the full search index, footpaths, station models, doors and street graph. A running server loads the timetable and packed metadata without those query indexes.

The [Rust session](../engine/rust/crates/client/src/session.rs) owns the timetable, queue, release check and live overlay. Search tries an exact suggestion page and then local text shards. Category search requires all relevant tiles. The client polls a common feed and computes the requested vehicle view locally. Refresh keeps the last observations for unmatched legs and updates the others. Both vehicle positions and ride refresh require live data. The phone widgets display the last available board snapshot, which can be stale.

[Privacy](../engine/rust/crates/rules/src/privacy.rs) determines which requests can fetch missing geographic files. A tile URL can reveal an area, and an exact suggestion page can reveal a set of possible prefixes. Private queries use stored geographic data and common feed files. They may yield an explicitly estimated walk or no answer. A cold device without a timetable must download one before it can plan. A server outage on first launch and a storage or memory refusal can therefore make transit unavailable.

### Release cutover

Build the web worker and native libraries from the same revision. After `kante build --data DATA`, run `kante client --data DATA --out DATA/client` into an empty destination. The packer publishes the format 3 manifest last. Startup rejects missing metadata, a stale trip fingerprint and incomplete releases. Deploy the matching program and data together. Old apps that depend on retired RPCs cannot use them on this server. Old cached timetables have to be downloaded again. Offline upgrades need a connection for the first activation.

## Platform parity

The [shared example trips](../shared/example-trips/README.md) now have one set of expectations, with no platform overrides. The previous exceptions are documented below. These cases exercise selected screens. They cannot demonstrate full equivalence across every interaction, older installed versions or every operating system.

| Case | Former discrepancy | Common behavior |
| --- | --- | --- |
| Live refresh | Web could continue retrying an old leg after a long offline gap. | Apply the six-hour iOS limit, consider the last confirmed response and keep through rides together for stale notices. |
| Replacement platform | iOS showed an exact transfer margin in Bern without a replacement path. Only Android warned in the list. | Treat the margin as approximate and preserve the warning when the row is rebuilt. |
| Overnight and infeasible journeys | Android listed minimum transfers and next-day markers, and called out planned platforms and infeasibility in details. | Keep those signals together with the date heading from iOS. |
| Platform sectors | Only the iPhone showed the sector range in its rows. | Use the Rust sector range for each platform. |
| Long walk | Android flagged a long walk in words. Web marked the leg and included the requested limit. | Show which walk is over the requested limit and expose the warning to screen readers. |
| Public versus private routes | The clients supplied different evidence for directory coordinates, station IDs and incoming links. | Rust evaluates the full request before permitting a geographic download. The same evidence gives the same answer. The sources each client can verify are listed below. |
| Live vehicle overlay | iOS started on. Android started off. The web appearance could change the setting. | Use the Rust default on first use, preserve saved choices and check viewport privacy separately. |
| Returning to a station | Android discarded the position on exit. Delayed timers could leave an old position on iOS and web. | Check the station, day and elapsed time before resuming a parked filter. |

[Station endpoint comparison](../engine/rust/crates/ways/src/moved.rs) distinguishes a named platform replacement from a sector or location update. The latter can invalidate the path without proving that the platform changed. The Bern regression is an intentional exception to the iOS baseline. An old 118-second walk after a move from platform 6 to 3 cannot support a precise claim about the remaining 482 seconds.

Two more fixture exceptions are gone. In [left-already](../shared/example-trips/left-already/example.json), Android previously showed elapsed time since departure. The shared example now describes the next stop as on iOS. In [step-free](../shared/example-trips/step-free/example.json), all three clients must report unconfirmed boarding in the list and detail. The stronger Android warning is the reference here. Before the rules load, explicit platform access tags remain available but the ranked warnings can be absent.

The phone speed estimates previously accepted readings only milliseconds apart. Android now has a neutral warning for uncertain holiday hours. The web and iOS Explore adapters previously supplied an all-day default when an indoor venue had no hours.

Android previously queried only the primary interpretation of an ambiguous platform name. The clients now use the ordered Rust interpretations. A found platform is a specific destination and should not acquire station-wide departures. The midday category order follows iOS, with restaurants, cafés and supermarkets first. Departure boards use six rows per page and retain step-free filtering. An automatic board refresh retries after two and six seconds, following iOS. Android previously made six retries three seconds apart. The device timer dispatches the next event and the Rust ticket prevents a superseded reply from updating a new board.

## Outdoor routes, cameras and indoor position

The [outdoor network builder](../engine/rust/crates/rules/src/trails/network.rs) receives the available lifts, ways and waits. It joins endpoints, snaps starts, applies direction and grade constraints, and returns routes or reachable stations as indices into the original area. Hosts retain display geometry and the original GPX or area files.

Web and iOS previously accumulated stop names and boarding edges across camera frames. Android could lose the evidence on the next frame. The [shared history](../engine/rust/crates/sight/src/history.rs) now keys matches by stop ID and expires names after 12 seconds and edges after 20. Still images and vehicle displays cannot place a rider inside a station. An older sign awaiting a station needs a recent, accurate fix at that station. Admitted readings carry reduced weight and the filter rejects repeated evidence.

The three indoor position filters differed on stair stride, pressure noise and sign confidence. They now use one Rust filter with the iPhone stair and pressure defaults. The stricter Android checks prevent assigning a sector absent from the model or attributing an ambiguous departure to one platform. The [station simulator](../tools/sim_indoorloc.cts) exercises the same implementation through WebAssembly.

For a 3D station walk Android previously drew straight lines between graph corners. Web and iOS drew a path through the hall but independently calculated where instructions belonged on it. The [floor rules](../engine/rust/crates/ways/src/floor.rs) now interpret walls, railings, rooms, pillars and track heights. The [walk geometry](../engine/rust/crates/ways/src/shape.rs) supplies each instruction boundary and the distance along the original graph at each drawn point. A more detailed line cannot change transfer times. If geometry is unavailable, the graph still provides the route.

The same wall fragments now drive 2D maps and first-person scenes. A station door must stay open in both views. Courtyard holes require consistent ring endpoints at survey precision. For rail vehicles, choosing an adjacent segment after rounding a joint can move it several metres. The Android reference suite checks nine scenes and their flat and tilted drawing buffers.

## Defaults and session lifetime

Planning can start from a position up to two minutes old. The live follower needs a fix less than 90 seconds old within 400 metres of accuracy to infer boarding. A fix can be suitable for planning and still be too old to establish a ride.

Rust enables the live vehicle overlay on first use across all clients. A stored on or off choice survives upgrades, reloads and changes of web appearance. A malformed explicit value cannot start a feed. The display switch grants no permission to upload a location, record fares or measure walking speed.

Rust checks the station and day match and requires an elapsed time below ten minutes. Clients measure elapsed time with a monotonic clock. The web client also checks wall time because some browsers pause the monotonic clock during sleep. A delayed cleanup task cannot extend that window. Hosts dispose of the filter earlier when their lifecycle requires it. A negative elapsed time, a station change or an unavailable decision prevents reuse.

## Differences that remain

| Behavior | iOS | Android | Web |
| --- | --- | --- | --- |
| Evidence for geographic file downloads | Station IDs, including incoming links | Also fresh directory endpoints, with station IDs for intermediate stops | Also fresh directory coordinates, with separate proof for each intermediate stop |
| Indoor tracking after leaving the station view | Can continue live walking guidance | Stops sensors immediately and discards parked state when the activity stops | Releases the station when the page closes |
| Camera signs | Live camera input | Requires native confirmation for camera handoff | Live camera input |

Rust applies the same eligibility rule for a given source on every client. No saved ride request goes to a query endpoint. The [privacy replay](../shared/plan-privacy.json) checks the same grants against the Rust rule on each client. The host must supply evidence of where the user selected a place. Matching coordinates alone never establish permission. Sensor permissions, background execution and camera confirmation still depend on platform capabilities.

## Remaining boundaries and release checks

- Hosts retain UI, lifecycle, sensor capture, platform permissions, widgets, map projection, storage and link integration. They report failed calls, preserve unrelated records and release session handles. Screen controllers still coordinate async work, retain journey payloads and own presentation state. Specialized roof models, terrain cutting and some camera and map interactions remain native. The browser refreshes stored views on the first successful rules load, even if earlier downloads failed. All three adapters delete a bookmark by ID so a temporary clock change cannot discard a second, hidden bookmark.
- The [planner replay](../shared/plan-flow.json) exercises the same 22 events through each host adapter, including cancellation, restoration, a late page after a retry and permission changes. The 36 [journey examples](../shared/example-trips/README.md) cover common outputs. They do not cover every edit, an OS killing a background task, clock changes, corrupted user stores, device performance or upgrades from every installed version.
- Compare two packed releases using [two.mjs](../engine/client/two.mjs) with a fixed live snapshot. Measure cold and warm latency, bytes transferred, peak client memory, pack time, release size, missing tiles and server CPU. Fixture tests cannot establish national coverage or production resource savings.

## Reproducing the checks

From the repository root, run `npm run check` for generated contracts and TypeScript, then `npm test` to exercise the adapters against the compiled WebAssembly rules. The test runner builds one rules file for the run. The [indoor simulation](indoor-positioning.md) runs 18 Bern scenarios with eight seeds each, once with the live stair model and once with historical simulator settings. A disturbed compass without a gyro remains a weak case. No real-world accuracy follows from these simulations.

Inside `engine/rust`, run `cargo test --workspace --locked`, `cargo test -p kante-rules --features bindings --locked` and `cargo clippy --workspace --locked -- -D warnings`. Android JVM tests use the same Rust dispatcher through a local test executable. Building an Android package also requires the [native libraries](../apps/android/README.md). The host tests cannot prove that every packaged ABI loads on a phone.

In a local production build after separating the worker exports, the rules module was 6,293,080 bytes and the full client was 6,728,296 bytes. Compressing each file separately with gzip yielded 1,977,265 and 3,779,826 bytes respectively. These figures exclude timetable data, other assets and HTTP overhead. Actual transfers depend on server compression and caching.

## Search evidence

The [offline evaluation](../tools/search-eval/README.md) covers name searches, public map selections, reverse lookups and Liechtenstein. Historical replays compare the ranking of saved results. They can include old external responses and queries with a map bias. They cannot measure current coverage of the packed local index. Repeat the corpus against a current pack before claiming equivalent recall or latency.
