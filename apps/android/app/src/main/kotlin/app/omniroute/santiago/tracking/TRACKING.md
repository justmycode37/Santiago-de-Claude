# Android journey tracking

`Follow.state` is the single source for the current leg, instructions, alerts and map progress. It combines the live timetable with GPS fixes from the visible activity or the location service. Session state changes on the main thread. Network and station routing work runs off it.

## Starting and restoring

Pass the selected journey's `PlanOptions` to `Follow.start`. Pass the current settings to `Follow.preferences(tripNotice, alightBuzz, autoSpeed, context, options)` at launch and whenever they change. Each saved trip includes its own serialized options. Toggling notifications preserves them. Changing routing preferences cancels outstanding route requests and invalidates their answers, including requests made before changing a setting back.

Call `Follow.restore(context, startService = false)` during activity creation and start the service from the foreground. The service also calls restore after process death. A session key ties the saved journey to its alarms and Stop action, so a previous notification cannot stop a newer trip.

## Location and background work

* Forward foreground location fixes to `Follow.onLocation`. Call `Follow.setActivityLocationActive` when the activity takes over or releases its subscription and `Follow.setAppVisible` as visibility changes.
* The service subscribes only when needed. With precise location it uses high accuracy near transfers and while walking. Long rides and distant departures need fewer updates. `FixPolicy` rejects stale or out-of-order samples and protects a recent precise fix against a coarse replacement.
* `GpsFilter` steadies fixes for the tracker. Ride detection and optional walking pace learning use the original accepted samples. `PaceBook` stores only day, seconds and metres. Turning off learning clears it. `Follow.onSpeed` reports a pace after at least three stretches totalling eight minutes.

| Trip notification | Get-off alert | With location permission |
| --- | --- | --- |
| On | Either | A foreground service shows trip progress and change alerts. Eligible Android 16 devices can promote the ongoing notification. |
| Off | On | The service shows a quiet, private notification with a Stop action and no trip details. |
| Off | Off | Location updates stop when the activity leaves the screen. |

When location is unavailable or Android refuses the service, the trip follows the timetable. Live requests pause when both the activity and service are inactive. If enabled, a standalone notification counts down to the next event and expires automatically.

## Live updates and rerouting

* `EngineClock` converts between transit time and the phone clock. An offset change rebases stored fixes and estimates, clears stale vehicle matches and updates Android alarm times.
* `FollowTransfers` hides stale walking instructions as soon as a boarding point changes. It reroutes with current accessibility options, preserving completed legs, walked paths and the indices used by alarms. If no suitable route is available, the app points to the station signs.
* `WalkRerouter` confirms a departure from a known path over multiple fixes. It requests a new path from the current position, including heading, destination quay and remaining time. It retains the covered part of the walk.
* `OtherVehicleDetector` compares recent fixes with the planned route and nearby vehicles. Two matches at least 15 seconds apart can trigger a plan from aboard the detected vehicle. This also covers riding past an intended stop. A through train changing trip number keeps its original exit. An accepted offer replaces the session. Declining mutes that vehicle for the rest of the trip.

## Get-off alerts

`FollowAlarm` books a timetable alarm for each eligible exit, whether or not the service runs: the service's main-thread tick can sleep with the CPU, and the `RTC_WAKEUP` alarm wakes it. It uses the last known arrival, normally two minutes in advance and never before the ride starts. Without exact alarm access, delivery can be delayed. Being off the route, a missed leg, arrival or the setting off cancel the bookings. The receiver checks the current session, a per-booking token, the setting and the expiry time. If that session is live in the process (on screen or with the service), the alarm only wakes it and the live rules for the current leg decide; otherwise the receiver posts the alert from the booking. The timetable alarm and live GPS alert share one persisted claim per exit, so an exit alerts once. On screen the live alert is a haptic only; off screen the notification channel vibrates. Both stop when tracking ends.

A second alert, "Get off now", comes as the vehicle rolls into the stop. The [shared rules](../../../../../../../../../../docs/own-vehicle.md) decide when, `GetOffNow` keeps their state with the trip, and it is booked and claimed like the first one, under `TimetableAlerts.NOW_ID` and the leg. Its alarm needs no live session to decide. Without the engine's library there is only the first alert.

AlarmManager forgets alarms on a reboot and may forget them on an update. `FollowAlarm` therefore also receives `BOOT_COMPLETED`, `MY_PACKAGE_REPLACED` and the exact-alarm grant, and `FollowAlarm.recover` re-arms from its own storage. This only happens when get-off alerts are on and the saved trip carries the booked session key and is not over. Expired bookings are dropped. Claimed exits stay claimed, so nothing already shown comes back. Older versions kept alerts unscheduled as a standby while the service ran; recovery still turns such a record into fresh bookings. The receiver starts no service, location, network request or notification of its own. The trip and service come back only when the app opens.

When the system restarts the service after process death (`START_STICKY`, null intent), it restores the trip but stops without asking for location if the trip is over or, on Android 11+ without background location, the restart could not receive any. The booked stop alarms cover the exit until the app is opened.

## Tests

The tracking tests cover GPS traces, walking speed, ride matching, stale responses, station changes, routing options and reminder timing. `FollowAndroidTest` runs the Android alarm, receiver, restoration and notification paths in Robolectric. `FollowAlarmRecoveryTest` covers a cold receiver after a reboot, an update and an exact-alarm grant. `FollowContinuityTest` covers bookings while the service runs, one claim between the live alert and the alarm, and sticky restarts. Device checks still matter for real GPS reception, battery management, haptics and whether a particular Android build promotes the live notification.
