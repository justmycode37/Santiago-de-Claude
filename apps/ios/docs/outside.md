# Outside the app (iOS)

Widgets, controls, Siri, Spotlight, the icon's menu, the share sheet and links. Each of them only makes a link; the app carries it out
in one place, so all of them behave the same.

## How it works

| Part | Where |
|---|---|
| The links the app gives out (`santiago://open#go=home`, `work`, `departures`, `board&id=8507000`, `saved&id=`, `journey&id=`, `recent&id=`, `search&q=`) | `SantiagoShared/Model/OutsideLink` |
| Every address the app takes: those, a shared journey, a shared place, `geo:`, and the add-ons' pages (`#event/<id>`, `#hikes`, `#hike/<id>`, `#skiday/<area>`, also with a day: `/2027-01-16`; while the add-on is off the add-ons open, and the link goes on once it is switched on), and Settings (`#settings`, `/language`, `/addons`) | `Santiago/Outside/Model/AppLink` |
| Carrying it out: waits for the sheet and the question about your position, closes whatever covers the sheet (`AppModel.uncover`) | `Santiago/Outside/AppRouter` |
| What the app tells the outside: words, saved places, last stop; saved and followed journeys; when to leave | `Santiago/Outside/OutsideRoot`, `SantiagoShared/Model/OutsideStore`; `Santiago/Outside/OutsideJourneys` |
| The icon's menu | `QuickActions`, `Model/IconShortcuts` |
| Siri, Shortcuts, Spotlight, the Action button | `SantiagoShared/Intents`, `Santiago/Outside/Intents` |
| Widgets and controls | `SantiagoWidgets`; their views are in `SantiagoShared/Views`, so that the app can draw them for pictures |
| The share sheet | `SantiagoShare` |

A GPX file is not a link: Outdoors opens it.

**Covered screens.** Links, notifications, the Live Activity and GPX files all call `AppModel.uncover()` first. A new full-screen view or
a sheet over the main one must be closed there too, otherwise what was asked for opens behind it.

**From where you are.** iOS keeps the last position while the iPhone is locked, so it can be hours old. What starts at your position waits
up to 5 seconds for one of now (`StartPosition`). Without one the trip is planned from the last one known, the app says so, and it is
planned once more at the first good position if that is 100 m or more away (`JourneyStore.positionCame`; without an answer the list stays, if it is from less than 1 km away). The nearest stop says when
the position is old or not exact.

**App group.** The app and its extensions share `group.app.omniroute.santiago`. A build that is not signed for it still runs: the app
keeps its values for itself, widgets show a stop you choose for them, but not the last one or your places, and the share sheet says that
it cannot pass the place on. Saved places are written there with their name and symbol, never with their position. A new text or value in
`OutsideState` needs a way to do without it (`init(from:)`): after an update the widgets run before the app has written it.

**After a restart**, until the first unlock, nothing in the group can be read ([architecture.md](architecture.md), "What is kept on the device"). The widgets
then show empty shapes, write nothing, and ask again after 5 minutes; the app has them drawn again as soon as it is unlocked. Each stop's board has a
key of its own, as two widgets may write at the same moment.

**What it remembers.** The stop opened last and the widgets' boards go with "Clear search history". With "Remember searches" off they are
kept only while a departures widget is placed. On a locked iPhone the names of starred places, of the stop opened last and of a journey's stops are hidden where
iOS hides private content; Spotlight's list (an index of its own) cannot be read then.

**Language.** The app can speak another language than the iPhone. It writes the words the extensions show into the group
(`OutsideWords`, `ShareWords`). Names in the widget gallery, in Shortcuts and what Siri says follow the iPhone.

**The widgets** are one family with the Live Activity ([live.md](live.md)): where, and how long until then, are the two large things, always at the same
places; under them the line's badge and what follows, in grey. No heading names the app, and there is at most one icon. Three kinds, each with one question:

| Kind (`OutsideKind`) | Says | Sizes |
|---|---|---|
| `departures` | what leaves next from a stop; the large minutes are of the first that runs, which is the strong row under them | small, medium, large, Lock Screen |
| `next-trip` | the followed trip, else the next saved journey: when to set out, then where to get on, change and get off | small, medium, Lock Screen |
| `places` ("Saved places") | when to leave for Home, Work or a chosen place, where that is known; else the place | small, medium, Lock Screen |

A `kind` and its settings never change: widgets that are placed would vanish. Their pieces are in `SantiagoShared/Views/WidgetBits`. iOS draws all pictures
of a timeline ahead, so a view takes the time from `\.shownAt`, never from `.now`; only `WidgetClock` runs by itself. In one colour (tinted, clear, Lock Screen)
what is filled becomes an outline and a changed platform gets a sign (`TripInk.isPlain`).

**Next trip.** The app writes the followed trip and the next saved journeys into the group whenever they change (six at most, the followed one to the minute). The widget
asks for their live times itself (`OutsideTrip`, by trip and day, without who asks or where they are): every quarter of an hour from an hour before and on the way, before that
once or twice. Where it knows nothing newer than half an hour it says as of when: that is the oldest news of a ride still to come, or none while one of them was never heard of. What is over is never shown.
A ride that is cancelled or leaves out their stop is said until it should have arrived, whenever that was heard, as on the Live Activity and on the Now page
(`Trouble.counts`): never "Get off" for a train that does not run or did not take them along. One that left out where they get on counts no more once the app has seen
them aboard (`Ride.isAboard`); then only the one where they get off does (`Ride.off`). A journey without its first ride stays off to its end, unless they were
seen on one of its rides. It runs again only when an answer with live data says so (`Ride.isNews`), not when the engine no longer knows it or has the timetable alone; its times
are then as old as before (`OutsideHeard.isPart`): the age moves on only with an answer about every ride still ahead.

**The line.** All asks of one picture share one connection and 25 seconds (`OutsideLine`), as the server can take 10 to 15 s to greet a new one. That is one end
for all of it, the bodies too (`OutsideLine.until`): a request's own timeout only counts the time in which nothing comes.

**When to leave.** The widget does not know where you are or where your places are, so it cannot ask. It shows the Now page's last answer for Home and Work, with its
age, until its connections have left or three hours have passed; then the place alone. That answer goes with the search history, and when Home or Work moves.
`OutsideWaysSource` is the only place that says where the answers come from. A way that is five minutes old says as of when, in every size, and that comes first.
A walk that is only estimated, or was not checked for stairs, says so, or has a "≈" before its time where there is one line (`PlaceShown.foot`, `.line`).

**Departures.** The widget asks the engine itself (`OutsideBoard`, a small reader of its messages; the app's client is too large for an
extension). One answer holds many departures, from which the timeline is made. It asks again after 20 to 30 minutes, later at night and
while nothing changes, and after a failure it goes on showing what it has, with its age. A departure that has gone never stays on screen,
also when iOS lets the widget wait: the last picture made ahead has none and says "Tap for new departures.".
Where the phone's clock is off, the app says by how much in the app group (`PhoneClock`), and the widget goes by the right time. That holds until
the clock is set or the phone is started anew; then the phone's clock is believed until the app has looked again.

**The share sheet** cannot open the app: iOS has no public way for it. It keeps the place, says so, and the app takes it when
it is next opened; after 15 minutes it only deletes it.

**The icon's menu** shows four entries at most. Home and Work make room for the latest searches while they are not set.

## Adding one

- **A link:** a case in `OutsideLink` (address and reading), what it does in `AppRouter.carryOut`, a line in `AppLinkTests`.
- **A shortcut for Siri:** an intent that calls `OutsideActions.open`, a phrase in `SantiagoShortcuts` (ten at most) and its translations
  in `Resources/AppShortcuts.xcstrings`.
- **A widget or control:** its views in `SantiagoShared/Views`, the widget in `SantiagoWidgets`, a line in `SantiagoWidgets.swift`, a scene
  in `OutsideScenes`.
- **A text:** in the extensions through `OutsideWords` or `ShareWords`; then `scripts/build-string-catalog.mjs`, which also writes the
  extensions' own small catalogs.

Pictures: `scripts/dev.sh shot outside-widgets out.png` (also `outside-lock`, `outside-empty`, `outside-share`, `outside-siri`, `outside-open:<link>`). They are drawn in the
app. `SantiagoUITests/WidgetLookTests` puts the real ones on the simulator's Home Screen, photographs them and fails on an empty one.
