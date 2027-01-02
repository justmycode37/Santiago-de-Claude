# Santiago’s shared Rust client

The three apps share a Rust query engine and application rules. Native apps link one library per architecture. The browser loads [rules](../engine/rust/crates/rules/README.md) separately so it can display saved data without a timetable. Its [worker](../engine/client/README.md) runs the same Rust session as the phones. Platform stores still coordinate some workflows and adapt their own models.

## Where a decision belongs

| Decision | Rust owns | The host supplies or executes |
| --- | --- | --- |
| [Application state](../engine/rust/crates/rules/src/application.rs) | Navigation stacks, journey ownership, back actions, browser history effects, GPS demand and fix admission | Window state, IDs of views, browser history payloads, device events and effects |
| [Incoming links](../engine/rust/crates/rules/src/incoming.rs) and [identity](../engine/rust/crates/rules/src/identity.rs) | Parsed actions, canonical station and platform keys, labels and sectors | URL handoff, permission prompts and translated strings |
| [Planning](../engine/rust/crates/rules/src/plan_flow.rs) | Request construction, retry, restore, pagination, cancellation, response reconciliation and loss of file permissions | User selections, source evidence, opaque cursors, cancellation handles, storage and rendering |
| [The map's files](../engine/rust/crates/rules/src/map_files.rs) | Which files are kept and on which shelf, what is loaded ahead, what is trimmed, and what goes with the permission for the position | Folders or caches and their protection, the network, the permission, positions and the ways of the followed journey |
| [Live journeys](../engine/rust/crates/rules/src/live.rs) | Due legs, retry delays, reminder intervals, stale notices and which changes to announce | Clock samples, connection state, timers, trip objects and localized speech |
| [Following](../engine/rust/crates/rules/src/follow.rs) ([how](#following-live)) | Where they are on the journey, by fixes, clock, station and vehicle. When to ask for live times, look around, reroute or plan on, how closely to watch the position, when it is over and what becomes of it after the app was ended, retry delays, which reply still counts, offers and when they lapse, the vehicle that replaces a planned one, when "Get off now" comes | How things stand, one call at a time. Local queries, timers, storage of one text, notifications, wording |
| [Query session](../engine/rust/crates/client/src/session.rs) | Release activation, which files are loaded, search stages, live data freshness, estimates and memory pressure | Timers, cancellation, file IO and resource limits |
| [Journey timeline](../engine/rust/crates/rules/src/timeline.rs) | The steps of a journey: which there are, when each begins and ends by what is known now, where each lies, what is left at a change, and which walks have to be asked for again. Where each via is, whose row says it and whether to ask if one has been there. Also through rides, live calls and restored stops, another vehicle of the line, the part of a trip a leg covers, where a plan from on board begins | The engine's messages handed on unread, and the ways found since; drawing and words |
| [Journey](../engine/rust/crates/rules/src/journey.rs) and [station changes](../engine/rust/crates/rules/src/ways/transfer.rs) | Plan answers, row warnings, countdowns, next stop, platform replacement, path selection and access evidence | Protobuf rows, selected graph revision, map drawing, translations and screen reader output |
| [Board](../engine/rust/crates/rules/src/board.rs) and [formation](../engine/rust/crates/rules/src/formation.rs) | Departure order, cancellation memory, refresh timing, six-row pages, expiry, doors and transfer ranking | Board and formation transport, train and platform drawing, widgets |
| [Search](../engine/rust/crates/rules/src/search_intent.rs) and [Now](../engine/rust/crates/rules/src/now.rs) | Aliases, intent, ordered queries, categories, result ranking, pins and return-trip suggestions | Search field, Swiss clock, platform index and per-user data |
| [Saved places and history](../engine/rust/crates/rules/src/place_store.rs), [trips](../engine/rust/crates/rules/src/saved_trips.rs) and [preferences](../engine/rust/crates/rules/src/preferences.rs) | Identity, validation, retention, undo, renewal, defaults and reset semantics | Platform storage transactions, opaque attachments, cross-tab events and permission prompts |
| [Fares](../engine/rust/crates/rules/src/fares.rs) | Quotes, fare periods, ledger rows, caps and deletion instructions | Published rates, local records, currency and dates for display |
| [Rail geometry](../engine/rust/crates/rules/src/railway.rs) | Track graphs and matching, profiles | Map files |
| [Map engine](map-engine.md) | Every pixel of the map: style, tiles, names, camera and gestures (the apps move over to it step by step) | A surface, fingers, files, the time of the next frame |
| [Station files](../engine/rust/crates/ways/src/file.rs) and [transfer endpoints](../engine/rust/crates/rules/src/station.rs) | Reading surveys, 3D companions and compact layouts, defaults, bounds, floor numbers, which graph a transfer uses, platform or bay matching, doors and street links | The file's text, model keys, timetable and map-edge observations, caches, typed drawing records, localized labels |
| [Vehicles in a station](../engine/rust/crates/rules/src/formation/berth.rs) | Where trains, trams and buses stand, their parts and doors, which way they face, the usual train in place of an unknown one, one vehicle where two share a track | The ride and its formation, drawing |
| [Station architecture](../engine/rust/crates/station/src/architecture.rs) and [directions](../engine/rust/crates/rules/src/station_steps.rs) | Wall openings, room heights, polygons, instruction boundaries and station progress | Original surveys and localized instructions |
| [3D station viewer](../engine/rust/crates/station/src/architecture/viewer/mod.rs) | The whole scene at overview and eye level, trains, lift car, the drawn way, labels, which of them are shown and where, camera framing, cutaways and walk playback | In the [engine](map-engine.md#one-station-by-itself), which draws it on the web: nothing. In the renderers the phones still have: colours, materials, translated label text and its size, gestures, animation clock and upload |
| [Reminders](../engine/rust/crates/rules/src/reminders.rs), [motion](../engine/rust/crates/rules/src/motion.rs) and [tracking](../engine/rust/crates/rules/src/tracking.rs) | When to alert, snooze, move or cancel, learned walking speed, courses and a station's own progress | Sensors, live snapshots, background grants, alarms, notification delivery |
| [Vehicles](../engine/rust/crates/rules/src/vehicle_map.rs) and [camera](../engine/rust/crates/sight/src/) | Position sampling, interpolation, nearest vehicles, per-camera sign history, side-of-road evidence and boarding decisions | Capture, OCR, native rendering, surveyed runs, display cadence |
| [The vehicle someone sits in](own-vehicle.md) | Which vehicle it is, its place and their seat in it, its times, when they are off it, the ride of the journey it belongs to and "Get off now" | Fixes, steps, both clocks, vehicles and trips from the local engine, surveyed tracks, drawing and notices |
| [Indoor navigation](../engine/rust/crates/rules/src/indoor.rs) and [signs](../engine/rust/crates/rules/src/sign_match.rs) | Position and floor probabilities, motion, pressure and GPS evidence, station sign interpretation and confidence | Station geometry, coordinates, sensor readings, OCR, confirmation and display |
| [Outdoor trips](../engine/rust/crates/rules/src/trails.rs) and [Explore](../engine/rust/crates/rules/src/explore.rs) | Profiles, network construction, lift availability, travel times, grade limits, graph search, opening hours, holiday uncertainty, daylight and visit ranking | Area data, local GPX reading, location and map overlays |

The [Rust registry](../engine/rust/crates/rules/src/lib.rs), [transport policy](../engine/rust/crates/rules/src/transport.rs) and [preferences](../engine/rust/crates/rules/src/preferences.rs) supply names, local-only method lists, deadlines and defaults. Run `node tools/shared.mts` to regenerate the clients. `npm run check` fails on stale output.

### Following live

A followed journey is one question, [`follow`](../engine/rust/crates/rules/src/follow/wire.rs). The rules keep everything they know of it in memory, under a number the host picks, and decide the order of things. `step` tells them how things stand now, with at most one thing that happened. `stop` ends it and says which alarms to take back. `back` is asked [after the app was ended](#after-the-app-was-ended). The types are generated for each app ([`follow-wire.ts`](../apps/web/src/follow-wire.ts), `FollowWire.swift`, `FollowWire.kt`).

**Call `step`** with each fix, about once a second, and whenever something below happened. Send all of it each time: both clocks, what the settings are, whether the app is seen or `hidden`, whether the phone is `online`, saves its battery (`lowPower`) or knows only roughly where it is (`rough`), the last fixes as the phone gave them, and whether it says where it is at all (`located`). The rules find out what is new. A clock put right, other settings, the app out of sight or another plan (`journey` counts them) need no message of their own. What nobody knows yet is not "no": leave `alight` out while they are still being asked whether notices may be shown. A message that was refused (`wrong`) was not heard: send its fixes again with the next.

| Something happened | `did` |
| --- | --- |
| The engine has answered `hear`, or failed to | `heard` with the `id` and its `answer` (`RefreshResponse`), unread; without one where it failed |
| The engine has answered `walk`, `look` or `plan`, or failed to | `walk`, `trips` or `way`, with the `id` of the request. Of the vehicles around hand on the engine's `answer` (`AroundResponse`), and of a way on `onward`, both unread; leave them out where there is none, and say of a way whether the engine was `down` |
| They take the offer, or decline it | `accept`, `dismiss` |
| They want another way; or other stops on the way: all of those they want now (`vias`), and how many of the old ones the list they changed left out as behind them (`behind`) | `another` |
| They have said whether they have been to the stop of `question`. No answer is the host's to count: the iPhone and the web take "no" after 10 s | `been` with its `id`, and `yes` |
| They are choosing another way themselves, or want none any more, also while they are asked something | `cancel` |
| Their position was forgotten, or a simulation began or ended | `forget` |
| The system lost its alarms, or they read otherwise now | `rebook` |
| A station's plan has them on a walk, or off its way | `station` |

**Do what the reply says:**

| Reply | |
| --- | --- |
| `needsTrip` | Nothing was done. Send the same again with `trip` ([the journey as it is told](#the-steps-of-a-journey)). Raise `version` whenever something of that changes |
| `show` | Draw it. `trip` has the steps of the journey as they are now, and the journey itself (`shown`) whenever that is another one ([its live times](#a-journey-and-its-live-times)): keep that one from then on |
| `lead` in `show` | Where they are on it, for the camera: hand it on, unread, to [the map's channel `along`](map-engine.md#along-with-somebody) |
| `over`, `elsewhere` in `show` | It is over: stop following. They are clearly somewhere else than on a journey that went on by itself (`returned`): stop, and ask them whether to go on |
| `question` in `show` | Ask them whether they have been to the stop `via`: only they know. The offer they took, or the way they want, waits for it |
| `been`, `staying` in `show` | So many of the `vias` are behind them by where they are. So long they still want to stay at the one they are at (s) |
| `notice`, `precision`, `awake` in `show` | Say that the live times are old, or that there is no network. Ask for positions so closely (`off`, `coarse`, `ride`, `precise`). Keep the screen on |
| `hear` | Ask the engine **on this device** this `question` (`RefreshRequest`) as it is, and always say that it has answered or not. When to ask again is decided here, also after a failure, for a saving phone, and as soon as the app is seen or the network is back |
| `walk`, `look`, `plan` | Ask the engine **on this device**: a walk from `from`, the trips of the vehicles around `center` (`Around`), the way on from the vehicle `key` (`Plan` from on board it, by its `vias`, with its live times where they have said that they are in it: `taking`). Return whatever came of it. When to ask again is decided here |
| `take` | The way asked for is theirs. Tell it from now on in `trip.ways`, with these `ends` and what is `walked`, raise `version` and call again |
| `another` | Plan that other way now, from its `start` (below), or from the journey's own start at `leave` where it has not begun. `vias` are the ones still to come, each the `n`th of those they wanted, with what is left of a stay begun (`stayS`); `been` of the journey's own are behind them, and are taken off it once there is a way. It comes some seconds after they asked where a position is about to come: the phone was locked, or the app has only just been started |
| `offer` in `show` | Offer them the way on that was planned with this `id`. `kind` says what it is: another `vehicle`, `still` the one they should have left, the same journey at other `times`, or the way on after a ride that goes by another vehicle already (`taken`). `arrival`, and how many minutes `later` that is |
| `onto` | The ride of this `step` goes by another vehicle from now on, and the journey in `show` has it. Say so, once. `which`, as in an offer, says whether that is a `later` or an `earlier` one than planned, or just `another` |
| `accepted`, `install`, `rejected`, `lost` | What became of the offer they took: after `accepted`, exactly one of the others, in that reply or a later one, unless they `cancel`. Install its plan on `install` alone, and tell them of the other two |
| `alarms` | "Get off now" for a ride: say it `now`, `book` it, or take it `off` |
| `keep` | Store this text beside the journey, by itself: it changes often. After the app was ended, send it as `kept` |

An `id` that is no longer the last one asked for changes nothing, and none is ever given twice, not even to the next journey. So a host never checks whether an answer is late. `peek` shows another moment without any effect.

Another way to the destination begins where `show.onward.start` says: `vehicle` is on from the one in `aboard`, `position` where they are, `stop` at the one in `last`, `restart` where `restart` says. `null` means that nothing is known yet.

**"Already on board?"** is the engine's to answer (`Aboard` in [`near.rs`](../engine/rust/crates/client/src/near.rs)): the last fixes and where they want to go in, the vehicles they may be in out, the likeliest first, each with the stops behind and ahead of them. Ask it again with the one they pick and the stop it had passed, for that has gone on, or with any other vehicle they say they are in.

**A new platform** builds `Now` from its own journey (most of [`follow.ts`](../apps/web/src/app/follow.ts)), carries out the table above, and has no rule of its own. What it needs beside this:

- [`own`](own-vehicle.md), the vehicle they are in. Give the number of its tracker as `own`; nothing else is passed on.
- `live.news` for what of the live times to announce. Call it with the `state` it returned last, `unseen` while nobody sees the journey, and for each ride whether they are in it (`aboard`) or past it (`behind`). Show `alerts` anew when `alerted` or `withdrawn` is set, with a sound only for `alerted`, take the notice away when none is left, and drop each at its `until`.

#### The steps of a journey

A host never works out the steps of a journey. It tells the journey (`Told` in [`trip.rs`](../engine/rust/crates/rules/src/timeline/trip.rs)) and gets them (`Laid` in [`rows.rs`](../engine/rust/crates/rules/src/timeline/rows.rs)): with every `show` of a followed one, and with `lay` for any other, as in a list or on its page.

It tells the `journey` as it has it, which is the engine's own message with what was heard since ([below](#a-journey-and-its-live-times)). Beside that only what the phone alone knows: the stops they want to make on the way (`vias`), how fast they walk, the margin they want at a change, the edges of a platform on its own map, and what came of asking for a walk once more (`ways`).

Each step has its `kind`, the `legs` and rides it is made of, its times, and for a walk which of the `ways` it goes by (none: by the planned one). Its line is in `lines`, an encoded polyline; in a `show` they come only right after the journey was told. A walk that is `due` has to be asked for again, because its platform or the time for the change is another one now, or nobody had a way. Ask the station's own model or the engine on this device, and add what comes of it to `ways` with the `ends` the step had when it was asked for: an answer that leads somewhere else by then does not count. A walk that is `lost` has no way to where it leads now.

#### A journey and its live times

A journey is one text in every app: the engine's `Journey` ([api.proto](../engine/proto)), as base64. An app keeps it, tells it and shows what stands in it, and never writes into it. Whoever needs the stops of a ride reads them there: its legs have the times, platforms and cancellations of now, of the vehicle that is taken now. What it takes to go on from there is in the same message (`known`): the plan as the engine made it, and each `Trip` as it was heard last, with when that was. What is shown is made of these anew each time, so nothing is written over that is needed later. Of `known` the apps only read: how it was planned, and the last position and occupancy of a vehicle.

The [`timeline`](../engine/rust/crates/rules/src/timeline.rs) questions are for the journeys that nobody follows, those of a list, a page, a saved card or a reminder:

| Question | |
| --- | --- |
| `open` | The journey to be shown, and which of its legs are one ride or one walk. Also of one that an older version kept |
| `ask` | What to ask the engine now, for which of the journeys, when to look again, and whether the times of the first one are old. `whole` asks for all of them, `early` long before they begin |
| `hear` | The journeys by its answer. `live`: all of it is of now. `checked`: the engine has live data and says something of every ride |
| `keep` | The journey as it is stored: with what was heard or without it, from the first stop on (`board`), or with its times and numbers alone (`brief`) |
| `aboard`, `board` | A plan from on board a vehicle with the stop it has passed last as its first; and one leg like that |
| `distinct` | Which of several journeys to show where two are the same |

A followed journey needs none of them: `step` does all of it with the answer it is given, and then lays the steps once.

These hold for all of them:

- A cancelled ride stays cancelled, and a delay known once stays, until an answer says something else. An answer without live data makes nothing newer.
- A ride that an answer leaves out is over if it should have got there by now. Else its last times stand, and it is asked for again.
- **Another vehicle** takes the place of a ride if it runs, is of the same line, and makes the same stops from where they get on to where they get off. What the engine had said of the planned one is forgotten, and the next question is about the new one. It is known that the other one was planned.
- **The vehicle they are in** ([`own`](own-vehicle.md)) makes the times of its ride by its place. They are looked at every 5 s and with each answer, and count from 15 s on. They are only shown: `known` has the engine's own, the engine is asked with those, and they hold again once the place counts no more. What the journey says by them is worked out on the device ([`by_own`](../engine/rust/crates/answer/src/said.rs)).
- **A change is lost** where the next ride goes before they can be there. `lost` names the first such ride still ahead of them.

#### After the app was ended

A journey under way is stored. When the app starts, `back` says what becomes of it: `go` on with it, `hear` its live times first and ask again with `heard`, `offer` it to them, or it is `over`. Say when it ends (`end`; or `since` when it is followed, without an end), and what the app knows: that it cannot be shown as it was (`partial`), that the phone is `elsewhere` (`peek` with one fix and `returned`), that they are `busy` with something else, or that they have said themselves that it goes on (`wanted`). An app that can neither offer it nor ask the engine yet leaves out `asks`.

The scenarios are tested [through this door](../engine/rust/crates/rules/src/follow/tests.rs) in milliseconds. An app tests only what it does itself.

Somebody also [uses all of it for a day](../engine/rust/crates/client/src/traveller/mod.rs), without a phone: the local engine, its session, the planner and `follow` are the real ones, over a made-up valley whose trams, trains and buses really move. The test has the clock, the positions, the connection, what is stored and how long an answer takes. Known faults are [written down](../engine/rust/crates/client/src/traveller/scenes.rs) as days. In [other days](../engine/rust/crates/client/src/traveller/chance.rs) anything happens, and these always hold:

- A journey they ended does not come back, and an answer never takes the place of one to a later question.
- Another way begins where they were seen, or at a stop or in a vehicle that they can have come to from there.
- The app starts again with the same journey, and with what was known of its rides.
- An offer they took ends in exactly one of `install`, `rejected` and `lost`.
- A journey ends by itself, half an hour after its last time at the latest, and never while they are in one of its vehicles.
- It is taken for one they are not on only where they really are somewhere else.
- [The map](../engine/rust/crates/client/src/traveller/map.rs) that goes along, by the real camera, has them in its free part and never leaps.

A day is the same each time. One that goes wrong is made as short as it can be, and the test says how to go through it again:

```sh
cd engine/rust
cargo test -p kante-client traveller                                 # all of it
TRAVELLER_DAYS=1000 cargo test -p kante-client whatever_happens      # more days than usual
TRAVELLER='[{"go":1006},"hop",{"go":620},"accept"]' cargo test -p kante-client whatever_happens
```

### The vehicles of a map

Which vehicles are on a map, where each of them is and how it lies there is one [fleet](../engine/rust/crates/rules/src/vehicle_map/fleet.rs) for each map. `{"fleet": [0, "open"]}` gives its number, and every later question has that in front. What it answers with are rows for the `vehicles` channel of [the map's engine](map-engine.md#vehicles), which draws them, gives their badges room and says which one a finger means.

| Ask | |
| --- | --- |
| `answer` | The vehicles of an answer of the local engine, by their ids and places, with what was asked for (`scope`) and both clocks. It says which are shown (`show`, 300 at most), who stays though the answer left them out (`keep`) and which it has never heard of (`new`). `null`: a later answer was here before |
| `put` | How those go: stops, times, the ways laid with `register` (with the `limits` of a railway, if known), sizes (`formation`), looks, `marks` of trams and `likely` of trains ([below](#how-they-go)). Only once for each answer |
| `step`, `place` or both as `frame` | The clocks, the view and what is followed; then the rows. With `pace` it also says when the next step is worth it (`wait`, ms) |
| `own` in `step` | The vehicle the phone is in, on the way and at the share that [`own`](own-vehicle.md) says: its middle is drawn there. Where its track is known better all at once, it goes over to that unseen, as the others do. With `reduced` in the step (or in `own`, from an app that moves the others as ever) nothing fades: it comes over as it drives, no more than 4 cm to the side for each metre, and stands where it stood |
| `seat` | Where a camera or a dot is that goes along with one |
| `coaches` | The parts of some in space, for a host that draws them itself ([below](#coaches-in-space)) |
| `shown`, `spots`, `body` | Where they are without anything laid; for picking a way, for a host that finds out by itself what is in view, and for tests |

Two that meet may be at different heights. A host that knows says `check`; then the answer has `checks` in place of rows, and the host asks once more with `levels`. `once` places a vehicle that is on no map, `cover` says which box to ask the local engine for, and when that is due again.

For a new platform this leaves:

- **Asking the local engine**, at the times `vehicle-feed` gives, and handing on the answers.
- **The map's tiles** for buses, as [a section below](#buses-on-their-roads) says; and **laying a way on tracks**, where it has a survey of them. Without one the engine's own ways do (`raw`). For tracks there is one question, [below](#trains-on-their-tracks).
- **Tunnels, bridges and the land** at a metre of a way, if it draws them itself, and an open station's floors.
- **Frames**: a step when `wait` is over or its display asks, and the rows to the engine.
- **3D bodies**, for as long as the engine draws none ([map-engine.md](map-engine.md)): the models, their shaders and what each is lit by. What to draw where is [answered](#coaches-in-space).

#### How they go

A host tells what its files and the engine's answer say. The fleet works out the rest, the same on each platform:

- **How a train runs between two stops** (`vehicle_map/run.rs`): as fast as the line allows, by the `motion` of the engine's hop and the `limits` of its way, a number for every 40 m in steps of 5 km/h (0: not known). Without limits it runs as on most lines, without `motion` by the engine's plain formula.
- **When it most likely leaves and comes** (`vehicle_map/likely.rs`): forecasts lean to one side. `likely` has the line's `category`, and `basis`, `observedSeq`, `observedKind`, `dep` and `onward` (`forecast_dep` of the vehicle and of its next hop) by the names of the engine's `Vehicle`. Leave it out for the trains of the
  journey under way: their times are the ones that all else says of that journey.
- **Where it stands**: a train with its middle at the stop, a tram with its cab at its mark (`marks`: at `from`, `to` and the stop after it).

#### Coaches in space

[`kante-coach`](../engine/rust/crates/coach/src/lib.rs) says how the parts of a vehicle stand, for the flat map's bodies and for every 3D view. A host asks its fleet, or `{"vehicle-map": {"coaches": …}}` for one that is in no fleet (then the row brings `make`, `mode` and `cars`):

`coaches: {zero, zoom, scale, rows: [{id, seas, roped, marked, up, scale}]}`

| | |
| --- | --- |
| `zero` | The place from which the answer is measured, in metres: x to the east, y to the north, z above the sea. `null`: only the heights are wanted, for a map seen from above |
| `zoom`, `scale` | The camera's zoom and points a metre (of a row: where it is). From further away vehicles are drawn wider, but not into the next track or lane |
| `seas` | How high the land, bridge, tunnel or rope is under the rear and the front of each part, `null` where the host does not know. Left out: the map lies flat |
| `roped` | Those heights are the floor of a cabin under its rope |
| `marked` | It is looked at: it has its doors from near by |
| `up` | Whether its track goes uphill here, where the host has a survey that says so |

There is an answer for each row, `null` for one the fleet does not have:

| | |
| --- | --- |
| `coaches` | The parts that are seen, the rear one first: `part`, `rear` and `front` (the middle of its floor), `width`, `height`, `car` (its number in `vehicles.json`, -1 for a plain shape), `flags`, `link` (metres to the next part if one can walk on into it, else 0) and `doors` (metres from its rear) |
| `flags` | 1 a cab in front, 2 a cab behind, 4 a round mark as its way is not known, 32 the model looks back, 128 the last part, 512 it hangs in the air and has no shade. The other bits are the host's |
| `joint` of a part | The rubber to the next one: `width`, `height`, its `rear` told from this part's front and its `front` from the next part's rear. So it goes along with whatever a host moves |
| `bar` | From the roof of a plain cabin to its rope |
| `seas` | The heights of all parts as they are drawn: what hangs is level |

On a slope each part and each gap has its real length, from the middle one on. A funicular's car looks uphill, also where its track is nearly level for a while: the fleet remembers it.

The host still has: the heights themselves, how soft one goes into a tunnel (`gone`), colours, who steps back, the models and their levels, and depth.

### Buses on their roads

The local engine's way for a bus runs along the middle of a street, some metres off the one the map draws. [`roads`](../engine/rust/crates/rules/src/vehicle_map/roads.rs) lays it on the map's own road, on the right-hand lane, and knows which of its places are on a bridge or in a tunnel. Rust chooses the tiles, reads them, matches the way and smooths it. A host only brings files and gives it a thread, with the generated `RoadsWire` client:

1. While buses are drawn, about twice a second, it asks `tiles` with what it shows and gets the files to bring (`ask`). It answers each with `file` (base64; empty: there is no such tile) or `failed`. One marked `local` is only looked for on the device.
2. It says `roads` in `place` or `frame`. When the answer has `lay`, it asks `tiles` once more, as another bus may have come into view, and then `lay` away from its frames, until that answers `false`.
3. `line` gives the way a row lies on, with `levels` (0 in the open, 1 in a tunnel, 2 on a bridge), for a host that draws heights itself.

What may be loaded is decided in Rust, from what the host says of its view:

| The host says | Then |
| --- | --- |
| `loads`: its map loads these tiles itself (the flat maps, the iPhone's 3D view) | Nothing is loaded. They are looked for on the device, where the map puts them: four times in 1.5 s, then ever more rarely |
| not `loads` (a view with a ground of its own) | The tiles that buses in view need are loaded, the nearest 6 of a view at most |
| `dear`: offline, Low Data Mode or Data Saver | Only what is on the device |
| `all`: it reads more in them than the roads of buses (no app does now) | All in view, and a tenth round it, are asked for: from the browser's cache where the map had them |

An address is that of any tile of the map. One that is there or on its way is not asked for again, one that failed after 20 s, then 40, up to 640. On Android the same store also knows what the map just failed to load.

A bus that is not drawn yet waits for its road, 2.5 s at most, and not at all if none of its tiles is on its way. While it is on screen its line stays as it is: one that appeared without its road goes on as it was sent, also after the next stop, and goes over to the roads once it is out of sight. So two buses in one street may drive on lines a few metres apart. Where the next way after a stop has no known road, or the other way round, the line begins where the last one ended and goes over by 4 cm in a metre: a bus moves aside only as it drives. Without tiles, or where no road fits, a bus goes along the way as it was sent.

A host that reads the files in another process has a second instance of the rules there, as the web's worker does: `want`, `there`, `open`, `match` and `take` are the same steps between the two (`apps/web/src/roads.ts`).

### Trains on their tracks

A host with the survey (`rails.bin`, `platform-tracks.bin` and `rail-speeds.bin`) opens all three with `load` and keeps the numbers it gets. Without the last one a train runs as on most lines. It may `release` the survey (`id`) and the `platforms` while nobody looks, and hands the session back when it loads them again. All else is [one rule](../engine/rust/crates/rules/src/railway/placement.rs), and the clients for it are made (`RailWire`, `OwnWire`):

| Ask | |
| --- | --- |
| `place` | The vehicles of an answer (`rows`) by the names of the fleet's record, their ways as the engine encoded them (`path`, `start`, `end`). For each: `behind`, `way`, `onward` and `point`, to go into the record in place of its own, without `raw`. `null`: it stays as it was sent. Handles before `oldest` hold no more |
| `lay` of `own` | The hops told to the rules of the [vehicle someone sits in](own-vehicle.md), with their `survey`. `linked`: they follow each other, as those of a plan. `berths`: the session of `assign`, for a host that has another one for that |
| `ridden` of `own` | A piece that `geometry` gave back, as the fleet's record takes it: the same track with the same `key` and `laid` as from `place`. `null`: it has no survey |

A host that loads the survey in tiles takes another `session` with each other survey, and asks `lay` again: what lies beyond the tiles stays as it was sent until then.

Which platform track a train has, what was laid before and when it is forgotten are not the host's to know. Android does it so (`map/RailWays.kt`). The iPhone and the website lay their ways with `vehicles` and keep them themselves. Where the survey is in a worker, `own` of `railway` is the same question as `lay`.

### Station files and transfers

A host reads a station file as text and passes it to the `station` rule with its format: `model`, `solid`, `layout` (one station of a compact pack) or `payload` (an index script). Rust strips the script assignment without evaluating it, applies defaults, checks every index and coordinate and returns one canonical JSON record. A file that fails the check is refused as a whole. The apps only map the record to their own drawing types. In Swift these are `Codable`.

The record also has what every app used to work out by itself: metres over the street for each level (`heights`), the floor each track lies at (`tracks[].level`), the floors one can choose from (`offered`), the number shown for a level (`levels[].number`) and, for a measured plan without a model, the street's height above the sea (`street`).

`ways.load` opens a station and returns a handle. It takes the two published files as text, a station of a compact pack (`layout` and `key`) or a record made in the app. The same content always has the same handle, valid until the app ends. Routes, sector times, entrances, closures and announcements for a day, the filter of the indoor position and the matching of signs all ask by that handle, so nothing is parsed or sent twice. A level that comes from the timetable or a sign is a number, not a floor of the model. `floors` finds the floor for a number and a place. The host supplies the day, the traveller's settings and points in the station's own metres.

For a transfer the host sends what it observed at each end: the timetable platform, the mapped edge, the position and its precision, and the street point outside. Rust picks the station graph and both endpoints. Bays without a number, open doors and the point where a street joins the walkway are matched by the [loaded station](../engine/rust/crates/ways/src/access.rs). The host still asks its local engine for the street part and says it in words.

A platform can be missing from a model. The host then sends its position as `xy` too, and a timed walk accepts the answer only if that position is exact (`at`). The way inside ends short of the platform (`fromStop` or `toStop` is empty). `StationWire.link` says whether the local engine has to add the street part. Without that part the engine's own walk stands.

A station that has only a layout has no ways. `StationWire.journey` cuts the journey's own walk to the layout and returns it as a route with its directions. All three apps offer it for walks and changes at such a station, and for a walk from the traveller's position to a platform nearby.

Levels are corrected once, in the engine's answers (`mapped_level`). The published planner files and the server have no part in it: the server offers only metadata and train formations, so an app with an older engine cannot get a level that was corrected already. A walk that an app measures in a model has the numbers on the signs as well, not the model's own floors.

The opened station also places vehicles. `ways.ask` takes `train` (a platform with its coaches or sectors), `vehicle` (a tram or bus at its stop) or `usual` (the rail ends of a way and the platforms where a train is drawn). With `approx` a train without sectors in the survey is laid along its platform's track. That place is only drawn: no door is planned from it. `StationWire.heading` says which way a ride faces at a stop, and `StationWire.shared` whether both vehicles of a change stand at one place. The three apps no longer filter tracks and sectors or keep vehicle lengths.

`doors` finds the best doors for a walk. An end of it can be a train: its stop and the doors of each coach in question. The answer has the shortest walk between each two coaches with the doors it takes, and which two are best of all. A walk that breaks a preference comes after all that keep them, and a door that cannot be reached has no walk. With `exact` a door counts only when the way ends right at it, not merely in its sector. The Android board asks for the doors of the recommended coaches where you board a train without a journey, and keeps their sector when there is no walk to any of them.

`StationWire.ride` answers for a whole ride in one question: [which coach to take and by which doors](../engine/rust/crates/rules/src/ways/ride.rs). The host sends the class and preferences and all trains with only a change between them, in order. For each train it sends the formation as the engine has it, or none, whether it is one trip from end to end, and both ends: the opened station, the platform, the timetable's sectors and the place the walk there comes from or goes to. The host looks up the formations. Rust adds up the walks to the first train, at every change and from the last one. The answer has for each train what to show where you `board` and where you `alight`: the coach, its door, the walk's seconds and which walks counted, or why there is no coach to suggest. Where you board it is then the `nearest` door, with the way the train has to be laid (`lay`) if its coaches are not known. Hosts ask again when a formation comes late, aim the walk at the door and mark the coach. A sector the traveller chose stays. All three apps are tested with the [same rides](../shared/fixtures/coach-plans.json).

A new platform needs a file reader, the generated `StationWire` client and drawing types. It does not need a parser, a table of floor numbers, closure dates or endpoint rules. What stays in each app is reading and keeping the files, the projection between the map and the station's metres, sensors, drawing, and the geometry that snaps a live position to the walk (`StationProgress` on iOS).

### Crossing the boundary

Each window supplies its own state to the [application reducer](../engine/rust/crates/rules/src/application.rs). It returns the new state and ordered actions to execute. Rust decides whether to close a screen or restore a viewport. The host maps an ID to a real screen or camera and performs the action. Only the host knows which native views still exist. The same user can have several windows.

The [application generator](../tools/application-bindings.mts) reads Rust schemas for navigation, location and history. The [workflow generator](../tools/workflow-bindings.mts) produces typed Swift, Kotlin and TypeScript clients for planning, joining a trip, journey timelines, live journeys, station identity and vehicle feeds. A new client [tells the rules a journey and shows the steps it gets](#the-steps-of-a-journey). Live times come [into the journey itself](#a-journey-and-its-live-times). Rust chooses the exact journey version when older and incoming rows have the same ID. The clients apply those indexes to their original payloads.

The engine uses protobuf. A clean `npm ci` generates the web protobuf client and the Apple build generates its own Swift client. Mesh batches use a packed binary interface. Many other rules still use handwritten JSON adapters. Hosts decode the transport and act on Rust decisions. External records, unavailable libraries, cancelled requests and storage failures need explicit handling.

Run `npm run shared` after changing a contract. The [boundary check](../tools/check-rust-boundary.mts) checks handwritten calls against [per-file counts](../tools/rust-boundary.txt). After deleting adapters, lower those counts with `node tools/check-rust-boundary.mts --shrink`. This check uses TypeScript symbols and Swift and Kotlin source scans. It cannot detect every change to the meaning of an existing call.

## Why the rewrite is difficult

The baseline at `9f50fd122` contained 469,459 lines across the three client source trees, excluding generated directories. That includes UI, data and comments. The rewrite reuses the existing routing algorithms, data builders and rendering systems. Retired server requests have no compatibility route. Readers operate on current records. Saved places and search history that are not in the current format are discarded: they are not shown, and the next change writes the list without them. An unreadable saved journey may be hidden but is preserved on disk, and editing its damaged container can fail. In particular, Android trips without a save time cannot be listed as current bookmarks.

A single journey can outlive the screen, lose its network, resume from a saved snapshot, receive a late platform change and trigger an OS alarm. Only a matching request ID may settle an outstanding planner operation. A fresh network connection cannot grant permission to send a saved location. A previous walk cannot justify an exact transfer margin after its endpoints move.

The host still owns asynchronous resources. In particular, the browser can show a screen before WebAssembly loads and a phone can lose its engine under memory pressure. Edits that require validation must preserve the original records when rules are unavailable. History deletion and opting out need to work independently. Resetting preferences preserves an existing history opt-out and turns fare tracking off. Imported GPX tracks stay on the device even when elevations are missing.

## Device and server responsibilities

The [schema](../engine/proto/kante/v1/engine.proto) separates two network methods from twelve in-process methods. The server registers only `GetMeta` and `GetFormation`. It also serves release files, common live overlays, web assets and link previews. It handles upstream credentials, matches live reports to the timetable and rate-limits requests. A release builder still needs the full search index, footpaths, station models, doors and street graph. A running server loads the timetable and packed metadata without those query indexes.

The [Rust session](../engine/rust/crates/client/src/session.rs) owns the timetable, queue, release check and live overlay. Search tries an exact suggestion page and then local text shards. Category search requires all relevant tiles. The client polls a common feed and computes the requested vehicle view locally. Refresh keeps the last observations for unmatched legs and updates the others. Both vehicle positions and ride refresh require live data. The phone widgets display the last available board snapshot, which can be stale.

A question downloads the geographic files it misses. A tile URL can reveal an area, and an exact suggestion page can reveal a set of possible prefixes. Where a file cannot be had, a plan has explicitly estimated walks and any other question no answer. A cold device without a timetable must download one before it can plan. A server outage on first launch and a storage or memory refusal can therefore make transit unavailable.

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
| Live vehicle overlay | iOS started on. Android started off. The web appearance could change the setting. | Use the Rust default on first use and preserve saved choices. |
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
| Indoor tracking after leaving the station view | Can continue live walking guidance | Stops sensors immediately and discards parked state when the activity stops | Releases the station when the page closes |
| Camera signs | Live camera input | Requires native confirmation for camera handoff | Live camera input |

Sensor permissions, background execution and camera confirmation still depend on platform capabilities.

## The 3D station viewer

The [viewer](../engine/rust/crates/station/src/architecture/viewer/mod.rs) says what there is to draw of a station by itself. Only the map's engine asks it, and shows it through [its channels](map-engine.md#one-station-by-itself): an app hands over the way, the trains and what is tapped, and needs nothing of this section. It keeps nothing between two questions but the [open stations](../engine/rust/crates/station/src/library.rs), so several views can be made at once.

| Rule | |
| --- | --- |
| [`World::scene`](../engine/rust/crates/station/src/architecture/viewer/world.rs) | The station for a way, or whole with `buildings` round it: triangles by material, labels, floors in focus, its box and the walked line. It needs every colour in `COLOURS` |
| [`route::Line`](../engine/rust/crates/station/src/architecture/viewer/route.rs) | The way as drawn: a tube from above, a line on the floor in first person, with one step marked and the last metres into an open coach door |
| [`Train`](../engine/rust/crates/station/src/architecture/viewer/train.rs), [`cabin`](../engine/rust/crates/station/src/architecture/viewer/car.rs) | A train at its platform and the inside of a lift |
| [`Path::frames`](../engine/rust/crates/station/src/architecture/viewer/walk.rs) | When each step starts and ends, and 15 poses a second with where one looks. `seek`: the time at a distance along the way |
| `Look` | The next view direction: smooth turning, at most 20° up or down, or along the platform |
| [`Frame`, `Cut`](../engine/rust/crates/station/src/architecture/viewer/camera.rs) | A camera that fits points into the free part of the screen, and the holes that keep the way visible |
| [`Labels`](../engine/rust/crates/station/src/architecture/viewer/labels.rs) | Which names are shown in the current view, and where: how much each matters, how many there is room for, from how far one is of use, which floors are named, what a wall hides in first person, and how they keep clear of each other, of the ends of the way and of the app's controls |

A floor has an internal level and the number its signs show (`levels[].number`). An app shows only the second: platform 31 in Zürich is on −4 of the signs. `identity.floorNumbers` gives it for any level, also for a place on the stairs between two floors.

## The level map

The [levels of a station on the map](../engine/rust/crates/station/src/architecture/levels/mod.rs) are made by [`Levels::of`](../engine/rust/crates/station/src/architecture/levels/mod.rs): the floors one can look at with their triangles, outlines and signs, and pictures of where each of them is. Only the [map's engine](map-engine.md) asks for them, on a thread for jobs, and keeps what is made as a file. An app says which level was tapped and what the traveller does; it knows nothing of what follows.

| Rule | |
| --- | --- |
| [`Sea`](../engine/rust/crates/station/src/architecture/levels/place.rs) | How high the station's level 0 is, from the heights of the land at its tracks and doors |
| `Near` | Whether to make the station under the map ready, keep the open one or change over |
| `Standing::board` | The level of a platform or a stop |
| [`Here`](../engine/rust/crates/station/src/architecture/levels/guide.rs) | A walk's part in the station by its levels |
| `State::follow`, `State::choose` | The level to show, for what the traveller does now or has tapped, and the one they are on |

A corner has 16 bytes: x, y, z in 1/32 m, a tone, a normal and two texture coordinates. A picture of the masks has one byte for each cell of the grid: 128 at the edge, 127 more for 6 m inwards.

### What is seen on an open level

[`sight.rs`](../engine/rust/crates/station/src/architecture/levels/sight.rs) decides which vehicles are on the level that is looked at. A vehicle is on one level with all of it: that of the track most of its parts are on, or the one it is coming to under the ground. A tram or a bus has no track among the station's. In the tilted view its height tells the level, on the flat map its nearest stop does. A vehicle goes over from one level to the other in 0.45 s.

## Remaining boundaries and release checks

- Hosts retain UI, lifecycle, sensor capture, platform permissions, widgets, map projection, storage and link integration. They report failed calls, preserve unrelated records and release session handles. Screen controllers still coordinate async work, retain journey payloads and own presentation state. The browser refreshes stored views on the first successful rules load, even if earlier downloads failed. All three adapters delete a bookmark by ID so a temporary clock change cannot discard a second, hidden bookmark.
- The [planner replay](../shared/plan-flow.json) exercises the same 18 events through each host adapter, including cancellation, restoration and a late page after a retry. The 36 [journey examples](../shared/example-trips/README.md) cover common outputs. They do not cover every edit, an OS killing a background task, clock changes, corrupted user stores, device performance or upgrades from every installed version.
- Compare two packed releases using [two.mjs](../engine/client/two.mjs) with a fixed live snapshot. Measure cold and warm latency, bytes transferred, peak client memory, pack time, release size, missing tiles and server CPU. Fixture tests cannot establish national coverage or production resource savings.

## Reproducing the checks

From the repository root, run `npm run check` for generated contracts and TypeScript, then `npm test` to exercise the adapters against the compiled WebAssembly rules. The test runner builds one rules file for the run. The [indoor simulation](indoor-positioning.md) runs 18 Bern scenarios with eight seeds each, once with the live stair model and once with historical simulator settings. A disturbed compass without a gyro remains a weak case. No real-world accuracy follows from these simulations.

Inside `engine/rust`, run `cargo test --workspace --locked`, `cargo test -p kante-rules --features bindings --locked` and `cargo clippy --workspace --locked -- -D warnings`. Android JVM tests use the same Rust dispatcher through a local test executable. Building an Android package also requires the [native libraries](../apps/android/README.md). The host tests cannot prove that every packaged ABI loads on a phone.

In a local production build after separating the worker exports, the rules module was 6,293,080 bytes and the full client was 6,728,296 bytes. Compressing each file separately with gzip yielded 1,977,265 and 3,779,826 bytes respectively. These figures exclude timetable data, other assets and HTTP overhead. Actual transfers depend on server compression and caching.

## Search evidence

The [offline evaluation](../tools/search-eval/README.md) covers name searches, public map selections, reverse lookups and Liechtenstein. Historical replays compare the ranking of saved results. They can include old external responses and queries with a map bias. They cannot measure current coverage of the packed local index. Repeat the corpus against a current pack before claiming equivalent recall or latency.
