# Apple Watch

A watchOS 26 app inside the iPhone app's package, with complications, cards for the Smart Stack and two controls. It asks our server itself, so it also works with
the iPhone at home. No map and no engine library: it has the small readers of the widgets (`SantiagoShared/`).

| Folder | What it is |
|---|---|
| `SantiagoWatch/App` | The start, `WatchModel` (what it knows, which page is open), the position, the lines to the server (`WatchLine`) and to the iPhone (`PhoneLink`) |
| `SantiagoWatch/Trip`, `Home`, `Board`, `Ways`, `Look` | The pages |
| `SantiagoWatchWidgets` | The bundle of the complications; their definitions are the iPhone's (`SantiagoWidgets`) with the watch's sizes (`SantiagoShared/Views/WatchFaceViews.swift`) |
| `SantiagoShared/Model/Watch` | Its rules, without a screen: tested on the Mac. The iPhone's widgets and share sheet leave this folder out (`project.yml`): what only the watch needs belongs here |
| `Santiago/Outside/Watch` | The iPhone's side |

## The pages

- **Home**: the trip under way on top, when to leave for Home and Work (Work first until noon; none where you are already), the three stops nearest to you, then the starred ones
  and the one opened last on the iPhone. Search is at the top left.
- **The trip**: what to do, where, how long until then. By the crown its steps, "Open on iPhone" and "End". While a trip runs, the app opens on it.
- **Departures** of a stop: the next hour, at least twelve. Pull to ask again.
- **Ways** to a place, the one to take now on top, and one of them with its steps and **Start**.

The pages ask only while somebody looks at them: departures every 30 s (two minutes where nothing leaves within half an hour), ways every 90 s or after 200 m
(`WatchAsks`). After two failures the page says from when its times are. The position is looked for only while a page needs it, and only until it is good enough (`NearFix`).

`WatchLine` keeps one connection open and waits up to 30 s, because the server can take 10 to 15 s to greet a new one (#736).

## The trip

It comes from the iPhone, or it was started on the watch. `WatchTrips` holds both and decides (`WatchTripRules.swift`); `TripStore` does what it says.

- **Followed on the iPhone**: the iPhone knows where you are, so its word counts, for four minutes (two on foot and at the platform). Without a newer one the watch goes on by the
  journey's times, which it asks for itself, and says how old they are. The notifications are the iPhone's: iOS shows them on the watch by itself when the iPhone is locked.
- **Started on the watch**: it goes by its times, not by your position. The notifications are the watch's own, booked ahead: time to leave (1 min before), change and get off
  (90 s before the arrival), and when the trip no longer works. Never both devices for one trip, or each would be told twice.
- Of two trips the one that was started last counts. "End" on the watch ends it on the iPhone too, at once or as soon as the two meet, but never a trip that was begun after the tap.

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

## Build and test

Xcode needs the watchOS platform once, also for the iPhone app, as the watch app is inside it: `xcodebuild -downloadPlatform watchOS`.

`scripts/watch.sh` builds, tests and photographs the watch app alone, in little time: see its head. Its scenes are in `SantiagoWatch/App/WatchScene.swift`, the complications'
in `FaceScenes.swift` (`faces:trip`). On GitHub, for a branch, with the pictures as `watch-pictures`:

```bash
gh workflow run iOS --ref <branch> -f only=watch -f scenes="all; trip --size 46 --lang de"
```

The texts are in the app's catalog like all others; the watch and its complications have copies of those they use, for the time before the iPhone has told them its words.

Only a real watch shows: notifications and haptics with the wrist down, how soon the iPhone's word arrives, the questions for permission, and how often watchOS wakes the app.
