# While you travel: following a journey, vehicles, reminders, the Live Activity

The web app is the spec (`src/app/tracking.ts`, `live-line.ts`, `ride-detect.ts`, `ride-trouble.ts`, `walk-reroute.ts`, `follow-cam.ts`,
`trip-reminders.ts`, `onboard.ts`; [docs/journeys.md](../../docs/journeys.md), [docs/walking-routes.md](../../docs/walking-routes.md)): its rules, words and
thresholds, named alike in the Swift tuning enums.

| Where | What |
| --- | --- |
| `Live/Model/` | Pure and tested. `TripFollower` (where they are on the trip), `Guidance` (what to do now, in words), `GpsMode`, `TripReminders`, `WalkReroute`, `RideWatch` (on another vehicle?), `FollowCam`, `NearVehicles`, `VehicleStatus`, `OnboardModel`, `TripNowMaker` (the Live Activity's words) |
| `TrackingStore` | One followed journey: fixes and a tick a second go into the `TripFollower`, its `Guidance` goes to the screens, the reminders and the Live Activity |
| `FollowCard` | A tap on a ride in a journey's steps: the map goes along with its vehicle, the sheet goes low, and this card at the top says where it is, as on the web (`LiveVehiclesStore.toggle`). A vehicle tapped on the map, at a stop or in a list has `VehicleCardScreen` |
| `FollowCamera`, `ReminderCenter`, `LiveActivityTeller` | The map's camera, iOS's notifications, ActivityKit |
| `LastWayStore`, `Model/LastWay` | The last way home of the evening (see below) |
| `LiveVehiclesStore`, `OnboardStore` | The vehicles for the map ([map.md](map.md)), a vehicle's or a line's card; "Already on board?" |
| `Model/TripFeel` | What is felt and what VoiceOver says by itself on the way, each event once ([design.md](design.md), "Haptics") |
| `TrackingScreen`, `NowHead`, `TripPill` | The sheet: what to do now, the steps still ahead, the buttons; over the map the trip on one line, and what the app asks |
| `SantiagoShared/`, `SantiagoWidgets/` | What the app and the extension both compile; the extension |

`LiveStores` makes the stores and connects them. `.tracking(id)` stays valid when following goes on with another journey (`tracking.follows(id)`):
after "Replan" with the new best one, after "Looks like you're on …" with the one from that vehicle.

## Its walks

The planner puts the 3D stations' own ways on a journey's walks beside the list ([journeys.md](journeys.md)). A trip followed before they were there asks for them
itself, and again where a platform moves (`TrackingStore.goThroughStations`, `TripFollower.took`): the way, its time and so the time to leave are the
station's from then on; where it has none the engine's walk stands. With a moved platform the walk waits 4 s (`TrackingStore.stationS`) for
the model, which may still have to be downloaded, then it has the engine's until the station's way comes; the live times wait for neither.
A walk rerouted from where they are stays that one, and so does any that has changed since it was asked for.

Whoever gets off a long train further along the platform than its line ends is on the way (`TripFollower.onArrivalPlatform`), on purpose not as on the web, which says "Off the
route" there: up to 200 m straight on from the line's end, beside it as far as a position may be off a walk (45 m with good GPS), for five minutes or until they have gone down their walk. The engine is
asked for the way from where they stand; until it answers, or without an answer, the metres along the platform are added to the walk. Trains only. The
platform's own length is not known: the known edges are single points.

## On the screen

The map in full, turned the way they go; at its top the trip's bar (back, departure, the lines with their place on them, arrival). The sheet at its
lowest says what to do now, to be read at arm's length: a very large heading, the platform with the line and where it goes, one grey line with
<<<<<<< HEAD
the times, then a hurry, a moved platform, a cue. That height grows with what is said (`AppModel.nowHeight`). At half height that
stays at the top and the whole journey runs under it, with its live times, from its start to its end; pulled up the journey has the sheet for itself. Nothing
scrolls at the lowest height: a finger there pulls the sheet, and the journey comes up with it. The notes about what is off come after the journey (that about the
position in short with what to do now at the lowest height, if there is room).
The list opens at the step under way, or at the one tapped (which the map then looks at too; Recenter brings both back), and goes on with the trip. What somebody has
scrolled to stays, whatever height the sheet takes, until the trip goes on (and half a minute has passed since the last touch) or they ask for the way back (`TripList`, `TripListKeeper`). Until somebody touches it, it
also stays at its step when the rows over that become higher (a delay comes in, larger text): the step is seen from its first line on, clear of the fading edge.
Where what to do now would take more than half of the half sheet (very large text, a small iPhone) it is not pinned but the top of the list, and what is behind them is folded. That is
decided as the sheet comes to that height: a line more ("Offline") does not shift the list under who reads it. The lowest height scrolls only where it has no room for
all there is to do now; and on a small iPhone the half stays a height of its own while they are at it. The sheet stops below the bar. End, Recenter (only while the map does not follow them) and ••• (Replan, Share, Ticket, AR camera) float at
||||||| parent of 3f1dd4d1c (Our work)
the times, then a hurry, a moved platform, a cue. That height grows with what is said (`AppModel.nowHeight`). At half height come the time still
to go and the step under way; pulled up it is the whole journey from its start, scrolled to that step, with the note about notifications after it. The sheet stops below the bar. End, Recenter (only while the map does not follow them) and ••• (Replan, Share, Ticket, AR camera) float at
=======
the times, then a hurry, a moved platform, a cue. That height grows with what is said (`AppModel.nowHeight`). Pulled up come the time still
to go and the steps; the sheet stops below the bar. End, Recenter (only while the map does not follow them) and ••• (Replan, Share, Ticket, AR camera) float at
>>>>>>> 3f1dd4d1c (Our work)
its foot; where the journey no longer works "Find another way" takes Recenter's place, as the one filled button. A question ("Looks like you're on …") is
glass under the bar, whatever the sheet shows. Everywhere else the bar at the top (`TripPill`) says how it goes, and a tap on it leads back.

<<<<<<< HEAD
**Start** goes to where they are at once, however long before the trip: as close as one walks (up to one zoom level further out for the next bend to be seen; chosen once the sheet is at rest, and once more only if it comes to rest clearly lower), tilted, turned to where the
||||||| parent of 3f1dd4d1c (Our work)
**Start** goes to where they are at once, however long before the trip: as close as one walks (up to one zoom level further out for the next bend to be seen), tilted, turned to where the
=======
**Start** goes to where they are at once, however long before the trip: as close as one walks, tilted, turned to where the
>>>>>>> 3f1dd4d1c (Our work)
phone points. While the compass is disturbed (`FollowCam.trusts`) the map is turned the way the trip goes. Until a position comes it goes by the timetable: at the trip's first place before it begins, then along the trip; the location button does not say
that the map follows (`FollowCamera.isHere`). A move by hand ends it, the location button brings it back.

**A vehicle's card** has a way out at every height, whether it is followed or only open: the ✕ in its head, as on the web, or a swipe down (`AppModel.leave(vehicle:)`). The map stays
where it is.

## GPS and the battery

`GpsMode` asks for as little as the step needs: precise on foot, at a stop, soon to get off or with the app on screen; ten metres on board out
of sight; about 100 m in the hour before the trip; nothing earlier, nor after it. For a journey, background location runs only while it is followed, with
the blue indicator (what else may ask for it out of sight: [architecture.md](architecture.md)), and ends by itself ten minutes after arriving or half an hour after the trip's end. iOS's automatic pauses are off: it would
not resume in the background, so a wait on a platform would end the guidance. With "Precise Location" off a fix says nothing of the way: only a rough
place is asked for, the timetable does the rest, and the page says so with a button that asks for the exact position until the app is left.

**Staying awake out of sight.** iOS runs the app there only for the sake of its location updates, and since iOS 16.4 it may put one to sleep that asks for little. Apple's rule
(an engineer's answer in the [developer forum, thread 726945](https://developer.apple.com/forums/thread/726945), March 2023): `allowsBackgroundLocationUpdates` on, **no `distanceFilter`**, and
`desiredAccuracy` of 100 m or better; or else the background indicator on. The app has all of them, as the indicator alone is not to be relied on: its property counts only for apps
with "Always" ([documentation](https://developer.apple.com/documentation/corelocation/cllocationmanager/showsbackgroundlocationindicator)), and this one asks for "While Using". So no plan the app needs out of sight filters by distance
(`LocationPlan`, tested): a phone left at home before the trip would get no fix, and nothing would begin half an hour before the start. What nobody needs the app leaves out itself
(`FixSieve`): on board a fix is looked at every 15 m or 10 s, before the trip every 500 m or minute. With "Precise Location" off iOS takes no notice of the accuracy asked for
([documentation](https://developer.apple.com/documentation/corelocation/cllocationmanager/desiredaccuracy)); whether the app stays awake then is written nowhere, and has to be seen on an iPhone.
`CLBackgroundActivitySession` is Apple's newer way for apps with "While Using"; it is not used, as `allowsBackgroundLocationUpdates` set in the foreground is documented to do the same.

Awake is not busy: out of sight and before its last half an hour, the trip is looked at every 15 s instead of every second (`pauseS`), and at once when it goes live or an alarm comes.

**The screen** stays on from five minutes before the start, while they walk, wait, change and are soon to get off (`keepsScreenOn`). On a ride with more than three minutes to go the phone locks as
it always does; in Low Power Mode also while they wait.

**The network** comes and goes in tunnels (`NetworkWatch`). "Offline" is said after 10 s without one. Once it is back the live times are asked for at once, at least 5 s after the last time;
what is under way then is waited for.

With **location off** the app gets no time at all once the phone is locked. The page says what that means, and the alarm for their stop what its time goes by: "planned 12:04", or "last known: 12:09"
where a delay had been heard of.

## Reminders: what is promised

In the background the app gets time only through location updates, so whatever has a known time is **booked ahead** with iOS:

- **Time to leave** (the bell on a journey): one minute before. It moves with the live times while the app is in front, wherever in it they are: as long as one is set
  that has not come yet, `LiveStores` has that one journey asked for every 5 minutes, and from half an hour before its start on every 30 s; half as often in Low Power Mode
  (`JourneyStore.keepAwaited`; a followed one has its times from the tracking). The reminder has **its own journey** for this (`JourneyStore.awaited`), apart from the list and
  from what is open: those are gone once they are back on Now, on another trip, or planned again without the cancelled train. A new plan of the same rides on the page moves it (its walks and planned times, with the live times already heard). It is kept on the device with the reminder
  (`KeptJourney`) and made again from that after a start; until the engine has answered, what the reminder knew stays. Where a ride is cancelled or their stop left out **that is said at once**, while there is time for another train, and once (`santiago.off`, a banner too while
  the app is in front, and then the only one to say it, VoiceOver too; a tap opens the journey with "Next at 04:08", also after the app was ended and though the planner has it no
  more, `reopen(_:orShow:)`). The time to leave is then taken back, and booked again should the ride run after all; when that is too late for it, "Your journey works after all" says so
  until the train has left. It is kept over a restart with its journey, so that "Start" works after one. For a journey started long before it leaves, it stays (or is set) until the trip is live, half an hour before.
  There is one at a time, as on the web: following a journey leaves one set for another trip alone (home in the evening, on the way to work), and then sets
  none of its own. "5 more minutes" is known until it comes again, and the live times leave it.
  Beside a reminder set for another trip meanwhile it comes on its own (`TripReminders.snoozed`), and goes when its own trip starts or is dropped.
  Unlike on the web, closing the trip's page or planning another trip does not take it back: it ends when it has come, with its bell, with another one, or
  when its trip starts. Until then **Now** has a line for it below the cards (`LeaveReminders`): where to and when to leave; a tap opens the trip, the ✕ takes it back.
  With the app out of sight it stays at the time last known.
- **The last way home**: half an hour before it is time to leave, where "Remind me" was tapped on its line on Now ([now.md](now.md), "The last way home"). A tap plans it.
- **Get off at the next stop**: two minutes before each arrival (on a shorter ride as it leaves), booked when following starts and moved by live times and GPS. It comes even
  if the app is ended. Once it has come and the arrival is then at least five minutes later than it said (a train that stands on open track), it is booked again, and says the new time.
  The others need no such thing: a change is said again whenever it changes, and after "Time to leave" they are on their way. GPS brings it forward only once the stop is less than five minutes away: on a nonstop train it is the next stop all along.
  With the app on screen the app says it itself, by where they are, and the alarm is silent. If it has not by the alarm's time (no position in a tunnel, Low Power Mode, "Vibrate before your stop" off, or
  the app was ended and its question not answered yet) **the alarm is heard over the app**, and no buzz follows for the same stop. Where notifications are off the app buzzes at that time.
- **Platform changed, ride cancelled, stop skipped, ride missed**: found out from the live times (every 30 s), a missed ride by the clock and their place alone, while following, so only as long as iOS
  lets the app run. The notice for a missed ride is the native app's own; the web says it on the page only.

What is booked is kept on the device, and so is the followed journey itself, with the lines of its walks and what was last heard live of its rides, without their lines (`KeptTrip.plan`): written away from the main thread and in order, as it begins, whenever a
time, a platform, a cancellation or a walk of it is another, and as the app goes out of sight. Delays, platforms and alarms are so by the live times from the first moment, without a network too.
If the app was ended on the way, it offers to go on with the journey when it is opened: "Go on" shows it as it was, at once and without a network (`JourneyStore.goOn`), **from where it
starts and not from its first stop**, or the walk there would be missing from the map. Its live times are asked for as ever, also those of a ride that should be over by now but was not heard of since
(it may have become later meanwhile; for 6 hours, and not where the engine knows nothing of it), the others of its trip once their list is opened. "Your location" is where they are by then. A journey that should be over is asked for once more before it is given up,
and so is one the app slept through; where the engine is not reached, what was heard last counts.
**A trip ends by itself** 10 minutes after they have arrived, or half an hour after its end once its live times have been asked for up to then (`isLongOver`, which also ends the position updates: out of sight
the app runs on until that last question, and no longer). Where they are holds the end back only while a ride is ahead or something is heard: who stayed behind does not keep the trip going. A walk that was asked for
again from where they stood is asked for again with the next position. One kept by an earlier version is looked for by its rides (or one with others before or after them); where it is not
found the alarms stay, and the card says that they will still come. "End" takes the alarms back, as does starting another one, and the end of the trip: looked at whenever the app comes to the front.
A reminder's journey is looked for from its start too (`keepable`); only a saved one, which may be opened anywhere, is from the stop it boards at.
A tap on the Live Activity goes on without asking. "Find another way" on a notification goes on and then plans anew from where they are, or after 10 s without a position. Alarms no trip knows of are removed.
Without a network (a tunnel), or when no live times have come for 75 s, the page says so under what to do now, and the Live Activity too: "Offline · check times at the stop",
"Live times unavailable" (`JourneyTimeline.stale`, as on a journey's page). Once the network is back they are asked for at once.
A journey planned on from another one has answers of its own: what was asked for the one before is dropped (`round` in `TrackingStore`).
"Replan" and "Update route" take each other's place (`OneByOne`): the later choice wins. Both plan from the trip as it was at "Start"
<<<<<<< HEAD
(`FollowedTrip`: its ends, the vias with what is left of the stay begun), never from the fields of the timetable page, which may be closed or on another
||||||| parent of 3f1dd4d1c (Our work)
(`FollowedTrip`: its ends, the via with what is left of the stay), never from the fields of the timetable page, which may be closed or on another
=======
(`FollowedTrip`: its ends, the vias still ahead with what is left of the stay at the first), never from the fields of the timetable page, which may be closed or on another
>>>>>>> 3f1dd4d1c (Our work)
trip by then. The options are the settings as they are at that moment: step-free chosen on the way counts for the next new way or walk. It is kept on the device with the journey. With the new way the page is on this trip again; without an
answer it stays as it was.
**Other stops on the way** (`changeVias`, `TripViasSheet`): "Add a via stop" in ••• is the search; with vias there it is "Change the via stops", a list with
their stays, order and room for one more, applied as a whole by "Done". It plans on from the vehicle they are on (`aboard`: by GPS past the platform they boarded
at, without a position by the live times), else from where they are, without a position from the stop they got off at last. It leaves now, unless the trip has not begun:
then its time stays. Vias that are behind are not listed; they go from the trip once there is a new way, and that is said. Of one they stand at, and
want beside others, they are asked "Have you been to …?": the engine plans nothing through it from so near. Without a way on the journey stays as it was, with its vias, on the timetable page too. The list closes when another way is found while it is open.
A journey from on board starts at the stop passed last (`boarded`): kept, saved and shared it is found again from there, while the page still says where the trip
began. What was said of the stop to get off at is not said again where that stop is the same (`TripFeel.goOn`).
Spots on the map cannot be picked here: a tap there is for the trip on the timetable.

**Vias under way.** Before "Replan" and "Update route" leave a via out they ask "Have you been to …?", one after the other (`question`, `answerVia`; no answer in 10 s is no). "Replan" asks at a via too
whose stay is not over, where there are several: the engine plans nothing from so near. `addVia(_:)` and `changeVias(_:)` change those of the trip that is followed (`vias`; `comingVias` until the
new way is there): on from the vehicle they are on (`TripFollower.aboard`: by GPS, or by the live times without a good position), else from where they are, else from the stop where they got off last,
leaving now; before they set out, from the trip's own start and at its time. A via already behind them comes off with the next one added, and it is said. A later change wins. Without a way the
journey stays, with the vias it had.

They are time-sensitive with sound; buttons: Start, 5 more minutes, Find another way. Permission is asked when the first one is wanted.
**Cannot be promised**: a change that comes up while the app does not run (before following starts, no reception, ended by the traveller); an alarm
moved by a delay the app has not heard of; anything where notifications are off (the page says so, with a button to the system's Settings). That needs a push server. The App ID needs the Time Sensitive
Notifications capability; without it they are ordinary notifications. Settings: the alarm to get off comes with "Vibrate before your stop" or "Trip on the lock screen", the other notices with the latter.

## The last way home

As on the web (`src/app/last-way-home.ts`), with a Home saved. `LastWayStore` looks every ten seconds while the app runs, and asks `JourneyStore.lastConnection`
([journeys.md](journeys.md)) every ten minutes, every minute once the time to leave is near. It has values for the views, no view of its own:

- `line`: from where they are, "Leave by 23:41", "Leave in 9 min", "Time to leave", "Left at 23:50"; nil at home, on a vehicle, on a trip that is followed, with the way
  home planned already, or without a position. A tap is `open()`: it plans the way home at that time, and asks for the permission for the warning.
- `back`: from where the open journey ends, or that they arrive there too late for it.

**The warning** comes half an hour before the time to leave (`santiago.home`). It is booked ahead with iOS, so it comes with the app closed too, by what was last known. While the app
runs it moves with the live times; a last way home that leaves at least five minutes sooner than was said, or has already left, is said at once; it is taken back when none of it holds any more.
What was said is kept on the device. Where notifications are not allowed the app in front says it itself.

## The Live Activity

`TripNow` is all the activity gets. **The app writes every word**, in its own language, so the extension needs neither the texts nor an App
Group. Clocks and the bar run by themselves (`Text(timerInterval:)`, `ProgressView(timerInterval:)`). What is said goes out at once,
distances every 5 s at most, and after 4 minutes without an update it says that it is old. Its buttons are `LiveActivityIntent`s that run in the app
(`TripActivityActions`): **Next** shows the step after for 15 s, **End** ends following. iOS ends an activity after 8 hours, and lets a new one start only
with the app on screen. It is asked for away from the main thread, for iOS may take seconds to refuse; after a refusal (or with Live Activities switched off in Settings) it is
asked again after 10 s, then 20 s and so on up to 10 minutes, and at once when the app comes to the front or a new journey begins (`ActivityAsks`).
One that iOS has ended is replaced at the next look with the app on screen, also where nothing has changed since.

The times it runs by are given in the phone's clock, which may be off (`ClockShift`, `TripNow.onPhone`); what is written is the timetable's.

Home Screen widgets, controls and Siri go into the same target: a folder of their own in `SantiagoWidgets/` and a line in `SantiagoWidgets.swift`.

## A vehicle

Its card opens, and the map goes along with it: from a list nearer, from a tap on the map as near as it is. It keeps to the middle of what the sheet leaves
free. A pan or a turn of the map ends that, a pinch does not; "Follow" at the head of the card, which stays in sight, brings it back. Where the live map
does not have it, the camera glides after where its times put it. From far away it flies there first (`VehicleApproach`). Nothing is felt by itself.

`dev.sh shot vehicle-trace out.png --wait 45 -- -santiago.trace /path/file.csv` follows a real train while its card goes down and up, and writes where
it and the ground are in each frame; `node ios/scripts/vehicle-trace.mjs file.csv` says how much that jumps.

## Unlike the web

- "Get off" comes again where the train is much later than it said; on the web it comes once.
- The screen may go off on a long ride and until five minutes before the start; on the web it stays on, from half an hour before, as nothing goes on there without it.
- The buzz for "get off" waits until the stop is less than five minutes away; the web buzzes as soon as it is the next one, on a nonstop train at its departure.
- After the app was ended on the way the journey is offered again; on the web the tab has to stay open.
- The blue dot stays where GPS has it (`Map/WhereYouAre`); the web puts it on the way.
- "Walk uphill/downhill" at the start of a walk is missing: the web reads it from the terrain and street tiles its map has loaded; the map here (`docs/map.md`) gives no heights.
- The floor in a station ([docs/indoor-positioning.md](../../docs/indoor-positioning.md)) is not followed; the web does not show it either.

## Looking at it

`scripts/dev.sh shot <scene> out.png --wait 16`: `tracking-walk`, `-wait`, `-ride`, `-alight`, `-change`, `-missed`, `-arrived`, `-half`, `-steps`,
`-timetable`, `-via`, `-vias`, `-offer`, `-resume`, `-gone`, `-elsewhere`, `strip-trip` (`:map`, `:explore`, `:walk`, `:missed`), `vehicle`, `vehicle-full`, `vehicle-trace`, `line`, `onboard`, `onboard-ask`, `onboard-chosen`. They plan a real journey and travel it with made-up fixes.
The Live Activity's states are previews in `TripLiveActivity.swift`. `LiveTripReplayTests` travels a whole journey with a delay, a missed change and a tunnel.
