# Logic that is written three times

One Rust engine (`engine/rust`) plans the trips and chooses which are shown. What the apps make of its answers is, but for the first row of the table, still written three times: in TypeScript
(`apps/web/src/`), Swift (`apps/ios/`) and Kotlin (`apps/android/`). This page says what that is, how big it is, and in which order it should move into the engine. The first step is
done. The [example trips](../shared/example-trips/README.md) hold the first row of the table together.

Sizes are lines of code on 28 December 2026, whole files, without screens and tests. They show the order of magnitude, not the work: some files hold more than the
logic named here.

| What | Website | iPhone | Android |
| --- | --- | --- | --- |
| **What a trip says**: times, delay, cancelled, stop left out, platform changed, changes and time to spare, "leave in", notes | 1700: `sheet-content`, `journey-steps`, `journey-notes` (`apps/web/src/app`) | 2100: `JourneySheet`, `JourneySteps`, `JourneyModel`, `JourneyList`, `JourneyNotes` | 800 beside the screens: `JourneyModel`, `JourneyAlerts`, `JourneyPlanning`, `PlanLive`; the rest is inside `JourneyResults`, `JourneyDetails`, `RideBlock`, `WalkBlock` (5300) |
| **Prices**: which ticket or travelcard is cheapest. Done: written once in Rust, asked by all three on the device ([fares.md](fares.md)). Left are the words, the storage and the requests | `extensions/fares`, `fare-rules`, `pricing-history` | `FareRecommender`, `FareStore`, `FareQuote` | `FareOptimizer`, `JourneyFare`, `FareModels`, `FareHistoryStore` |
| **The link of a trip** and how a ride is named. Done: written once in Rust, asked by all three on the device ([shared-trips.md](shared-trips.md)). Left are the names of the ends and the words | `shared-journey`, `journey-nav` | `SharedJourney` | `JourneySharing` |
| **Device or server**. The [response decision](../engine/client/README.md#who-answers) runs locally in Rust. The apps own transport and cancellation. | `engine-rpc` | `EngineSides` | `EngineSides` |
| **Ways through stations** and the time a change takes | 1060: `station-route` | 2000: `StationRouter…` (six files) | 2000: `StationRouter`, `transfers/` |
| **Search**: order of the results, saved and recent places among them | 540: `search-places`, `search-history` | 1100: `SearchRank`, `SearchSession`, `SearchHistory` | 920: `SearchRank`, `Search` |
| **AR camera**: which stop a sign names, which departure a vehicle's display shows, following a vehicle in the picture, what to say about it. Not the camera, the reading of text or the models. The matching is written once and used by all three ([ar-matching.md](ar-matching.md)); what follows from several pictures, each app still says itself | 3200: `stopvision`, `artrack`, `signloc` | 3100: `AR/Model`, of it `VehicleTracker`, `ScanSession`, `VehicleDecision` 1500 | 1200: `StopReader`, `VehicleDisplay`, `VehicleTracker`, `CameraGuidance`, `StopReferences`, `CameraGeometry` |
| **Live guidance**: which train one is in, where one is on the trip, what to do next, when to remind, a new way when one walks off it | 1200: `tracking`, `live-line`, `ride-detect`, `trip-reminders`, `walk-reroute` | 2100: `TripFollower`, `Guidance`, `RideDetect`, `TripReminders`, `WalkReroute` | 3200: `Follow`, `FollowGuidance`, `TripModel`, `Tracker`, `RideDetect`, `Progress`, `WalkReroute`, `FollowText` |

## In which order

1. **What a trip says.** Most differences between the apps are here (`shared/example-trips/known-differences.json`), it is the part everybody reads, and the
   examples can check the move. The engine sends with each trip: when to leave and arrive as shown, whether it can still be made and if not why, and for each
   change how tight it is, also for a trip that is already open, with the newest live data. The words and their translations stay in the apps.
   Done since 28 December 2026: `Journey.said` with every trip planned, `Refresh` for one that is open ([journeys.md](journeys.md), "The engine says it"). The
   website (`said.ts`), the iPhone app (`JourneySaid.swift`) and Android (`JourneySaid.kt`) read it and have no such rules of their own any more, but for what the table below names. Of a change nothing is said of,
   such as for the second after one has taken another train, they say no more than that it is tight. A trip the app puts together itself (`join-trip.ts`, `JoinTrip.swift`) is asked of the engine too. What an
   app still works out:

   | What stays | For what | Until |
   | --- | --- | --- |
   | The time left at a change: website `spareOf` and `spareLevel`, iPhone `JourneyTimeline.spare(at:)` and `Spare.level`, Android `Transfer` and `StationPath.timed` | ways the phone has measured itself, or where one is: the engine does not know them, and for its own walks what it says is shown. Whether the change stands as planned is the engine's word | step 3 |
   | Android `Journey.cancelled` and `leftOut` | read off the rides as the engine's trips have them, not worked out: the screens name the ride and the stop too | stays |
   | iPhone `hasMovedPlatform` | not shown: whether a walk leads to another boarding point than it was planned to, so that the phone looks for the way again | step 3 |
   | A saved journey's card on the first page: website `now-saved-rules.ts`, iPhone `SavedCard.swift` | cancelled, a stop left out, a change that is missed (the next ride leaves before the other is there), off the trips themselves: only these are kept with it, no walks | it asks `Refresh` too |
   | Android `isPlatformChanged` | the planned platform against the one now, by the engine's rule. The departures, a vehicle's own stops and those one only passes need it too: of them no trip says anything | the engine says it of every stop |
   | Website `lateMin`, iPhone and Android `lateMinutes` | the minutes beside any stop: two times shown, one less the other. The engine says it only of where one gets on and off | stays |
2. **Prices.** Done on 28 December 2026. What somebody has travelled stays on the phone: small rules like these are asked through a door of their own, without the engine's files
   and without a server ([rules](../engine/rust/crates/rules/README.md)).
3. **Ways through stations.** The biggest gain in accuracy: the engine plans with its own walk, and the apps then measure another one, which is why a planned change can turn
   out "tight" ("Tight or missed" in [journeys.md](journeys.md)). It needs the station models in the engine's data, so it is the biggest step on the server's side.
4. **Search.** The engine already ranks what it finds. What is left is mixing in saved and recent places, which should not leave the phone.
5. **Live guidance.** Last: it runs every second with the phone's position, must work without a network and must not send where somebody is. It can only move once the
   engine runs inside all three apps, and then piece by piece: first which train one is in, then where one is on the trip.
6. **AR camera.** After live guidance, because it asks that what comes next on the trip, and because fewer people use it. The rules get text with its place in the
   picture and answer at once: they work several times a second and the pictures never leave the phone, so they can only run inside the app. They are easy to check: the
   iPhone app already replays what the website's rules answered ([`shared/ar-cases/`](../shared/ar-cases/README.md)). Matching a sign or a display to a stop or a
   departure needs nothing of a trip, so it came first: it is in `engine/rust/crates/sight` ([ar-matching.md](ar-matching.md)), and all three apps use it. Next comes
   following a vehicle; last what is said. What stays in each app is the
   camera itself (on the iPhone 700 lines of 7700), reading the text, the models and the drawing.

Steps 2, 4, 5 and 6 depend on the engine running on the device. Steps 1 and 3 do not. So before step 5 every app has to be built with the engine's library: the iPhone
app is still built without it where nobody has run `apps/ios/scripts/build-engine.sh`, and Android has none on phones of 32 bits.
