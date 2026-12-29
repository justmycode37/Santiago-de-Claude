# Logic that is written three times

The Rust engine plans journeys on the server and on each device. The [local rules](../engine/rust/crates/rules/README.md)
also run without a timetable. They take input from native code and return decisions to the screen. The
[example trips](../shared/example-trips/README.md) check how the apps present the same result.

The table records the original scope. Line counts are from 28 December 2026, before the following moves.

| What | Website | iPhone | Android |
| --- | --- | --- | --- |
| **What a trip says**: times, delay, cancelled, stop left out, platform changed, changes and time to spare, "leave in", notes | 1700: `sheet-content`, `journey-steps`, `journey-notes` (`apps/web/src/app`) | 2100: `JourneySheet`, `JourneySteps`, `JourneyModel`, `JourneyList`, `JourneyNotes` | 800 beside the screens: `JourneyModel`, `JourneyAlerts`, `JourneyPlanning`, `PlanLive`; the rest is inside `JourneyResults`, `JourneyDetails`, `RideBlock`, `WalkBlock` (5300) |
| **Prices**: which ticket or travelcard is cheapest. Done: written once in Rust, asked by all three on the device ([fares.md](fares.md)). Left are the words, the storage and the requests | `extensions/fares`, `fare-rules`, `pricing-history` | `FareRecommender`, `FareStore`, `FareQuote` | `FareOptimizer`, `JourneyFare`, `FareModels`, `FareHistoryStore` |
| **The link of a trip** and how a ride is named. Done: written once in Rust, asked by all three on the device ([shared-trips.md](shared-trips.md)). Left are the names of the ends and the words | `shared-journey`, `journey-nav` | `SharedJourney` | `JourneySharing` |
| **Device or server**. The [response decision](../engine/client/README.md#who-answers) runs locally in Rust. The apps own transport and cancellation. | `engine-rpc` | `EngineSides` | `EngineSides` |
| **Ways through stations**. The graph search, boarding-point changes, measured transfer limits and the line that is walked are in `kante-ways`. Only the iPhone gives it the floors for that line (`floor`); the others have the graph's | 1060: `station-route` | 2000: `StationRouter…` (six files) | 2000: `StationRouter`, `transfers/` |
| **Search**. Local Rust ranks public results and mixes in personal rows by index | 540: `search-places`, `search-history` | 1100: `SearchRank`, `SearchSession`, `SearchHistory` | 920: `SearchRank`, `Search` |
| **AR camera**: which stop a sign names, which departure a vehicle's display shows, following a vehicle in the picture, what to say about it. Not the camera, the reading of text or the models. Matching and following across pictures run in Rust ([ar-matching.md](ar-matching.md)). Boarding decisions remain in the apps | 3200: `stopvision`, `artrack`, `signloc` | 3100: `AR/Model`, of it `VehicleTracker`, `ScanSession`, `VehicleDecision` 1500 | 1200: `StopReader`, `VehicleDisplay`, `VehicleTracker`, `CameraGuidance`, `StopReferences`, `CameraGeometry` |
| **Live guidance**. Rust recognises rides, ranks nearby trips and decides when to reroute a walk. Each app tracks progress. The native apps schedule reminders. | 1200: `tracking`, `live-line`, `ride-detect`, `walk-reroute` | 2100: `TripFollower`, `Guidance`, `RideDetect`, `TripReminders`, `WalkReroute` | 3200: `Follow`, `FollowGuidance`, `TripModel`, `Tracker`, `RideDetect`, `Progress`, `WalkReroute`, `FollowText`, `FollowAlarm` |

## What runs where

1. **What a trip says.** Most differences between the apps are here (`shared/example-trips/known-differences.json`), it is the part everybody reads, and the
   examples can check the move. The engine sends with each trip: when to leave and arrive as shown, whether it can still be made and if not why, and for each
   change how tight it is, also for a trip that is already open, with the newest live data. The words and their translations stay in the apps.
   Done since 28 December 2026: `Journey.said` with every trip planned, `Refresh` for one that is open ([journeys.md](journeys.md), "The engine says it"). The
   website (`said.ts`), the iPhone app (`JourneySaid.swift`) and Android (`JourneySaid.kt`) read it and have no such rules of their own any more, but for what the table below names. Of a change nothing is said of,
   such as for the second after one has taken another train, they say no more than that it is tight. Joined journeys and saved cards use the same answer, including the time to walk between rides. What an
   app still works out:

   | What stays | For what | Until |
   | --- | --- | --- |
   | Android `Journey.cancelled` and `leftOut` | read off the rides as the engine's trips have them, not worked out: the screens name the ride and the stop too | stays |
   | Android `isPlatformChanged` | the planned platform against the one now, by the engine's rule. The departures, a vehicle's own stops and those one only passes need it too: of them no trip says anything | the engine says it of every stop |
   | Website `lateMin`, iPhone and Android `lateMinutes` | the minutes beside any stop: two times shown, one less the other. The engine says it only of where one gets on and off | stays |
2. **Prices.** Done on 28 December 2026. What somebody has travelled stays on the phone: small rules like these are asked through a door of their own, without the engine's files
   and without a server ([rules](../engine/rust/crates/rules/README.md)).
3. **Ways through stations.** The app supplies a station model, endpoints and walking preferences. Rust caches the graph and
   finds the way through it. The app draws the line and gives directions in the chosen language. The timetable still plans
   with its own walks. For a measured walk, Rust applies the limits in `SaidChange` to the new duration and any later observation.
   The server checks changes between known train platforms against the station graph when answering a plan.
   The search itself still uses timetable walks. Refresh keeps the measurement only while the two platforms still match.
4. **Search.** The engine ranks the public matches. The local rules combine them with saved places and recent searches.
   The response contains indices so the apps can keep the original records and actions. GPS and saved pins keep local labels.
   Stored cards no longer cause remote identity lookups. Category searches around a private point use local places.
5. **Live guidance.** The [ride rules](../engine/rust/crates/rules/src/ride.rs) match recent fixes against planned and
   nearby trips. The apps keep the fixes, candidate trips and confirmation between calls. Only the local engine looks up
   vehicles and trips selected by position. For walking, Rust keeps track of repeated fixes, uncertainty and time since the last reroute, and rejects replies
   for the wrong walk. The app still measures distance to the line, obtains fixes and requests a new walk. Keeping coordinates
   out of all those transport requests is tracked in #778.
   Saved journey cards ask for all rides and walks together. The same Rust answer supplies delays, cancellations and
   changes to all three apps. A replacement timetable must match the requested rides exactly. The apps still track
   which rides have new observations and when to retry a missing update.
6. **AR camera.** `kante-sight` matches signs and displays, follows detections across frames and connects delayed text reads to
   the right vehicle. The [recordings](../shared/ar-cases/README.md) exercise the same Rust code for all three apps.
   Capture, text recognition, sensors, drawing and the final boarding decision stay in the apps.
7. **3D geometry.** The station renderers separately turn levels, slabs, holes and rooms into meshes. The Bern trial (#785)
   compares the same inputs, vertex order, colours, outlines, rendered views, build times and memory before switching any renderer.
   The camera, materials and drawing belong to the app.
