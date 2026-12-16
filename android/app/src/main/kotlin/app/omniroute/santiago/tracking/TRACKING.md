# Android tracking (package `app.omniroute.santiago.tracking`)

Ports of `src/app/tracking.ts`, `src/gps-filter.ts`, `src/app/walk-reroute.ts`, `src/app/ride-detect.ts`,
`src/app/pill.ts` (another vehicle than planned), `src/walk-pace.ts` and the reminder rules of
`src/app/trip-reminders.ts`. Everything runs on the main thread; the pure parts have JVM tests in `src/test`.

## What reads what

| File | Part |
| --- | --- |
| `GpsFilter.kt` | Coarse-fix filter (blend, gate, agree, gap). The tracker follows `filtered()`; ride detection and the pace meter read the phone's own fixes. |
| `OtherVehicle.kt` | `NearbyTrips` (Vehicles box, pick by way and heading, `candidateOf(Trip)`), `OtherVehicleDetector` (two answers 15 s apart, dismissed / failed trips, `sensible()`, `best()`). |
| `WalkPace.kt` | `PaceMeter` (fixes → walked stretches), `PaceBook` (day, s, m only; median by duration), `PaceStops` (slider hysteresis). |
| `FollowPrefs.kt` | `FollowPrefs`, `BackgroundMode`, `FollowPolicy`, `TimetableAlerts`. |
| `ForegroundLocation.kt` | The app's own location updates while on screen, when no service runs. |
| `Follow.kt` | Wiring: session, live loop, offer, preferences, pace, service policy. |

## Settings: `Follow.preferences(tripNotice, alightBuzz, autoSpeed, context = null)`

Call it at start and on every change (pass a `Context` at least once; it is kept for a service the system restarts).
Defaults when never called: `tripNotice` and `alightBuzz` on, `autoSpeed` off, as before.

* `tripNotice`: the trip as the ongoing notification, and the change alerts (off route, missed, cancelled, arrived).
* `alightBuzz`: the get-off buzz and its alert.
* `autoSpeed`: the walking pace is measured from the fixes; `Follow.onSpeed(kmh)` reports the usual pace once there
  are 3 stretches and 8 min of walking, again when it moves by more than 0.05 km/h, and once after start/restore/turning on.
  Map it with `Follow.presetFor(usualKmh, currentKmh, presets)`. Only day, seconds and metres are kept; turning it off deletes them.

### Foreground service and `tripNotice` off

Android needs a visible notification for as long as a foreground service runs, and an app cannot hide it. So the setting
decides what the service is for, not whether Android's rule holds:

| tripNotice | alightBuzz | Mode | What runs |
| --- | --- | --- | --- |
| on | any | `NOTICE` | Service; its notification is the live trip (unchanged). |
| off | on | `QUIET` | Service only for the get-off alert with the screen off; notification at lowest importance, secret on the lock screen, one fixed line "Following your trip" + Stop. No trip content, never updated, no change alerts. |
| off | off | `NONE` | **No foreground service.** GPS only while the app is on screen (`ForegroundLocation`, started and stopped by `Follow` itself); with the screen off the timetable places you. |

No location permission is `NONE` too. `FollowService` always calls `startForeground` first (also when it stops at once).
For `NONE` (and a service Android refused) the app can book the get-off alerts itself with `Follow.timetableAlerts()`
(`TimedAlert(id, atMs, title, body)`, 2 min before each ride still ahead reaches its stop; alightBuzz only): replace its
alarms when the app goes out of sight and when the live times change.

## Another vehicle than planned

While moving like a vehicle (RideDetect), the phone's fixes are matched against the planned rides. If a planned ride fits
(< 40 s), nothing more is asked. Otherwise `Vehicles` (box of 2 min travel, 0.9–3 km) and `GetTrip` (≤ 6 trips, cached
1 min, at most every 20 s, slower while nothing fits; only with the app on screen or the service on) give candidates. The
same trip named twice, ≥ 15 s of fixes apart, makes `Plan(onboard = trip, next stop)` to the destination; a sensible
answer (not 30 min later than the trip followed, no get-off-and-ride-back) becomes `FollowState.rideOffer`.

* `Follow.acceptRideOffer(context)` follows that journey (replaces the session). `Follow.dismissRideOffer()` leaves
  that vehicle alone for the rest of the trip. The offer lapses after 90 s without the fixes fitting its vehicle.
* No fit at all for 20 s still gives `FollowNotice.OTHER_VEHICLE` ("replan from here"), unless an offer is showing.
* `FollowSheet(..., onAcceptOffer = { Follow.acceptRideOffer(ctx) }, onDismissOffer = { Follow.dismissRideOffer() })`.

## Reliability changes

* `restore()` no longer drops a journey without times at once (only 6 h after it began); it kept `end = 0` before.
* A fix older than one already seen (a last-known location delivered late) is ignored; a zero `elapsedRealtimeNanos` counts as now.
* `FollowService` stops after `startForeground`, not before; `replanRequest()` falls back to the last fix when the state has no position.
* Words to translate (added to `FollowText.WORDS`): "Trip in the background", "Keeps your position for the stop alert while
  the screen is off", "Update route", "No", "Looks like you are on".

## Not covered

No device or emulator run: the service/notification policy, `ForegroundLocation`, the live `Vehicles`/`Plan` calls and the
Compose offer card in `FollowSheet.kt` (not compiled outside Gradle) are only reviewed. `android/build/track-extra/check.sh`
compiles the package (Follow, service, notifications, foreground location against `android.jar`) and runs all tracking
unit tests without Gradle (102 at the time of writing). The GPS filter was checked against `src/gps-filter.ts` on one coarse-GPS track (identical estimates).
