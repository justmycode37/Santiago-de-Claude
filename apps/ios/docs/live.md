# While you travel: following a journey, vehicles, reminders, the Live Activity

For tracking and guidance, the Swift tuning enums follow the web app's names and thresholds
(`apps/web/src/app/tracking.ts`, `live-line.ts`, `ride-trouble.ts`, `follow-cam.ts`).
See [journeys](../../../docs/journeys.md) and [walking routes](../../../docs/walking-routes.md).
The iPhone schedules its own [reminders](#reminders-what-is-promised).

| Where | What |
| --- | --- |
| `Live/Model/` | Pure and tested. `TripFollower` (tells the [shared rules](../../../docs/shared-logic.md#following-live) how things stand and keeps what they said last), `Guidance` (what to do now, in words), `GpsMode`, `TripReminders`, `RideOffer` (what the offer of another vehicle says), `FollowCam`, `NearVehicles` (of a line), `VehicleStatus`, `TripNowMaker` (the Live Activity's words) |
| `TrackingStore` | One followed journey: fixes and a tick a second go into the `TripFollower`, what the rules ask for is asked of the engine on the phone, and the `Guidance` goes to the screens, the reminders and the Live Activity |
| `FollowCamera`, `ReminderCenter`, `LiveActivityTeller` | The map's camera, iOS's notifications, ActivityKit |
| `LiveVehiclesStore`, `OnboardStore` | The vehicles for the map ([map.md](map.md)), a vehicle's or a line's card; "Already on board?" |
| `Model/TripFeel` | What is felt and what VoiceOver says by itself on the way, each event once ([design.md](design.md), "Haptics") |
| `TripStrip`, `Model/TripStripWords` | What the strip over the tabs says on every page while a journey is followed ([layout.md](layout.md)) |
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

### Inside a station

While they walk at a station with a model and the app is in front, `TrackingStore.lookInside` looks three times a second where they are on the station's walking graph
(`StationProgress`; no network, about 1 ms a look). It asks the indoor filter for all its guesses, not for their mean:

- **On the way**: as long as a quarter of the guesses lie by the way that is shown, they are on it; they move along it by at most 4 m/s, so nothing jumps. The way is not worked out again.
- **On stairs, ramps and in lifts** the height the phone has gone (`CMAltimeter`) says which and how far up, better than steps do. The filter is told (`IndoorSession.climbs`), or it goes on beside somebody else's stairs.
- **The level** changes at two fifths of the height to the next floor the stairs lead to (one they only pass is none), and back only for who turns round and is seven tenths of the way up again. Heights in the models are not exact to the metre: after four level seconds of walking the floor's own height is taken, on a ramp only next to that floor (a gentle one rises hardly faster than the air pressure wavers).
- **Standing** nobody goes up or down but in a lift or on an escalator: whatever the air pressure does while no step is taken (a train runs in, a door opens) counts only where one is within 14 m and the height then stays
  at a floor it goes to. A change no walker makes (1.4 m/s; near a lift 2.5 m/s) is none. After a gap in the pressure they are on the level they were on, not on the plan's.
- **Off the way** (1.2 s, up to 5 s where the filter is unsure by more than 6 m; by GPS alone 3 s, on stairs the way does not take at once) the way is worked out anew from where they are. Behind them stays where they went: the old way as far as they were on it, and from there on
  the graph to where they are, each point with its floor (`TripFollower.stationWay`). The way on gives the steps, the metres and the time; the street after the exit stays.
- **The blue dot** stands where they are on the graph, and the camera with it, not at the fix (`MapModel.stands(inside:)`); 3 s after the station last knew, the fixes count again. What it stands
  on ([The traveller's dot](map-3d.md)) goes by that place and its level too. A place in the station counts as seen: whoever has got off a train has, also below ground without a fix (`TripFollower.lastSeen`).
- **Near the end** (12 m) nothing is worked out again, and on the platform the way ends at nothing at all: who is there waits, walks up and down and gets on somewhere else. They are taken to stay on it until they take
  stairs. The station does not hold a ride back there: a fix along the train's line counts (`TripFollower.stationMatch`, `isThere`).
- **Out in the street** the station lets go where the walk goes on outside or is not the station's own: GPS and the engine know better there.
- **Below ground a fix comes through the roof.** The walk stays on the station's way there whatever GPS says, also without any for a quarter of an hour: no "off the route", no way through the street above
  (`TripFollower.isBelow`). They are out with two fixes of 12 m or better by the part of the way in the street, or three anywhere (`comesOut`); between high houses also with five of 25 m that go on steadily there for 8 s (`walksOut`).
  Nothing holds them on it once their ride has left (measured, or a minute after its time), its own tracker says that it goes, a fix is faster than anybody walks, or they have got off (`isLetGo`, `hasDeparted`).
- **What is said** there is the next change of floor in the way's own words ("Take the escalator up to level −2"). Metres are left out while nobody has seen how far along it they are; the strip then says the change of floor in their place. Nor are metres said by a fix that is worse than 40 m or older than 20 s, unless the station's ways have placed them.
- **They know better**: who looks at another level by hand is offered "I’m on level −1" (`TrackingScreen`, `TrackingStore.stands(on:)`); the way goes on at once from the place there that is nearest to where they were, and without a barometer the level stays the one they said.
- Its **floors** (the 3D companion) may come later than the model: the first ways then keep the graph's line (`Station3DLoader.model`).
- **After the app was ended** the way begins where they are. What is behind them is a trace of true positions, and is not kept on the device.
- Widgets and the kept trip hear of a new way at most every 10 s.

Whoever walks past stairs is seen to have done so only some ten metres later, in the wide halls of Zürich up to 20 s: no better is their place known, and a way that is late is better than one that changes for nothing. Without the barometer the filter's steps say when they are on another level. Without the steps a fix has to do, on the street only and at 12 m or better; below ground the height
still takes them down and up the way's own stairs. A GPS that is steadily tens of metres off can have the way begin on the next platform, until the first stairs put it right.

`StationProgressTests` walks through Thun, Bern, Olten and Zürich so, on made-up readings of the sensors: by other stairs, by lift, too far and back, ten minutes up and down the platform, out by another exit, with the
pressure swinging while they stand, a barometer that falls silent, GPS 20 to 60 m off, no barometer, no steps (`WALK_SEEDS=4` walks each four times, `WALK_ONLY="thun lift|GPS"` some of them). `LiveStationWalkTests`: the
train that takes them from the platform is seen. In a real station it is still to be tried.

Whoever gets off a long train further along the platform than its line ends is on the way (`TripFollower.onArrivalPlatform`), as on the web
(`apps/web/src/app/arrival-platform.ts`): up to 200 m straight on from the line's end, beside it as far as a position may be off a walk (45 m with good GPS), for five minutes or until they have gone down their walk. The engine is
asked for the way from where they stand; until it answers, or without an answer, the metres along the platform are added to the walk. Where the next train leaves from the same platform (the walk stays on it,
without stairs, and 50 m of it are left at most) they are at it already, and nothing is asked. Trains only. The
platform's own length is not known: the known edges are single points.

### Being there

Who stands on the platform or at the stop of their next ride is told to wait, not to walk or to hurry ("Hurry" goes as soon as two good fixes have them stand there, also while the station still has them on the stairs to it); the line ends, and no other way is asked for. One answer says so for all of it, also before the
planned start: `TripFollower.isAtBoarding`, by the rule `boarding` in Rust (`engine/rust/crates/rules/src/boarding.rs`).
They are there by standing for some seconds near it: a train's platform goes on for 200 m to both sides, a stop for the length of a tram to both sides of its point (which lies at one end of it), and from where the walk to it ends to where the ride begins (the two ends of a tram's platform can be 100 m apart). They are not while another platform is nearer (across the track, on the other side of the street, the next bay), with the station's model
seeing them on another level or surely on another platform, or still on the platform their train brought them to. One fix that hops does not have them leave: that takes 8 s more than 60 m off, two fixes more than 100 m off, 20 s on another platform, or the station's model, which had them there, having them somewhere else for 3 s. Another platform for the ride is another place, and what the station said of the old one is over. At a known other stop in the street they are not there either, however little of the walk is left. Below ground the station's word holds them on their walk also after the ride has left, as long as it sees them walk (to 30 s after); the last fix from the train, or one older than 10 s, does not keep it from leading them (`TripFollower.stationFix`).

## On the screen

The map in full, turned the way they go; at its top the trip's bar (back, departure, the lines with their place on them, arrival). The sheet at its
lowest says what to do now, to be read at arm's length: a very large heading, the platform with the line and where it goes, one grey line with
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
its foot; where the journey no longer works "Find another way" takes Recenter's place, as the one filled button. A question ("Looks like you're on …") is
glass under the bar, whatever the sheet shows. Everywhere else the strip says how it goes, and a tap on it leads back.

**Start** goes to where they are at once, however long before the trip: as close as one walks (up to one zoom level further out for the next bend to be seen; chosen once the sheet is at rest, and once more only if it comes to rest clearly lower), tilted, turned to where the
phone points. While the compass is disturbed (`FollowCam.trusts`) the map is turned the way the trip goes. Until a position comes it goes by the timetable: at the trip's first place before it begins, then along the trip; the location button does not say
that the map follows (`FollowCamera.isHere`). A move by hand ends it, the location button brings it back.

**A vehicle's card** has a way out at every height, whether it is followed or only open: the round ‹ at its top left (the same as in the bar of a trip under way), the ✕ of the small card, a swipe down (`AppModel.leave(vehicle:)`). The map stays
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

**In a vehicle, without a journey**: the vehicle they are in (below) is only as good as the fixes. While the app is in sight and the fixes say that they are going, and for 4 min after, it wants ten metres, each fix as it comes (`LocationNeed.vehicle`, `wantsGps` from the rules; before, it
was 100 m and every 25 m). Out of sight, on foot and at home nothing more is asked for. It costs battery only there; how much has not been measured.

Awake is not busy: out of sight and before its last half an hour, the trip is looked at every 15 s instead of every second (`pauseS`), and at once when it goes live or an alarm comes.

**The screen** stays on from five minutes before the start, while they walk, wait, change and are soon to get off (`keepsScreenOn`). On a ride with more than three minutes to go the phone locks as
it always does; in Low Power Mode also while they wait.

The [shared rules](../../../docs/shared-logic.md#following-live) say when to look around for another vehicle, and which one it is. The same rules rank the trips for “Which train am I on?”.

**On another vehicle of the planned line** (the rules of [journeys.md](../../../docs/journeys.md), "Another vehicle than planned") that stops at the same stops from where they board to where
they get off, the ride goes by that one's own times and platforms from then on ([the rules](../../../docs/shared-logic.md#a-journey-and-its-live-times) write them into the journey): arrival, step rows, alarm, Live Activity, widgets, "Replan" and
what is kept for after the app was ended. It is not asked, only said once. Its trip was asked for to tell the vehicle, and takes the planned one's place in the live times. With a change to come the way
on from it is planned once, and offered where it arrives at least a minute earlier. Until the vehicle is told for sure, and out of sight, where no vehicles are asked for, the planned times stay.

**The network** comes and goes in tunnels. "Offline" is said after 10 s without one. Once it is back the live times are asked for at once, at least 5 s after the last time;
what is under way then is waited for. This, when they are asked for at all, how closely GPS is, whether the screen stays on, when the trip is over and whether it goes on after a start
is decided [in Rust](../../../docs/shared-logic.md#following-live), for all three apps (`follow/round.rs`).

With **location off** the app gets no time at all once the phone is locked. The page says what that means, and the alarm for their stop what its time goes by: "planned 12:04", or "last known: 12:09"
where a delay had been heard of.

## Reminders: what is promised

In the background the app gets time only through location updates, so whatever has a known time is **booked ahead** with iOS:

- **Time to leave** (the bell on a journey): one minute before. It moves with the live times while the app is in front, wherever in it they are: as long as one is set
  that has not come yet, `LiveStores` has that one journey asked for every 5 minutes, and from half an hour before its start on every 30 s; half as often in Low Power Mode
  (`JourneyStore.keepAwaited`; a followed one has its times from the tracking). The app uses one local `Refresh` request and keeps the last known times if it fails. The reminder has **its own journey** for this (`JourneyStore.awaited`), apart from the list and
  from what is open: those are gone once they are back on Now, on another trip, or planned again without the cancelled train. A new plan of the same rides on the page takes its place, with the live times that came with it. It is kept on the device with the reminder
  (`KeptJourney`) and made again from that after a start; until the engine has answered, what the reminder knew stays. Where a ride is cancelled or their stop left out **that is said at once**, while there is time for another train, and once (`santiago.off`, a banner too while
  the app is in front, and then the only one to say it, VoiceOver too; a tap opens the journey with "Next at 04:08", also after the app was ended and though the planner has it no
  more, `reopen(_:orShow:)`). The time to leave is then taken back, and booked again should the ride run after all; when that is too late for it, "Your journey works after all" says so
  until the train has left. It is kept over a restart with its journey, so that "Start" works after one. For a journey started long before it leaves, it stays (or is set) until the trip is live, half an hour before.
  There is one departure reminder at a time. Following a journey leaves one set for another trip alone (home in the evening, on the way to work), and then sets
  none of its own. "5 more minutes" is known until it comes again, and the live times leave it.
  Beside a reminder set for another trip meanwhile it comes on its own (`TripReminders.snoozed`), and goes when its own trip starts or is dropped.
  Closing the trip's page or planning another trip leaves the reminder in place. It ends when it fires, the traveller cancels or replaces it, or
  its trip starts. Until then **Now** shows where to go and when to leave below the cards (`LeaveReminders`). A tap opens the trip, the ✕ cancels the reminder.
  With the app out of sight it stays at the time last known.
- **The last way home**: half an hour before it is time to leave, where "Remind me" was tapped on its line on Now ([now.md](now.md), "The last way home"). A tap plans it.
- **Two notices for each ride**: one to get ready, one when it is time to get off. Both are a banner with a sound also while the app is open in front.
- **Get off at the next stop** (the first one): 90 seconds before the arrival (`Guidance.soonS`), and **never while the vehicle has still to leave the stop before theirs** (`beforeLastDeparture`): on a short hop it comes as the vehicle leaves that stop.
  Who sits at the front of a long train stands far past the stop's point. So by position it has left once they are 200 m past it on a train, 100 m on a metro or rack railway, 40 m on a tram or bus, but never more than half way to theirs; or sooner, once they stood
  there and two fixes in a row have them on the move (rolling in is not setting off). Without a fix the time it leaves there says it. The app buzzes, and a notification is booked for the same moment, in case the app cannot, with or without a position. The Live Activity says "Next stop" from that second on, too (`Guidance.isSoonOff` is the one that decides).
  Whichever comes first silences the other, over a restart too (`TripFeel.remember`). **While a fix of the last 15 s, good to 50 m, says how far it still is, that alone counts** (`Guidance.isMeasured`, `isClose`), and not the times: a vehicle that is late without a word of it puts the booked one off for as long
  as the fixes have it before that stop or more than 90 seconds away (`FollowWire.Exit.far`), also after the time it should have been there. Should they cease, or get poor, or iOS end the app, it comes for when the vehicle can be there by the last good one: the way that was left, in the time it is planned to take, less a tenth for what a late one makes up (`FollowWire.Exit.comesAt`). If a fix then has the stop far off still (out of the tunnel), that was too early: it is told once more as the stop is near, and by the times alone not sooner than five minutes after (`Stop.early`, `TripFeel.blind`). Live times move it. (Up to version 16 it could be said five minutes before, on a line with a stop a minute four stops too early.) It comes even
  if the app is ended. Once it has come and the arrival is then at least five minutes later than it said (a train that stands on open track), it is booked again, and says the new time.
  The others need no such thing: a change is said again whenever it changes, and after "Time to leave" they are on their way. GPS brings it forward only once the stop is less than 90 seconds away: on a nonstop train it is the next stop all along.
  Less than that by the time it is due, or by the share still to go of the way from the stop before (`FollowWire.Exit.near`): on an earlier vehicle than the planned one the stop comes long before its time.
  With the app on screen the banner comes over it, by where they are, and the app buzzes with it; the one that was booked is taken back. If the app has not said it by the alarm's time (no position in a tunnel, Low Power Mode, "Vibrate before your stop" off, or
  the app was ended) **the alarm is heard over the app**, and no buzz follows for the same stop. Where notifications are off the app buzzes at that time.
- **Get off now** (the second one, [`get_off.rs`](../../../engine/rust/crates/rules/src/get_off.rs)): as the vehicle comes into their stop, on every ride of the trip. By its true place where a good fix says it (some 8 seconds before it halts) or where the vehicle they are in is known to stand there
  (`OwnTracker.stands`: not at the lights or at a signal before it; where that cannot be told, after 8 seconds at a stand within what the seat, the halt and the fixes explain, and not before it was expected there; a train that stands further off is never taken for there by the clock); else 8 seconds before the arrival as it is expected, booked ahead with iOS, so it comes although the app sleeps or was ended. While a fix has the vehicle far from the stop, or has them on foot before a ride that by the forecast has gone, it waits, and one that came by the times alone too early comes once more when it is there. The Live Activity and the strip say it from the same second on (`TripReminders.isGetOff`), and where notifications are off the app buzzes. A ride that left without them stays away when the fixes cease. Nothing is booked before the question for the permission is answered, and all of it once that is given. Who is off the vehicle at that stop before anybody has said it is
  told at once, up to 90 seconds after the arrival. **"You have arrived" never comes without it.** It has an id of its own (`santiago.now.` and the ride's), so one ride has one of each however often it is booked, and it is kept over a restart. The Live Activity gives no alert of its own: nothing is heard twice.
- **Platform changed, ride cancelled, stop skipped, ride missed**: found out from the live times (every 30 s), a missed ride by the clock and their place alone, while following, so only as long as iOS
  lets the app run. The notice for a missed ride is the native app's own; the web says it on the page only.

What is booked is kept on the device, and so is the followed journey itself, with the lines of its walks and what was last heard live of its rides, without their lines (`KeptJourney`): made away from the main thread and in order, as it begins, whenever a
time, a platform, a cancellation or a walk of it is another, and as the app goes out of sight. Delays, platforms and alarms are so by the live times from the first moment, without a network too. It is **written on the main thread, always**: `UserDefaults` tells
SwiftUI of each change on the thread that makes it, and SwiftUI waits there for a lock the main thread holds while the app goes to the background. In version 15 the main thread waited at that moment for the
queue that wrote: both stood still for ever, and iOS ended the app. Nothing the main thread waits for may write `UserDefaults`.
If the app was ended on the way, **it goes on with the journey by itself when it is opened**, without a question (`TrackingStore.lookBack`), also from its icon. It asks ("Go on", "End") only where the trip should be over by now, where they are clearly somewhere else
(a fix of this moment, exact to 50 m, more than 3 km from all of its way), and where it was not found. As it starts the app seldom knows where they are, and nobody waits for that: the journey goes on at once, and **the first good fixes after that decide** (`Show.elsewhere`):
one on its way is enough to go on, two that agree, at least 5 s apart, have them clearly somewhere else (a single one may be wrong). Then it ends and is offered instead; its alarms stay until they have answered. What they have put into the planner meanwhile is not written over: it is offered then too. Not after they have answered "Go on". Is something else open once it has been brought back, by a link, a widget or a tap in the meantime, that stays in front, and the strip over it says that the journey goes on (another trip there is asked about first: there is one at a time). It shows the journey as it was, at once and without a network (`JourneyStore.goOn`), **from where it
starts and not from its first stop**, or the walk there would be missing from the map. Its live times are asked for as ever, also those of a ride that should be over by now but was not heard of since
(it may have become later meanwhile; for 6 hours, and not where the engine knows nothing of it), the others of its trip once their list is opened, for the time that was picked (`KeptTrip.asked`; the journey is one of them). "Your location" is where they are by then. A journey that should be over is asked for once more before it is given up,
and so is one the app slept through; where the engine is not reached, what was heard last counts.
**A trip ends by itself** 10 minutes after they have arrived, or half an hour after its end once its live times have been asked for up to then (`Show.over`; the position updates end with it: out of sight
the app runs on until that last question, and no longer). Where they are holds the end back only while a ride is ahead or something is heard: who stayed behind does not keep the trip going. A walk that was asked for
again from where they stood is asked for again with the next position. One kept by an earlier version is looked for by its rides (or one with others before or after them); where it is not
found the alarms stay, and the card says that they will still come. "End" takes the alarms back, as does starting another one, and the end of the trip: looked at whenever the app comes to the front.
A reminder's journey is looked for from its start too (`keepable`); only a saved one, which may be opened anywhere, is from the stop it boards at.
A tap on the Live Activity goes on without asking. "Find another way" on a notification goes on and then plans anew from where they are, or after 10 s without a position. Alarms no trip knows of are removed.
Without a network (a tunnel), or when no live times have come for 75 s, the page says so under what to do now, and the Live Activity too: "Offline · check times at the stop",
"Live times unavailable" (`JourneyTimeline.stale`, as on a journey's page). Once the network is back they are asked for at once.
A journey planned on from another one has answers of its own: what was asked for the one before is dropped (`round` in `TrackingStore`).
"Replan" and "Update route" take each other's place (`OneByOne`): the later choice wins. On board "Replan" plans on from that vehicle, as below
(`ridesOn`; not where it is cancelled, or leaves out the stop they were to get on at and no position shows them on it), else from where they are. Both plan from the trip as it was at "Start"
(`FollowedTrip`: its ends, the vias with what is left of the stay begun), never from the fields of the timetable page, which may be closed or on another
trip by then. The options are the settings as they are at that moment: step-free chosen on the way counts for the next new way or walk. It is kept on the device with the journey. With the new way the page is on this trip again; without an
answer it stays as it was.
**Other stops on the way** (`changeVias`, `TripViasSheet`): "Add a via stop" in ••• is the search; with vias there it is "Change the via stops", a list with
their stays, order and room for one more, applied as a whole by "Done". It plans on from the vehicle they are on (`aboard`: by GPS past the platform they boarded
at, without a position by the live times, and so with one coarser than 150 m, also where it lies on the line), else from where they are, without a position from the stop they got off at last.
Where the last good position had them off the way, or left behind at the stop (`strayed`), the live times put them only on a ride that leaves after that position, late ones by their live time, and whose stop they can have
walked to by then at their own pace with a minute's room, or on one after it (`mayRide`); never on one that is cancelled or leaves out the stop where they get on,
nor on those after it, unless a good position has shown them on one of these. Where there is none, both ways of planning on begin where the last good position had them, off the way or on it (`startAgain`); it is only in memory.
Whether they wait for a new one first, where it begins, which vias are still to come and what is left of a stay the rules say (`another`). It leaves now, unless the trip has not begun:
then its time stays. Vias that are behind are not listed; they go from the trip once there is a new way, and that is said. Of one they stand at, and
want beside others, they are asked "Have you been to …?": the engine plans nothing through it from so near. Without a way on the journey stays as it was, with its vias, on the timetable page too. The list closes when another way is found while it is open.
A journey from on board starts at the stop passed last (`boarded`): kept, saved and shared it is found again from there, while the page still says where the trip
began. Whatever is planned meanwhile, the trip under way is shared with its own ends (`JourneyStore.share(_:of:)`). What was said of the stop to get off at is not said again where that stop is the same (`TripFeel.goOn`).
Where the engine plans by any place, a spot on the map can be the next one: "Pick a spot on the map" (`MapPick.underWay`: the guide makes way for the tap and comes back, what was changed in the list
goes with it), or "Via here" on a dropped pin's card (`TrackingStore.goVia`). With another trip planned right under that card it is a stop of that one.
"Start" on another journey asks first, on that journey's page, whether the one under way is to end (`TrackingStore.open`, `EndFollowing`); not once they have arrived.

They are time-sensitive with sound; buttons: Start, 5 more minutes, Find another way. Permission is asked when the first one is wanted.
**Cannot be promised**: a change that comes up while the app does not run (before following starts, no reception, ended by the traveller); an alarm
moved by a delay the app has not heard of; anything where notifications are off (the page says so, with a button to the system's Settings). That needs a push server. The App ID needs the Time Sensitive
Notifications capability; without it they are ordinary notifications. Settings: the alarm to get off comes with "Vibrate before your stop" or "Trip on the lock screen", the other notices with the latter.

## The Live Activity

`TripNow` is all the activity gets. **The app writes every word** (`TripNowMaker`), in its own language, so the extension needs neither the texts nor an App
Group; what it looks like is in `SantiagoShared/Views/TripViews.swift`, where the app can show it too.

Two questions have the same two places in every state, as large as each other: **where** (on the left: the platform's sign, or the stop to get off at) and **how long
until then** (on the right). Over them stands what to do, and what the time below is of ("Leaves 07:53": without its word, 7 min beside "Walk 350 m" is how long they walk). Under them
is the line, or what comes "Then", and at the foot the trip as the line `JourneyPill` has, with the traveller on it, and the arrival. So:

| State | Where | How long until |
|---|---|---|
| Before the trip | the stop to walk to | it is time to leave |
| On the way to a ride, a change | the platform, with its level if it is not at street level; from far away the stop | it leaves |
| Too little time | the same | the clock is orange, and red once it is too late |
| On board | the stop to get off at, "Next stop" once it is; under it the next line and its platform | it is there |
| Next stop (the last 90 seconds, from the second the app buzzes and the first notice comes) | the same, with both platforms, "11 → 41/42" | it is there |
| Get off now (from the second of the second notice, as the vehicle comes in) | the same; its sign stands on petrol and the clock is petrol, as in the small island | |
| Missed, cancelled, no time to change | red: what it is, and a button to find another way (`FindWayIntent` opens the app and plans) | – |
| No news for 4 minutes | the same, with "As of 20:29" | grey; it runs on, but they stay where they were on the line |
| Arrived | the place | – |

- An hour and more before, the clock is the time itself, then "24 min", in the last five minutes "4:12" (`TripNow.left`): "24:10" beside "21:14" would be read as a time of day.
  It runs by itself. The system has no clock of minutes that is short enough, so this is the one of minutes and seconds with its seconds cut away (`MinutesClock`). In the extension a clock that runs takes all the width
  there is, and with `fixedSize` so much that the card is empty: it lies on digits nobody sees, which give it its width (`RunningClock`).
- What has no room goes by what it means, from the end (`TripNow.shorter`): level, then time; "11 →" before either. A long name gets smaller, then has two lines. Nothing ends in "…".
- The card is the opened island: solid black with the island's colours and margins, by day too, in StandBy and on a display that is always on. (On glass the grey words are lost on a bright photo. It paints the black itself: iOS lets the wallpaper
  through `activityBackgroundTint`. How round it is iOS decides: behind a rounder shape of our own its glass shows in the corners, and nothing hides that.)
- In the island: the platform, on board the vehicle's sign, and the clock; before the trip the time to leave, and where it no longer works the line.
- What is said goes out at once, distances every 5 s at most, the place on the line in steps of a fiftieth of the trip (every 20 s to 2 min, `ActivityPace`).
- At most 160 points high (iOS cuts the rest), so text grows up to `xLarge` only.

Its buttons are `LiveActivityIntent`s that run in the app (`TripActivityActions`): **Next** (the arrow) shows the step after for 15 s, its platform only outlined. **End** stands beside it
during that look ahead, where nobody touches it by chance. iOS ends an activity after 8 hours, and lets a new one start only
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
it and the ground are in each frame; `node apps/ios/scripts/vehicle-trace.mjs file.csv` says how much that jumps.

## The vehicle they are in

Whoever sits in a train, tram, bus, ship or cable car sees themselves in it: it is drawn where the phone is, not where its times would have it, and the dot stays at one place in it. With and without a journey (`OwnVehicle`, pure and tested
below it). It is fed with the fixes the app gets anyway (`GpsMode`) and the vehicles of the map's answers.

The rules are [in Rust](../../../docs/own-vehicle.md), the same for all apps, and so are the names below that are not in this table (`detect.rs`, `ride.rs`, `start.rs`, `tracker.rs` in `engine/rust/crates/rules/src/own`). Here are:

| Where | What |
| --- | --- |
| `OwnTracker`, `OwnRide` | What the rules are told, and what they thought last. One tracker is one session in Rust: a copy of it is the same one |
| `OwnWay` | The app's hops as the rules read them, with the survey of the tracks, and back. The pieces that are drawn are kept until the way is laid anew |
| `OwnPlan` | The followed journey's ride for the map, and its times put right |
| `OwnClock` | The engine's clock without its jumps: each answer has it up to two seconds elsewhere, which is 80 m of a fast train. It goes over into the new one within 40 s, and never back |

- **Vehicle data** comes from local snapshots. Shared Rust rules select public or cache-only queries and set the next poll time. The app cancels superseded requests and discards replies from earlier generations.
- **Asked for** are, while they go somewhere, also the vehicles 3.5 km round the map's view: a fast train that is 40 s late is 2 km further on by the engine's times, and was in no answer. Once it is known it stays on the map without an answer, too.
- **Which one**: each vehicle near them has one number, the logarithm of how much likelier it is that they are in it than in none. It is the sum of three: its **place** (how far beside its way they are on average, against a road or another track there), its **times** (most are nearly in time, some late, few
  early, and none leaves a stop before its time; what it was held for on the open line does not count against it) and its **stops** (where they stood when it was at one, each time at the same place in it; those it went through; halts elsewhere). The ride of their journey has 3 more, the one they are in 2 more. The one that has at least 4, and 2 more than
  every other, for 4 s, is taken. Rather none than a wrong one: without a journey, until it has stood at a stop with them on their way, it needs 5, and it is not taken where they are more than 12 m beside it or where another one that is late could be theirs (then it has to be 5 clearer than that one, and 3.5 from the second stop on). In the street the place says next to nothing, and it takes a second stop.
  One that would be more than 10 min late is never theirs unless somebody knows of it. They are not taken out of the ride of their journey for one on the next track unless that one is 5 clearer, or left the stop where theirs stood last.
- **The first metres** (`OwnStart`): who stood at a stop and goes off along the way of a vehicle that is due there, faster than anybody on foot (2.7, then 3.3 m/s after having stood, and 8 m on; an iPhone gives no speed at all while it rests, which counts as standing; without any speed four fixes one after the other, each further away, 40 m or more), is in it at once: the ride of their journey up to
  2 min before its time and 10 min after, any other only where they came on foot and had waited, 1 min before to 3 min after. Another one has to be 2 clearer than that of their journey to be taken for it, and 2 clearer than any other without one. **It is on trial** until the rule above says so too (for the ride of their journey that needs 20 m and 4 s) and they have gone faster than anybody runs (7 m/s) or
  farther than the platform: no times are written, any clearer one takes its place at once, and where they stand or walk again before, it goes without them, and may be theirs again. For a minute and a half the others around are still looked at each second.
  A tram or a bus is not what they set off in harder than 1.45 m/s² for 4 to 7 s after they stood (`OwnStart.isTooHard`): that is a car beside it. Such a start ends the trial, and speaks against it afterwards too.
- **The vehicle comes to the phone, never the dot to the vehicle**: as they are taken into it, it is drawn from where it was to where they are within 1.2 s (`OwnRide.Entry`), and the dot goes on from where it was, only forwards. The camera goes over as slowly (`FollowGlide`).
- **Out of it** they are (`OwnRide.Out`) when they are clearly beside its way (farther than four times what the fix may be wrong, so rough fixes count too), when they go on foot beyond the ends of the standing vehicle, when it should have left the stop where they still are 75 s ago (3 min where the train turns round, and on a ship, 10 min before the stop where their journey gets off, 60 s at that one), or when for
  40 s it is likelier that they are in none. A train that waits on the open line keeps them. The one they got out of is not theirs again for 15 min while they are within 300 m of there (800 m where their journey gets off): it goes on past them. Nor are they in it further off while it would have to be over 2 minutes later than it was as they got out. Another one has to be clearly better for 16 s. What they were in before a stop where they could change says nothing against the one they got into there.
- **By their steps** (`OwnTracker.step`, `StepWatch`): from two minutes before the stop where they get off the phone's step counter and height are read, only where motion is allowed already. Ten steps, later than 5 s after the vehicle came to stand there (18 where only its times say that it does: no fix below ground), or 5 with 2.5 m up or down, and they are out of it. Steps in the moving vehicle, or at a stop before theirs, say nothing. The trip is told of it in the same moment (`OwnVehicle.walkedOff`): at its next look the dot would have been back at the last fix for up to a second.
- **At a walk** (`OwnDetect.isWalking`), where no steps are counted or they come late: once the vehicle stands at the stop where they get off, 8 s at 0.5 to 2.3 m/s and some metres on are enough too. In the open they are let go 8 to 10 s after they began to walk.
  That one moment is `OwnTracker.gotOff`: which vehicle, at which stop, when, and where along the platform they sat; the trip goes on to the walk with it (`TripFollower.gotOff`). Without a fix since then the dot stays where they got off, no metres are said, and whether to hurry is reckoned as if they had walked since.
- **Held before the stop** (`OwnRide.isAt`, `isSurelyAt`): where it stands is measured against the platform, the place in it and the fixes. A tram further off than these explain is at the lights, and nobody is let go there unless it stands for a minute; a train is not for that either (`OwnRide.isGuess`: that long a halt is no proof, so the rules of a held one apply). A train may halt tens of metres off its mark, and its last coaches stand as far before the platform's middle as at a signal, so there are two grades: surely at the stop within 35 m, once the seat is known to 30 m; else it only may be, and the clock decides: up to 5 s before it is expected there it is held (`OwnRide.isHeld`; that it ran early so far does not count, one that is early waits there). Then 30 steps are needed and not 10, 16 s at a walk and not 8, by time alone it is let go only after ten minutes, its stop is said to be still to come, and the station's ways take them out of it only after 30 steps counted there (`OwnTracker.walks`). From its time on it counts as there: 10 steps, 8 s, a minute. So a train that is held past its time at a signal with its front along the platform lets go of who walks about in it, or after a minute. If it goes on (over 3 m/s), it was a signal, and all is counted anew from where it stands next.
  What place alone cannot tell: a short train, or one in which their seat is not known yet, held with its front along the platform already.
- **Off it too early** (`OwnDetect.isWalkingAway`, `OwnTracker.gotOffEarly`): at a stop before theirs, 8 s at a walk and 15 m further away from the line. The trip says so once (off the way, with the way to look for a new one), and no notice for that ride comes any more, until they ride again or come to what follows it (`TripFollower.leftEarly`); after the last ride they have arrived once a good fix has them at their stop or their destination. A vehicle that creeps for a minute is no proof of it: before their stop the pace of somebody on foot counts only beside the line (`OwnRide.needsProof`). Whoever was let go anywhere but at their stop is put back, however late it has become, once good fixes ride along its way for 20 s (`OwnDetect.isRiding`).
- **The trip goes by the vehicle** (`TripFollower.hear`): while the tracker has them in the journey's vehicle they are on that ride, also while the fixes are past the stop's point as it rolls in, and never told to get on it or to walk. While it has them in none and a good fix has them standing or walking, they are not on board, whatever the times say: a ride that has left is missed as soon as it is measured leaving, by a forecast alone 4 minutes after its time (2 where a good fix has them over 50 m from the stop of a tram or bus: they sit in none that stands there), and stays missed, without a position too. Its notices are taken back only when it was measured leaving, or 8 minutes after its time; one measured leaving stays gone when that news is old, until they ride in it or it is put off by more than a minute. Which ride was missed, left too early or ridden is kept with the journey over a restart, by vehicle and day and without a place (`TripOutcome`). Who waits at the stop is told to walk there again only from 50 m on, not from 30.
- **In a station with ways of its own** one of the two says where they are, never both: the vehicle while it goes, the station's ways once it stands at a stop or, out of sight, has come to the one where they get off. Then they are out of it (`OwnTracker.walks`), and a vehicle is only looked for again when they go faster than on foot.
- **Its length** is only a guess for a train: who sits far in front is not thrown out for it.
- **Two parts of one train** that go the same way at the same time are one until they part.
- **The train of their journey, or the next one of the line?** Who follows a journey and comes a quarter of an hour behind its train sits in the next one, if somebody has seen that train at a stop within the last 5 minutes (`OwnPlan.isSure`: then at most 5 min late, else 30). While they are in none, the tracker is told of all the vehicles
  near them, also from further off, where the map has only the journey's; once it is sure of the journey's, only of that one: the others cost it nothing. Where nobody knows anything of either, the planned one is taken, but as long as that is doubtful its times are not written into the trip.
- **A line that crosses itself** (spirals): after a gap it is the pass that lies in their direction and near where it should be by then; far from there a second fix has to say the same.
- **Where it is**: a filter of place, speed and change of speed along the way, by the time each fix was taken, moved on to now. What is shown follows that and never goes back; too far off to catch up with, it fades out and in. As they get in the dot waits where it was for the vehicle to come up; only one that would hang more than 25 m ahead goes back to it, after 4 s.
- **Without a signal** (4 s) it goes on at the speed it had, which goes over into its usual one within some minutes, and as late as it was: a train five minutes late is not in time at the end of a tunnel. Its times are called predicted then, not observed. It halts at its stops. The first good fix after a tunnel says where it is, and where fixes that go along its way say for 4 s that it is far from where it was thought to be, it is there.
- **The seat**: in the middle at first. At each stop the train stands at its place at the platform, so the phone tells where in it they are, each time a little surer. It is put right only as the train goes, slower than anybody sees.
- **It is right, and the others make way** (`VehicleLayout.own`): it is never moved aside, cut short or held back; one that would be in it is.
- **On the map**, flat and in 3D, the dot and the camera are carried by it (`MapModel.Carried`: which vehicle, at which metre of it), at the height it runs at, so on a bridge and in a tunnel too. On a trip `FollowCamera.vehicle` is that very place,
  frame by frame (`LiveVehiclesStore.carried`), and the camera rests while the vehicle stands. Its badge is above the dot, which hid it, wherever in the train they sit; the ring under the dot goes with it.
- **Of a long way** between two stops the engine tells only the part around the vehicle, another one each time: `OwnWay` puts them together.
- **The times of the ride** follow it: every 5 s its stops to come are reckoned from where it is (what it is behind in the middle of a long way counts the less the further the next stop is, but for what it was held for; it leaves none too early, and makes up at stops where it would stand longer; while it stands at a stop it is as late as that stop's times say), and where one is 15 s other than said the journey has it: sheet, strip, alarms and Live Activity. A time that was said changes its minute only when it is 20 s beyond the edge, and "+1" comes from the same rounding as the clock. They are written only while it is sure that they are in it, and never beyond the stop where they get off: else the engine's stay ([in the rules](../../../docs/shared-logic.md#a-journey-and-its-live-times); the app hands over `OwnTracker.times`). A train of their journey that is held at a stop before that keeps them, and goes no earlier than now, as long as good fixes say that the phone stands still; else they are given up 15 s after it should have gone. The times of the stops it has left stay as they
  were seen (`OwnTimes`): "Get off" goes by how long it takes from the last one.
- **Only what is new is worked out**: a vehicle's way is put together while they go and not while they sit still, and one that an answer tells of as before costs nothing. `OwnTrackerTests` measures it with 300 vehicles.
- **All the others stay on the map** while a journey is followed, from zoom 14 on as without one (and where Settings has live vehicles on): `LiveVehiclesStore.showsAll`. Asked for is what the map shows, and further off only the journey's own. Of more than 300 their own and the journey's are never left out, their tracks and heights are worked out first, and
  only while their own one moves in the picture is every frame drawn. The others are paler only beside one that was chosen to be followed on its card.
  What that costs, on a train at 36 m/s with the camera going along (`own-ride-meter`, optimised build, simulator on a Mac, twice): with 300 vehicles they take 2.4 ms of the main thread in each picture, their own alone 0.2 ms, 60 pictures a second in both; laying all 300 anew, up to 20 times a second, takes 4 ms at once. Taking the answers in costs under 1 ms a second. The 300 are filled up with copies of the vehicles near the train; no phone has been measured.
- **The ride of the journey is always drawn**, from its own trip where no answer has it (`OwnPlan`). From further off the box the vehicles are asked for goes round the ride under way and is widened only as far as the engine answers (`LiveBox.watched`, `LiveBox.isAskable`): with a long second
  ride it had been too large, and no vehicle came at all.

**Replayed** (`OwnRideTests`; which vehicle they are in: `engine/rust/crates/rules/tests/own`; the same rides every time, with fixes that are 5 to 12 m off, change slowly in that and come 0.3 to 1.5 s late, and an engine that is wrong by 12 s more or less at each stop). Metres between what is drawn and what is true, on
28 December 2026, with more rides than the tests have and also on rides that nothing was tuned on:

| | The dot, half of the time / 95 % | The train | By its times alone |
|---|---|---|---|
| Good signal | 5 / 13 | 7 / 25 | 290 / 1060 |
| Stands on the open track | 4 / 14 | 8 / 24 | 136 / 768 |
| Eight gaps of 6 to 20 s | 5 / 16 | 8 / 24 | 98 / 450 |
| 3.2 km of tunnel between two stops, all of the ride | 5 / 96 (at most 420) | 6 / 93 | 194 / 851 |
| The phone gives no speed | 6 / 17 | 8 / 23 | 108 / 478 |

The train is less exact than the dot: how far from the middle of the platform it halts is not known, and that is what the seat is learned from (off by 4 m in half of the rides, 18 at most). It never went back.

| Recognised (ten or twelve rides each) | Found | After (from its departure), half / the last | In a wrong one |
|---|---|---|---|
| The ride of a followed journey, three other trains around | all | 19 / 20 s | 0 |
| No journey followed, the same trains (one overtakes) | all | 33 / 216 s | 0 |
| A minute and a half behind its times | all | 77 / 102 s | 0 |
| A train at each edge of the platform, off at the same time | all | 101 / 103 s | 0 |
| A train four times as long as the app thinks, in its first or last coach: journey · none | all | 19 / 27 · 45 / 77 s | 0 |
| A bus | all | 77 / 139 s | 0 |
| A car behind the bus | – | – | 0 |

**The hard ones** (now replayed in Rust, `engine/rust/crates/rules/tests/own`, whose README says how to make all of them): what a phone, a drawn line and an engine can do wrong. Twelve rides each; none was taken out of the train they sit in, and none was in a wrong one. Where a ride of a journey and one without differ, both are there (journey · none).

| | Found, half of them / the last (s) |
|---|---|
| Fixes 60 to 150 m off for a minute that say 20 m | 19/21 · 202/239 |
| Cell towers, 200 to 500 m off, each tenth fix | 19/21 · 203/231 |
| A fix every 5 to 30 s | 48/62 · 218/276 |
| No course, no speed | 18/19 · 211/327 |
| Fixes up to 4 s late, the clock jumps by 2 s | 21/24 · 214/245 |
| The line drawn 5 to 15 m beside the track | 19/55 · 215/251 |
| Goes through 1 or 3 of 6 stops on request | 19/21 · 168/206 |
| Walks 60 m through the standing train | 19/20 · 209/237 |
| All of it, a fix every 2 to 8 s | 23/53 · 230/438 |
| A tram in traffic | 16/130 · 114/196 |
| Held 2 to 6 min on the open line | 75/301, without a journey |
| 45 km without a stop | 49/212, without a journey |
| A long way ridden slowly at first | 75/180, without a journey; 10 of 12 |
| In the next train of the line, the planned one was seen in time | 32/65 |
| …and nobody knows of the planned one | 32/65 |
| …seen in time, the app out of sight: only the planned one is known | none |
| The planned one is 20 min late and nobody knows | 68/91 |

| In none of them | Taken to be in it: rides, the longest |
|---|---|
| A car behind the tram | 2 of 24, 391 s |
| A bicycle behind the tram | 0 of 24 |
| A car 9 to 25 m beside the railway, along with a train | 0 of 36 |
| …with bad fixes | 0 of 36 |

**Rides drawn at random** (`OwnRides`, `OwnRidesTests`): line, stops, lateness, halts, the train's length, others beside it and behind it, a journey or none, changes, getting off early, the errors of the phone, gaps, all by the number of the ride. The rules were tuned on 1 to 6000; these are 30001 to 33000, on which nothing was tuned, with the rules of version 17 and of version 18 (29 December 2026).
By hand, for the numbers of the rules (what each ride comes to is tested in Rust): `OWN_RIDES=30001-33000 apps/ios/scripts/test-logic.sh --filter manyOfThem`, one with all that was thought of it: `OWN_RIDE=399`; with `OWN_NONE=1` everybody is in a car beside the line. `nothingBreaksIt` feeds nonsense (`OWN_BREAKS=600`). Who changes the rules takes other numbers for the table.

| 3000 rides, 1364 with a journey, 1342 without, 294 in none | Version 17 | Version 18 |
|---|---|---|
| Times written though they were not in it: rides, the longest | 63, 380 s | 19, 117 s |
| Of the time they are shown in the vehicle they sit in, its times are given for (else the engine's stay) | 95 % | 94 % |
| …with a journey · without | 95 · 96 % | 94 · 94 % |
| Where one is given: at the next stop within 30 s, seen · without a signal (the engine's alone: 62 %) | 90 · 88 % | 95 · 93 % |
| …with a journey | 89 · 88 % | 95 · 95 % |
| In a wrong one for more than 5 s: with a journey · without · in none | 8 · 33 · 5 | 3 · 35 · 3 |
| The same rides, all on the road beside it: in a wrong one | 32 | 21 |
| Let go later than 90 s after they were 50 m clear of it | 140 of 1244 | 43 of 1266 |
| …half of them / 95 % | 22 / 138 s | 0 / 71 s |
| Taken out of theirs though they sat in it | 32 | 32 |
| Never found: with a journey · without | 81 · 374 | 57 · 364 |
| Found after, half / 90 % | 36 / 421 s | 39 / 423 s |

Since then the first metres count (`OwnStart`). Others that nothing was tuned on, 33001 to 36000:

| 3000 rides, 1321 with a journey, 1361 without, 318 in none | Version 18 | Now |
|---|---|---|
| Found after, with a journey, half / 90 % | 22 / 104 s | 13 / 89 s |
| Never found: with a journey · without | 53 · 349 | 39 · 353 |
| In a wrong one for more than 5 s: with a journey · without · in none | 7 · 31 · 2 | 7 · 33 · 2 |
| The same rides, all on the road beside it: in a wrong one | 22 | 23 |
| Taken out of theirs though they sat in it | 37 | 46 |
| Let go later than 90 s after they were 50 m clear of it | 58 of 1221 | 60 of 1224 |
| The dot off by, half / 95 % | 9 / 47 m | 9 / 50 m |
| Times written though they were not in it: rides, the longest | 11, 112 s | 9, 112 s |
| Of the time they are shown in it, its times are given for (not while it is on trial) | 94 % | 92 % |

The same with 6000 more, 40001 to 46000 (all 9000, version 18 → now): never found 1195 → 1171, in a wrong one 104 → 106, taken out of theirs 119 → 140, let go late 153 → 168. Part of the first difference was that one second looks sooner than two: another one than their journey's has to hold for 5.5 s now, not 4. What is left in "taken out" is mostly the trial, which gives up where a vehicle creeps off, and the ride is found again later.

**The departure** (`OWN_STARTS=1-100 apps/ios/scripts/test-logic.sh --filter OwnStartTests`, a hundred of each; from the moment the vehicle moves, half / 90 % of them; their journey is followed and in time):

| | Known after | …and metres | The dot went back | The dot's largest leap |
|---|---|---|---|---|
| A tram, version 18 | 15 / 15 s | 108 / 117 m | 18 rides, up to 58 m | 80 m |
| …now | 6 / 6 s | 16 / 22 m | never | 3 m |
| …between houses: slow, fixes 14 m off that leap by 20 | 6 / 9 s | 17 / 34 m | never | 4 m |
| A train in the open, version 18 | 17 / 18 s | 103 / 122 m | 33 rides, up to 51 m | – |
| …now | 6 / 8 s | 16 / 31 m | never | 6 m |
| A train below ground, version 18 | 21 / 26 s | 170 / 272 m | 22 rides, up to 61 m | 160 m |
| …now | 15 / 18 s | 86 / 128 m | never | 91 m, forwards |

Without a journey 89 of 100 trams, 88 trains in the open and some 30 below ground are known in the first minute and a half (37, 59 and none before). **Who stays behind**: nobody who stands or walks there in the open is taken along; below ground, or with fixes that leap, up to 4 of 100, for 15 s at most. Who runs beside it is in it while they run and until they have stood for some seconds: 11 to 20 s in most, 34 s at most (one of 400, a phone whose fixes leap).
**The train on the next track** that leaves at the same time is not told from theirs by its place: who has got into that one by mistake is shown in the one of their journey until the two part or halt elsewhere, as before (a minute in the replays). A rule that weighed the metres to the side found it out some 10 s sooner and put four more of 1321 rides into a wrong train, one of them for half an hour: it was left out (#851).
**A car that sets off beside their tram** at the same moment (2 m/s², 7 m beside it, a light after 240 m): replayed a hundred times, 2 are taken for the tram for more than 5 s; in version 18 it was 74, until the end of the replay. In `aCarBesideTheTram`, where half of the phones say no speed at rest, 6 of 200. One that sets off as gently as a tram is still taken for it until the two part.

The times at the next stop are counted where nothing is still to come that nobody can know of, as a halt on the open line.

What is left: without a journey, two trains that go the same way side by side, a minute apart and one of them late, are not to be told from each other before the next stop, and short rides in a bus or a tram are over before anything is clear.

Five minutes late, with 6.5 km of tunnel before their stop, "Get off" never came; now it comes 42 s too early to 5 s too late. A car that goes along a train 10 m beside it, as fast as it, is hardly to be told from it by its place: it is seen when the train stops and the car does not.

### Ride recording

What the recognition does on a real ride nobody can see afterwards, so who tests the app can write one down (Settings › Ride recording: `RideRecorder`, `RideKeeping`; the row is there in debug builds and in TestFlight, as Apple's signed `AppTransaction` says, and nowhere else, also not where that cannot be told).

- **On by itself in TestFlight's app** (the user's word, 29 December 2026): one begins whenever the app comes into sight, until it is turned off in Settings, which stays so. In a debug build it is off until it is turned on. Each recording ends 10 min after they left the vehicle, after 4 h, at 40 MB, or with the app. While it runs a chip over every page says so, and a tap on it goes to the switch.
- **What is in it** (`RideLog`, one JSON line each): the fixes, the vehicles near them as the map has them, the plan of the journey, what the map answered (where a vehicle halts at a stop, where it was shown), when the app came into sight and went, and what was made of it. Ways are written once. The lines are written together, every 15 s at the latest, and at once when the app goes out of sight and when the recording ends: an app that is ended without a word loses that much at most. In the middle of Bern that is about 0.2 MB a minute. Without a journey it goes on only while the app is in sight, as the fixes do.
- **It stays on the iPhone**: `Application Support/Rides`, in no backup, closed to everybody while the phone is locked but for the file that is being written (`completeUnlessOpen`). What is 7 days old goes when the app starts or comes into sight the next time, or the page is opened, and so do the oldest beyond 100 MB: while the app sleeps nothing can go. In the App Store's app all of them go as it starts. One tap deletes all. It leaves only by the share sheet, and is in no report and no log.
- **Gone through again**: `RIDE_LOG=/path/ride-….jsonl apps/ios/scripts/test-logic.sh --filter RideLogTests` says where the rules of now decide otherwise than the app did. A recording holds where somebody was: it never goes into the repository, whose tests have made-up ones.
- **A whole trip, judged**: `TripReplayTests` sends ten made-up trips through all pure parts together, in the order of `TrackingStore` (`TripReplay`), and `TripJudge` finds what would have annoyed somebody on them: a dot thrown back, a hurry on the platform, a notice early, late, twice or never, still aboard after getting off. A fault a trip is known to have stands in its `open`: a new one fails, and so does one that is repaired and still listed. `TRIP_LINES=tram` prints that trip second by second. One's own: `RIDE_LOG=/private/rides RIDE_OUT=/private/folder apps/ios/scripts/test-logic.sh --filter TripReplayTests` writes the timeline and the faults of each `ride-*.jsonl` there (or of one, by its path). A recording has no walks, no stops' names and no motion: walks go straight in it, and a station's ways are not looked at. Whoever changes the order in `TrackingStore.update` changes `TripReplay` too.
- The scene `own-train` writes one with `-santiago.records YES`.

## Uphill or downhill

In the first 12 m of a walk that begins steeply, at a good position, the sheet says "Walk uphill" or "Walk downhill" in place of where to, which comes second (`WalkCues.hill`, the web's rule and numbers: apps/web/src/walk-start.ts).
It takes the land and the map tile the 3D map has loaded for its picture (`WorldMap.hill`): nothing is asked of the network for it, and without them nothing is said. The land has to be there from level 16 on, and the tile, some 5 to 10
seconds after the map has come to the place. The streets are looked at as well: at a crossing, a bridge or a stairway nothing is said, nor within 42 m of the tile's edge.

Measured on 27 December 2026 on 720 starts along known streets in Bern, Lausanne, St. Gallen and Zürich, against swisstopo's profile service: never a wrong word, and one at 10 of the 116
steep starts (8 % and more over 30 m).

## Unlike the web

- "Get off" comes again where the train is much later than it said; on the web it comes once. The second notice, as the vehicle comes in ("Get off now"), and what is known from the first metres on are the app's alone (#852).
- While a journey is followed the app shows the other vehicles too.
- The screen may go off on a long ride and until five minutes before the start; on the web it stays on, from half an hour before, as nothing goes on there without it.
- Without a position "get off" comes 90 seconds before the arrival too; on the web five minutes.
- After the app was ended on the way the journey is offered again; on the web the tab has to stay open.
- The blue dot stays where GPS has it (`Map/WhereYouAre`), but for the few metres it is beside the ride's line or the bridge it stands on ([The traveller's dot](map-3d.md)), inside a station with a model, where it stands on the station's ways, and for who is in a vehicle: then it is in that ("The vehicle they are in"). The web puts it on the way.
- "Walk uphill", "Walk downhill" (below) is said in the app only, not on the lock screen, and not where the map started in 2D: there is no land then.
- Without motion permission a walk has the level its way has there: GPS alone does not tell a passage from the platform over it.
- Without the steps (no motion permission, or a map that is not in sight) who has come to the end of the way keeps it as long as they are within 100 m on that level, for a fix drifts to the next platform and stays there for seconds: that they really leave the platform again is noticed late.

## Looking at it

`scripts/dev.sh shot <scene> out.png --wait 16`: `tracking-walk`, `-wait`, `-ride`, `-alight`, `-change`, `-missed`, `-arrived`, `-half`, `-steps`,
`-timetable`, `-start-other`, `-pin`, `-pick-on-map`, `-via`, `-vias`, `-offer`, `-resume`, `-gone`, `-elsewhere`, `strip-trip` (`:map`, `:explore`, `:walk`, `:missed`), `vehicle`, `vehicle-full`, `vehicle-trace`, `own-train`, `own-ride`, `line`, `onboard`, `onboard-ask`, `onboard-chosen`. They plan a real journey and travel it with made-up fixes.
`own-train:<lat,lon,zoom,tilt>` goes along with a real train, 40 s behind its times, `own-ride:<share>` or `own-ride:<share>:<from>><to>:<zoom>` with the train of a journey; both write where it is drawn.
The Live Activity: `outside-trip:0` … `:3` shows all of its states as made-up cards, `outside-activity:<state>` starts a real one (states: `TripSample`). **Look at the real one after every change**: the extension draws some things otherwise than the app. `LiveTripReplayTests` travels a whole journey with a delay, a missed change and a tunnel.
