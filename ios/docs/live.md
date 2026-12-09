# Live vehicles and following a journey

The native port of the web app's live vehicles, live tracking and "already on board" (`src/app/live-vehicles.ts`, `tracking.ts`,
`walk-reroute.ts`, `ride-detect.ts`, `follow-cam.ts`, `gps-filter.ts`). The web app is the spec; the numbers (thresholds, paces,
tolerances) are the web's, named alike in the Swift tuning enums. Everything here is in `Santiago/Live/`, the layers in
`Santiago/Map/Layers/LiveVehiclesLayer.swift`.

## Layout

- `Live/Model/`: pure, `nonisolated`, tested on macOS (`scripts/test-logic.sh`): `LiveGeo`, `GPSFilter` (+ course), `VehicleMotion`,
  `RideDetect`, `TripPlan`, `TripTracker`, `TripVehicle`, `TripStatus`, `WalkReroute`, `FollowCam`, `OnboardModel`, `LiveText`.
- `LiveVehiclesStore`, `TrackingStore`, `OnboardStore`: `@Observable`, owned by `LiveStores` (`.liveStores(app)` in `SantiagoApp`).
- Screens: `VehicleCardScreen`, `TrackingScreen`, `OnboardCard` (at the top of the journeys).

## Live vehicles

From the zoom where the map is about 4 km across, with Settings → Live vehicles on: `StreamVehicles` for the visible box (padded,
at most 120 km across), polled as `Vehicles` every 15 s while the stream is down (it is asked again with a back-off, and counts as
broken after 40 s without an answer). At most 250 are kept and 160 drawn, the nearest the middle. Each is moved on every 0.2 s
along its hop's `HopWay` (precision 5): never back, speeding up and braking as the engine's `motion` says, caught up at most twice as
fast; dimmed after 45 s without an answer, dropped after 120 s. A dot in the line's operator colour with an arrow for its heading
(turned with the map); the label from about zoom 16. A tap opens its card: line, where it goes, how late and how sure that is
(`LiveText.honesty`), the next stops from `GetTrip` (every 30 s), Follow, "I'm on this".

## Following a journey (Start)

`TrackingStore` copies the journey as a `TripPlan` (steps with lines, stops, km, times) and then, until Stop:

- every GPS fix (all of them, not the latest the view sees: `LocationService.onFix`) goes through the `GpsFilter`, is snapped onto the
  trip by `TripTracker` (forward only, not boarding before the vehicle has left, within the reach of the pace of the step, a far
  place only after three fixes agree), and says: on the route, off it (two fixes in a row, three on coarse GPS), a ride missed,
  arrived (for good);
- the rides' trips are asked for with `GetTrip` every 30 s (`FetchedTrip`): live times, platform changes, cancellations, and where the
  vehicle is (`TripVehicle`: the engine's position moved on to now, else the live stop times); this replaces re-planning every 30 s;
- `TripStatus` says it: "120 m to Platform 7 · S1 in 4 min", "S1 Next stop: Bern · get off", "Off the route · 80 m away",
  "Missed S1? It left at 12:04", "Not enough time to change", "You have arrived", with the delay, a platform change and whether to
  hurry. Once each, on getting off (as the status line says: your stop is the next one), a missed ride, off the route and arriving:
  a haptic buzz while the app is on screen, a local notification (`TrackNotifier`, permission asked when a trip is first followed)
  when it is in the background, where a buzz does nothing. The web has no notifications; this is the native app's way of being
  heard with the phone in a pocket. The notification asks for the time-sensitive level, which iOS honours only with the Time
  Sensitive Notifications capability added to the app in Xcode; without it, it is an ordinary notification;
- a walk the traveller has left is asked for again from where they are with `PlanWalk` (`WalkReroute`: the fixes off the way are
  made sure of, at the web's confirm counts; the heading of the GPS course goes with it; within the time until the ride leaves) and the
  new way replaces the step's line; it is drawn solid in sun over the planned one;
- the vehicles of the next two rides are on the map at any zoom (the others are not), the one you are on ringed;
- the map follows you: tilted 45°, ahead of you, turned the way you face (on foot the compass drawn towards the walking direction,
  on a ride the way the line goes), nearer on foot than on a ride; the camera moves only when the direction has changed beyond a dead
  band. Moving the map yourself stops it; **Back to where you are** takes it again.

Background: `UIBackgroundModes` has `location`, and `allowsBackgroundLocationUpdates` (with the blue bar, no automatic pausing,
navigation activity type) is on **only while a trip is followed**; the screen stays awake (`isIdleTimerDisabled`) meanwhile. Both are
undone on Stop and when the screen is left.

## Already on board

The card at the top of the journeys (when the trip starts where you are, now, and has an end): the vehicles around you
(`Vehicles`, a box of 3 to 8 km by your speed, the nearest twelve, plus the trips `Identify` names for where you are and the way you face) and their trips (`GetTrip`) are ranked by `RideDetect.rank` on the
last two and a half minutes of fixes (`LocationService.recentFixes`): moving with you first, then by how near and whether it goes
your way. Pick yours or "I'm walking"; the journey from on board it is `PlanRequest.onboard` (from the stop ahead while the vehicle
has still to get there), kept when its first ride is that trip and gets off ahead of you. It opens like any journey, so Start follows
it.

## Not ported

- `Due` is not used: the web's tracking does not use it either (the departures screen's feature).
- The web's automatic "another vehicle than planned" prompt while tracking (`pill.ts checkRide`) is not wired: `RideDetect.decide` and
  `confirm` are ported and tested, but only the asked flow (`OnboardCard`, "I'm on this") uses ranking.
- Guessed stretches of a walk (`walkedKmIn`) and the station models' ways; the tracking's time estimates for a rerouted final walk.
- Not run on a device or the simulator (no simulator runtime here): checked by `scripts/typecheck.sh` and the logic tests.
