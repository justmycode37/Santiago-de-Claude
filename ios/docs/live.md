# While you travel: following a journey, vehicles, reminders, the Live Activity

The web app is the spec (`src/app/tracking.ts`, `live-line.ts`, `ride-detect.ts`, `ride-trouble.ts`, `walk-reroute.ts`, `follow-cam.ts`,
`trip-reminders.ts`, `onboard.ts`; [docs/journeys.md](../../docs/journeys.md), [docs/walking-routes.md](../../docs/walking-routes.md)): its rules, words and
thresholds, named alike in the Swift tuning enums.

| Where | What |
| --- | --- |
| `Live/Model/` | Pure and tested. `TripFollower` (where they are on the trip), `Guidance` (what to do now, in words), `GpsMode`, `TripReminders`, `WalkReroute`, `RideWatch` (on another vehicle?), `FollowCam`, `NearVehicles`, `VehicleStatus`, `OnboardModel`, `TripNowMaker` (the Live Activity's words) |
| `TrackingStore` | One followed journey: fixes and a tick a second go into the `TripFollower`, its `Guidance` goes to the screens, the reminders and the Live Activity |
| `FollowCamera`, `ReminderCenter`, `LiveActivityTeller` | The map's camera, iOS's notifications, ActivityKit |
| `LiveVehiclesStore`, `OnboardStore` | The vehicles for the map ([map.md](map.md)), a vehicle's or a line's card; "Already on board?" |
| `TrackingScreen`, `NowHead`, `TripPill` | The sheet: what to do now, the steps still ahead, the buttons; over the map the trip on one line, and what the app asks |
| `SantiagoShared/`, `SantiagoWidgets/` | What the app and the extension both compile; the extension |

`LiveStores` makes the stores and connects them. `.tracking(id)` stays valid when following goes on with another journey (`tracking.follows(id)`):
after "Replan" with the new best one, after "Looks like you're on …" with the one from that vehicle.

## On the screen

The map in full, turned the way they go; at its top the trip's bar (back, departure, the lines with their place on them, arrival). The sheet at its
lowest says what to do now, to be read at arm's length: a very large heading, the platform with the line and where it goes, one grey line with
the times, then a hurry, a moved platform, a cue. That height grows with what is said (`AppModel.nowHeight`). Pulled up come the time still
to go and the steps; the sheet stops below the bar. End, Recenter (only while the map does not follow them) and ••• (Replan, Share, Ticket) float at
its foot; where the journey no longer works "Find another way" takes Recenter's place, as the one filled button. A question ("Looks like you're on …") is
glass under the bar, whatever the sheet shows. On another screen the bar says in a line what to do now, and leads back.

## GPS and the battery

`GpsMode` asks for as little as the step needs: precise on foot, at a stop, soon to get off or with the app on screen; ten metres on board out
of sight; a rough place in the hour before the trip; nothing earlier, nor after it. Background location runs only while a journey is followed, with
the blue indicator, and ends by itself ten minutes after arriving or half an hour after the trip's end. iOS's automatic pauses are off: it would
not resume in the background, so a wait on a platform would end the guidance.

## Reminders: what is promised

In the background the app gets time only through location updates, so whatever has a known time is **booked ahead** with iOS:

- **Time to leave** (the bell on a journey): one minute before. It moves with the live times while the app runs, and is kept over a restart.
- **Get off at the next stop**: two minutes before each arrival, booked when following starts and moved by live times and GPS. It comes even
  if the app is ended.
- **Platform changed, ride cancelled, stop skipped, ride missed**: found out from the live times (every 30 s) while following, so only as long as iOS
  lets the app run. The notice for a missed ride is the native app's own; the web says it on the page only.

They are time-sensitive with sound; buttons: Start, 5 more minutes, Find another way. Permission is asked when the first one is wanted.
**Cannot be promised**: a change that comes up while the app does not run (before following starts, no reception, ended by the traveller); an alarm
moved by a delay the app has not heard of; anything where notifications are off. That needs a push server. The App ID needs the Time Sensitive
Notifications capability; without it they are ordinary notifications. Settings: "Vibrate before your stop" and "Trip on the lock screen".

## The Live Activity

`TripNow` is all the activity gets. **The app writes every word**, in its own language, so the extension needs neither the texts nor an App
Group. Clocks and the bar run by themselves (`Text(timerInterval:)`, `ProgressView(timerInterval:)`). What is said goes out at once,
distances every 5 s at most, and after 4 minutes without an update it says that it is old. Its buttons are `LiveActivityIntent`s that run in the app
(`TripActivityActions`): **Next** shows the step after for 15 s, **End** ends following. iOS ends an activity after 8 hours, and lets a new one start only
with the app on screen.

Home Screen widgets, controls and Siri go into the same target: a folder of their own in `SantiagoWidgets/` and a line in `SantiagoWidgets.swift`.

## Unlike the web

- The blue dot stays where GPS has it (`Map/WhereYouAre`); the web puts it on the way.
- "Walk uphill/downhill" at the start of a walk is missing: the web reads it from the terrain and street tiles its map has loaded; the map here (`docs/map.md`) gives no heights.
- The floor in a station ([docs/indoor-positioning.md](../../docs/indoor-positioning.md)) is not followed; the web does not show it either.

## Looking at it

`scripts/dev.sh shot <scene> out.png --wait 16`: `tracking-walk`, `-wait`, `-ride`, `-alight`, `-change`, `-missed`, `-arrived`, `-half`, `-steps`,
`-timetable`, `-offer`, `-elsewhere`, `vehicle`, `vehicle-full`, `line`, `onboard`, `onboard-ask`, `onboard-chosen`. They plan a real journey and travel it with made-up fixes.
The Live Activity's states are previews in `TripLiveActivity.swift`. `LiveTripReplayTests` travels a whole journey with a delay, a missed change and a tunnel.
