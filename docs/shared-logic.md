# Logic that is written three times

One Rust engine (`engine/rust`) plans the trips and chooses which are shown. What the apps make of its answers is still written three times: in TypeScript
(`apps/web/src/`), Swift (`apps/ios/`) and Kotlin (`apps/android/`). This page says what that is, how big it is, and in which order it should move into the engine. The first step is
under way. The [example trips](../shared/example-trips/README.md) hold the first row of the table together until then.

Sizes are lines of code on 28 December 2026, whole files, without screens and tests. They show the order of magnitude, not the work: some files hold more than the
logic named here.

| What | Website | iPhone | Android |
| --- | --- | --- | --- |
| **What a trip says**: times, delay, cancelled, stop left out, platform changed, changes and time to spare, "leave in", notes | 1700: `sheet-content`, `journey-steps`, `journey-notes` (`apps/web/src/app`) | 2100: `JourneySheet`, `JourneySteps`, `JourneyModel`, `JourneyList`, `JourneyNotes` | 800 beside the screens: `JourneyModel`, `JourneyAlerts`, `JourneyPlanning`, `PlanLive`; the rest is inside `JourneyResults`, `JourneyDetails`, `RideBlock`, `WalkBlock` (5300) |
| **Choosing for an old server** that does not send "choice" | 80: `choose-here` | part of `JourneyPlanning` (430) | part of `JourneyPlanning` (330) |
| **Prices**: which ticket or travelcard is cheapest. Written once in Rust ([fares.md](fares.md)), but no app uses it yet | 470: `extensions/fares`, `pricing-history` | 650: `FareRecommender`, `FareStore`, `FareQuote` | 2000: `FareOptimizer`, `JourneyFare`, `FareModels`, `FareHistoryStore` |
| **Ways through stations** and the time a change takes | 1060: `station-route` | 2000: `StationRouter…` (six files) | 2000: `StationRouter`, `transfers/` |
| **Search**: order of the results, saved and recent places among them | 540: `search-places`, `search-history` | 1100: `SearchRank`, `SearchSession`, `SearchHistory` | 920: `SearchRank`, `Search` |
| **AR camera**: which stop a sign names, which departure a vehicle's display shows, following a vehicle in the picture, what to say about it. Not the camera, the reading of text or the models | 4000: `stopvision`, `artrack`, `arcore`, `signloc` | 4500: `AR/Model`, of it `VehicleTracker`, `ScanSession`, `DisplayMatcher`, `VehicleDecision` 2500 | 1500: `StopReader`, `VehicleDisplay`, `VehicleTracker`, `CameraGuidance`, `StopReferences`, `TextMatching`, `CameraGeometry` |
| **Live guidance**: which train one is in, where one is on the trip, what to do next, when to remind, a new way when one walks off it | 1200: `tracking`, `live-line`, `ride-detect`, `trip-reminders`, `walk-reroute` | 2100: `TripFollower`, `Guidance`, `RideDetect`, `TripReminders`, `WalkReroute` | 3200: `Follow`, `FollowGuidance`, `TripModel`, `Tracker`, `RideDetect`, `Progress`, `WalkReroute`, `FollowText` |

## In which order

1. **What a trip says.** Most differences between the apps are here (`shared/example-trips/known-differences.json`), it is the part everybody reads, and the
   examples can check the move. The engine would send with each trip: when to leave and arrive as shown, whether it can still be made and if not why, and for each
   change how tight it is. It must also do so for a trip that is already open, with the newest live data: today `GetTrip` answers for one train, and each app puts the
   trains together again. The words and their translations stay in the apps.
   In the engine since 28 December 2026: `Journey.said` with every trip planned, `Refresh` for one that is open ([journeys.md](journeys.md), "The engine says it too"). The
   website (`said.ts`) and Android (`JourneySaid.kt`) read it since the same day; the iPhone app does not yet. The same rules stay in an app, for trips without `said`:

   | What stays | For what | Until |
   | --- | --- | --- |
   | Website: `isOff`, `skippedStop`, `isAsPlanned`, `lateMin` and the walks in `applyLiveTimes` | a server without "refresh" or `said` | every server in use sends them |
   | The same | trips put together in the website: what another person's trip becomes when one joins it (`join-trip.ts`) | the engine answers those too |
   | The same | another vehicle than planned, for the seconds until the engine has answered (`rideOn`) | stays, but it can be less |
   | Android: `isAsPlanned`, the first walk in `withFirstWalkMoved`, one `GetTrip` for each train | a server without "refresh" or `said` | every server in use sends them |
   | Website `spareOf`, Android `Transfer` and `StationPath.timed`: the time left at a change | ways the phone has measured itself, which the engine does not know | step 4 |
2. **Choosing for an old server.** Not to be moved but deleted, once every server in use sends "choice".
3. **Prices.** A calculation without live data or a screen, easy to test. It needs its own part in the schema, and what somebody has travelled should stay on the phone:
   either the engine on the phone works it out, or it is only sent what the question needs.
4. **Ways through stations.** The biggest gain in accuracy: the engine plans with its own walk, and the apps then measure another one, which is why a planned change can turn
   out "tight" ("Tight or missed" in [journeys.md](journeys.md)). It needs the station models in the engine's data, so it is the biggest step on the server's side.
5. **Search.** The engine already ranks what it finds. What is left is mixing in saved and recent places, which should not leave the phone.
6. **Live guidance.** Last: it runs every second with the phone's position, must work without a network and must not send where somebody is. It can only move once the
   engine runs inside all three apps, and then piece by piece: first which train one is in, then where one is on the trip.
7. **AR camera.** After live guidance, because it asks that what comes next on the trip, and because fewer people use it. The rules get text with its place in the
   picture and answer at once: they work several times a second and the pictures never leave the phone, so they can only run inside the app. They are easy to check: the
   iPhone app already replays what the website's rules answered (`ar-replays.json` and `scan-signs.json` in `apps/ios/SantiagoTests/Fixtures`). First matching a sign or a
   display to a stop or a departure, which needs nothing of a trip and could come earlier; then following a vehicle; last what is said. What stays in each app is the
   camera itself (on the iPhone 700 lines of 7700), reading the text, the models and the drawing.

Steps 3, 5, 6 and 7 depend on the engine running on the device. Steps 1, 2 and 4 do not. So before step 6 every app has to be built with the engine's library: the iPhone
app is still built without it where nobody has run `apps/ios/scripts/build-engine.sh`, and Android has none on phones of 32 bits.
