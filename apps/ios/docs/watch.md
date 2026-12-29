# Apple Watch

A watchOS 26 app inside the iPhone app's package, with complications, cards for the Smart Stack and two controls. It asks our server itself, so it also works with
the iPhone at home. No map and no engine library: it has the small readers of the widgets (`SantiagoShared/`).

It is **not in the iPhone app yet**: see "Switching it on".

| Folder | What it is |
|---|---|
| `SantiagoWatch/App` | The start, `WatchModel` (what it knows, which page is open), the position, the lines to the server (`WatchLine`) and to the iPhone (`PhoneLink`) |
| `SantiagoWatch/Trip`, `Home`, `Board`, `Ways`, `Look` | The pages |
| `SantiagoWatchWidgets` | The bundle of the complications; their definitions are the iPhone's (`SantiagoWidgets`) with the watch's sizes (`SantiagoShared/Views/WatchFaceViews.swift`) |
| `SantiagoShared/Model/Watch` | Its rules and what asks the server for the pages (`WaysStore`, `BoardStore`, `HeardStore`), without a screen: tested on the Mac. The iPhone's widgets and share sheet leave this folder out (`project.yml`): what only the watch needs belongs here |
| `Santiago/Outside/Watch` | The iPhone's side |

## The pages

- **Home**: the trip under way on top, when to leave for Home and Work (Work first until noon; none where you are already), the three stops nearest to you, then the starred ones
  and the one opened last on the iPhone. Search is at the top left.
- **The trip**: what to do, where, how long until then. By the crown its steps, "Open on iPhone" and "End". While a trip runs, the app opens on it, but for a tap
  on a complication: that opens what it shows.
- **Departures** of a stop: the next hour, at least twelve. Pull to ask again.
- **Ways** to a place, the one to take now on top, and one of them with its steps and **Start**. What has left has no Start and no countdown, only its time.
- **A saved journey**, opened from a complication: with its day, its live times as known by then, and those of now as soon as they are there.

The pages ask only while somebody looks at them, and each thing once, however many pages want it (`OneAtATime`): departures every 30 s (two minutes where nothing leaves within
half an hour), ways every 90 s or after 200 m, a saved journey every 90 s in the last hour before it leaves and seldom before that (`WatchAsks`).

All of them say it the same way (`WatchAsks.age`, `WaysShown`, `KeptBoard.nothing`):

- What is known is shown. From three minutes on, or once an ask has failed twice in a row, it says from when it is; "No connection" only where the network is missing, not where
  the server is slow. That holds for a saved journey too, also where nothing was ever heard of it.
- Where the server has no live data at all at the moment, departures and ways say "By the timetable, no live data", and so does a saved journey of whose rides it knows nothing live.
- A stop the engine does not know any more keeps the departures it had, with their age, and is asked for as before. Once none of them is left it is asked for again after six hours.
- Where nothing is known the page says what is being done, or why there is nothing. "No connections found." is said only where the last answer itself was empty.
- A stop that the engine does not know by its id is asked for by where it is before that is said.
- Ways are shown for three hours at most. From 200 m away from where they were asked they are pale and say their time, from 1 km away they are gone.
- Without the permission for the exact position nothing is shown that was asked for from there, and nothing of it stays on the watch. While the position is only being looked for,
  the last ways stay, but no way on foot.
- All times are by the timetable's clock (`OutsideStore.clockError`); only what the trip says is by the watch's. Every answer says what time it is (`WatchLine`): from 20 s on
  the watch's clock counts as off, and an answer that took over 5 s says nothing.

The position is looked for only while a page needs it, and only until it is good enough (`NearFix`). On a page that stays open it is looked for again after a minute; the old one
counts until there is a new one, or none was found within half a minute. Opening a page drops one that is older than that, before anything is asked from there.

"Find another way", for a trip that does not work any more: on board from the next stop and for when the train is there, else from where one is. The page says from which stop, and
from when; a way on foot is counted from then too. As long as the trip is followed the page goes along with it (`BrokenTrip`, `WatchModel.asNow`): a train that gets later is there
later, and after the next change it is another stop. Where one is counts also on a train that leaves out the stop to get off at, and where only the iPhone says that the trip does
not work (a train that was missed, or off the route): by the times alone one would sit in that train.

`WatchLine` keeps one connection open and waits up to 30 s, because the server can take 10 to 15 s to greet a new one (#736).

## The trip

It comes from the iPhone, or it was started on the watch. `WatchTrips` holds both and decides (`WatchTripRules.swift`); `TripStore` does what it says.

- **Followed on the iPhone**: the iPhone knows where you are, so its word counts, for four minutes (two on foot, at the platform and off the route). Without a newer one the watch
  goes on by the journey's times, which it asks for itself, and says how old they are. The notifications are the iPhone's: iOS shows them on the watch by itself when the iPhone
  is locked.
- **The iPhone stays away** (at home, or its battery is empty): once its word has run out and it was out of reach for 10 s with the watch app in front, the watch books the
  notifications itself, by the times it knows. The next word of the iPhone takes them back. This is judged only in front, because in the background an iPhone in the pocket is out
  of reach too, and both would tell.
- **Started on the watch**: it goes by its times, not by your position. The notifications are the watch's own, booked ahead: time to leave (1 min before), change and get off
  (90 s before the arrival), and when the trip no longer works. Another platform is told as long as the ride has not left. Never both devices for one trip, or each would be told
  twice.
- With the trip's page lit a notification is only felt; everywhere else it comes as a banner. Where watchOS may not show any, a crossed-out bell says so.
- What is booked comes after a while, not at a time of day. Where the clock was found to be off, all of it is booked again; after a restart of the watch only what is still ahead.
- How old the times are is known to the second (`WatchNews.heard`); a word about where you are makes them no younger. From four minutes on the trip's page and its card on Home say
  it.
- "Get off now" comes 8 s before the arrival, as on the iPhone; before that the page says where to get off and counts down to it.
- An answer without live data takes no delay, platform or trouble away that was known: what was known stays, with its age (`Ride.news`, also for the iPhone's widgets).
- "Arrived" is said only once the last ride was heard of. Until then what came before it stays, without a countdown, for half an hour at most.
- In trouble the page has "Find another way" and "End", and the steps by the crown. A cancelled ride and a missed change stay; a change is missed by the times, or because the
  engine says so: that counts until the ride before is there, or until there is as much more time for it as the engine found missing. Where only the iPhone knows of the trouble (a missed train) and it is away, nothing is told of the rides any more. One that the rides show themselves is over once the
  watch hears so.
- Of two trips the one that was started last counts. "End" on the watch ends it on the iPhone too, at once or as soon as the two meet, but never a trip that was begun after the tap (by the timetable's clock:
  where the watch's was ahead, the time of the tap is put right as soon as that is known).

With the app closed, watchOS wakes it now and then (`scheduleBackgroundRefresh`), at best about four times an hour. A delay that comes up in between is told late: this is why
the iPhone's trip is the better one where both are there.

## Between iPhone and watch

By WatchConnectivity. `WatchTeller` tells, `WatchInbox` takes.

| What | How | When |
|---|---|---|
| `WatchNews`: words, places and where they are, journeys, stops, travel settings, the trip | application context: only the newest counts, and it arrives also when the watch app is closed | when something is new, at least 5 s apart; the trip alone 30 s |
| `WatchTripWord`: what the trip says now | message | while the watch app is in front |
| `WatchAsk`: everything anew, end, open on the iPhone | message with an answer; without the iPhone near, `transferUserInfo` | a tap, or the app comes to the front |

- Each letter has a time that only goes up; an older one never takes the place of a newer one.
- What was removed on the iPhone is gone from the watch with the next letter. Without a watch that has the app the iPhone does nothing.
- The two apps are not always of the same version: what the other one does not know is left out, entry by entry, and the rest is read.
- "Open on iPhone" leaves a notification there, as an app cannot come to the front by itself. After some minutes it no longer counts.

## Complications

*Next trip*, *Departures* and *Places*, each in the four sizes (rectangular, circular, corner, inline). In the Smart Stack they come up by themselves: a trip 45 min before it
leaves, departures near a starred stop, Home and Work where the ways are known. A trip followed on the iPhone is there as its Live Activity already, so *Next trip* does not
come up beside it. A tap on the Live Activity opens the watch app (`WKSupportsLiveActivityLaunchAttributeTypes`).

- **The followed trip** says what the watch app says of it, by its times (`WatchFaceTrips`, `WatchTripRules.said`): also that a train does not run once it should have left, and
  what only the iPhone knows to be wrong. In the circle the line below the minutes is what they are about: the stop where you get off, else the line that leaves.
- **Another day** is named in every size, short where there is little room ("Thu 31").
- **Old times** are grey, and say from when they are wherever a word has room; VoiceOver always says it. The complications ask every 15 to 30 minutes, so what counts as old there
  is not the four minutes of the app's pages: a trip after 20 minutes (`WatchFaceTrips.oldS`), departures after 15 and ways after 5, as on the iPhone.
- **While the watch is locked** no stop and no starred place is shown or read out.
- **What the app tells them** (`WatchFaceTeller`): the ways to the saved places as `WaysStore` has them, after each answer, and drawn again only where they would say something
  else; the starred stops with their place from the list of stops. The iPhone's letter tells the rest (`WatchInbox`). What is gone there is gone here too: once the history is
  cleared also each stop that was only looked at on the watch.
- **One picture** asks over one connection and waits 25 s for all of it together (`OutsideLine`, as the iPhone's widgets). watchOS promises no time: if it stops the extension before that, the picture of
  before stays.

## Switching it on

The iPhone app is built without the watch app, tells no watch anything and does not speak of one. Two lines put it in:

1. `project.yml`, the dependencies of `Santiago`: `- target: SantiagoWatch` in place of the comment, then `xcodegen --quiet`.
2. `Santiago/Outside/Watch/WatchLink.swift`: `isShipped = true`. This opens the line to the watch and shows the two paragraphs about it on the privacy page.

`scripts/dev.sh archive` then also checks what belongs to the watch app, and says so where only one of the two is done. The first upload needs two new app ids in the Apple
account: `app.omniroute.santiago.watchkitapp` and `app.omniroute.santiago.watchkitapp.widgets`, both with the app group.

It has only been run in the simulator. To be tried on a real watch before it goes to anybody:

- notifications and haptics with the wrist down, and that each comes once, from the iPhone or from the watch
- how soon the iPhone's word arrives, "End" and "Open on iPhone", and a trip that goes on with the iPhone switched off
- the questions for position and notifications, also the one for the complications (`NSWidgetWantsLocation`)
- how often watchOS wakes the app and draws the complications, and how long it lets one ask
- a locked watch, one just restarted, and the cards in the Smart Stack

## Build and test

Xcode needs the watchOS platform once: `xcodebuild -downloadPlatform watchOS`.

`scripts/watch.sh` builds, tests and photographs the watch app alone, in little time: see its head. Its scenes are in `SantiagoWatch/App/WatchScene.swift`, the complications'
in `FaceScenes.swift` (`faces:trip`). On GitHub, for a branch, with the pictures as `watch-pictures`:

```bash
gh workflow run iOS --ref <branch> -f only=watch -f scenes="all; trip --size 46 --lang de"
```

The texts are in the app's catalog like all others; the watch and its complications have copies of those they use, for the time before the iPhone has told them its words.
