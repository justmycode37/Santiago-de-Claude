# Now

The first page: when to leave for work, for home and for the usual places, and what leaves from here ([layout.md](layout.md)). The files are in
`Santiago/Now/`, pure logic in its `Model/`.

## Which cards

`NowTargets` works them out on the phone, at most four, from what is kept there; only the plan requests leave it (see Privacy).

0. **What you pinned** (below), the last one first, at any time of day. They count towards the four but are never left out: more than four pinned, all of them show.
1. **Work and Home**: Work first from 3 to 12 o'clock, else Home first.
2. **What is searched most** (`HistoryLog.score`, used more than once lately): what was last used within two hours of this time of day goes first.
   Only while "Remember searches" is on. A place a saved journey goes to that is not there yet needs no second card; pinned, it keeps its own.

A place within 250 m of you has no card, and each place has one. While the page is looked at the cards keep their order; coming back works it out anew, and what is known of each stays on it.

## Saved journeys

Each journey you saved is a card of its own (`SavedCard`, `SavedJourneyCard`), not the place it goes to: its two ends as the title, the times with the vias ("12:18 – 14:36 · via Zürich HB"), lines and platform, and "Leaves in 12 min" ("Leave in", where it begins on foot; an hour or more before the
time, and the day). A tap opens that very journey.

- **Where**: pinned ones on top, then those that leave within three hours or are under way, all above Home and Work; the others below the places, those that have arrived last until they go, two hours later. Three at most, but for pinned ones;
  "Saved journeys · Show all" has the rest.
- **Live times** come from one local `Refresh` per saved journey. The card reads the same answer as the open journey,
  including walks, delays, changed platforms, skipped stops and missed connections. A journey that cannot be made loses its countdown.
  If the timetable no longer has the saved rides, the card keeps the written bookmark.
- **Asked** (`SavedCardStore`) only while the page is on show and only for the cards on it: every 90 seconds from an hour before and under way, every ten minutes from six hours before, hourly from a day and a half before, else once. Within the last hour an
  answer of more than three minutes ago says so.
- **Deleted**, the saved journey itself goes, everywhere, and comes back with "Undo". Pins are kept by the journey (`JourneyPins`, `santiago.now-journey-pins.v1`), apart from those of the places.

## Swiped

- **To the right: pinned** on top, or unpinned. `NowPins` keeps places and order by themselves (`santiago.now-pins.v1`), whatever the history says, and also once it is cleared or off: you put them there. A pin of Home
  or Work is that card's, wherever Home is by then. Unpinned, a card goes back to where it belongs; one that nothing else keeps here goes, which is said with "Undo".
- **To the left: deleted.** A short swipe leaves the bin standing, a long one or a flick deletes at once; Home and Work, saved addresses, go only with a tap on the bin. The pin goes too, and "Undo" brings both back to the same place.
- `SwipeRules` has the numbers, `CardSwipe` the movement: an object for each card, so that a frame of it draws nothing else of the page. One card is open at a time; a tap elsewhere, scrolling, the menu and leaving the page close it.
- The recognizer (`CardPan`) takes only what is clearly across; the page's scrolling and the side menu wait for it, which takes no time. A swipe inwards from the screen's edge (24 pt) is the menu's, over a card too.
- iOS does not always take the touch from a button when a slow drag begins to scroll. A card therefore opens nothing once its finger has gone 10 pt, or while the page runs (`CardPress`).
- Holding a card offers the same, as do VoiceOver's actions.

## When to leave

`NowStore` asks for one plan a card, from where you are, leaving now, with the settings of the journeys (`JourneyTrip`). `NowOption` keeps of each journey what
the card says. Shown is the first to arrive of those that can still be reached; the walk to the stop counts, times are the live ones, and cancelled journeys or
missed changes are left out. Minutes are rounded down, and count without asking.
A time of the next day has "Tomorrow" below it (`NowOption.otherDay`), here and in the departures.

A walk leaves whenever you do: its leave is now. Tapping a card starts a trip of its own, from here and now, whatever was planned before (`SearchStore.leave(for:)`).

It asks only while the page is on show, nothing covering it (`AppModel.isOnShow`, for Explore too): again after 90 seconds, when no connection can be reached any more, 200 m further on, with other
settings, or when the page is pulled down; never the same card twice within 20 seconds (15 while moving), but for the pull. One that got no answer is asked for again after 2 seconds, then after 6, and only the second failure
is said (`NowRetry`; what the engine refuses is said at once); without a network it waits for that. A card keeps its answer only for where it goes: Home or Work at another address, or removed, drops it at once (`NowKept.End`). Leaving the page cancels it, and what was
cancelled is asked for at once when it is back.

## The last way home

From 17:00 to 04:00, with Home set, a quiet line below the cards says when to leave for the last sensible connection home: "Last way home · Leave by 00:06", in its last half hour
"Leave in 23 min", then "Time to leave", and "Left at 00:11" once its ride has gone. A tap plans it from here, as much earlier as you have walked on since (`LastWay.departure`).

- `LastConnection` (Journey/Model) finds it, between any two places on the evening of any day: the last whose first ride leaves before 04:00, that goes, and takes at most an hour longer than the quickest. One plan
  ("arrive by 05:00"), up to three pages before it when that has only cancelled ones or the first trains of the morning.
- `LastWayStore` asks for it while the app is on screen, whatever page: again after ten minutes or 500 m, each minute from the half hour before it on (delays) or when the last request failed (`LastWayAsks`).
- Nothing is said at home (500 m), on board of something, on the way somewhere, or where home is near enough to walk (the longest walk of Settings). An open journey that arrives in the evening says it for where it goes
  ([journeys.md](journeys.md)). At home the position is not kept fresh for it either: it looks every ten minutes whether you have gone out.
- Half an hour before it is time to leave the app says so once, on every page; again when it is more than five minutes sooner than said, or has left already (`LastWayTold`).
  Who has set the reminder below also hears it before that half hour, where its train is off and it is too late for another reminder, or nothing goes any more.
- **With the app closed** iOS lets it ask nothing. "Remind me" on the line books a notification for that moment, which says from which stop, and as of when that was known (`LastWayReminder`). It moves with what is
  heard while the app is open, and goes when you are home or on a journey there, when there is none any more, and when Home is another place. It is not booked by itself: with the app closed nobody would know that you have gone home meanwhile, or that a train is off.

## Where you are

"Leave in 4 min" is only right from where you are now. `LocationService.goodFix` (`Core/GoodFix.swift`, for every screen that plans from "here") is a fix less than
two minutes old and less than 500 m off, and `keepFixGood` renews it once a minute while the page is on show, also on a phone that lies still; without one no card is asked for, and the page says "Finding where you are…". With "Precise Location" off a row asks for it.

`HereLook` says how it is looked for: every second for half a minute, then every 15 seconds, and a good fix is noticed at once (`LocationService.rest`). After the half minute the
departures say "No location found" and lead to the search. A rough place, kilometres off perhaps, shows the stops in its circle (at most five
kilometres from its middle), without how far they are and with "Your location is only approximate". Without "Precise Location" it is taken at once and the cards say no time to leave, not
even an earlier answer's. With it, it is taken only after the half minute; the stops of the exact place before stay while the circle holds that place (a tunnel, a station's hall), and
so do the cards' earlier answers, pale and with their age. Why a card has no time is said once, above the cards or at "From here" (`HereNote`). A tap on that line asks for the exact place until the app is left; the row above the cards leads to Settings, where it is
switched on for good. Without it the place is asked for at most every five minutes, and as little as the phone can (`LocationPlan`).

## What a card says

`NowShown` decides it from the last answer: its times, with "As of 14:05" when they are older than three minutes or nobody knows where you are, "No internet · as of
14:05", or "Not updated · as of 14:05" when the local engine could not update it; pale once you are 200 m from where they were asked, and gone after a kilometre.

## Privacy

The cards, the last way home and the news of saved journeys are answered by the engine on the phone ([engine.md](engine.md)); so are the departures from here (`KanteClient.departuresNow`), for which the server is never asked. While the timetable loads the last board stays, marked as old, or the page says how far it is; where it cannot be had, the line above the cards says why and that the departures need it, too, and the stops offer no "Try again" of their own (`NearbyBoard.gap`); without live data the departures are the timetable's and say so ("By the timetable, no live data"), and are looked for twice as often. A stop opened from this list or as the nearest one opens the same board as the list (`NearbyStop.board`, `AppPlace.isNearest`) and is not remembered for the widgets. An explicit selection can supply a widget snapshot. The last answers are kept on the device
(`NowKept`, `santiago.now.v1`) until their last connection has gone, twelve hours at most, with where you were to about 10 m: looked at whenever they are written, at each start and as the app comes back. One with times that are none is not read. Clearing the search history or switching off "Remember searches" deletes
them, and while it is off none is kept (`NowStore.keeps`).
The departures from here are kept as well (`NearbyKept`, `santiago.nearby.v1`: the next 48 of each stop that answered the last time, not where you were; one that has none by then, or that the engine does not know any more, is not in it), but only while "Remember searches" is on, and written as the page is left and at most every five minutes while it is on show; those of more than twelve hours ago go as the app is opened. Without the permission to know where you are both go. Settings › Privacy says all of this (`PrivacyScreen`): what changes here changes there. "Remove" on a card removes every history entry of that place, and its pin; where only the pin kept it here, the pin alone. Pinned places stay on the device until then (Settings › Privacy says so). They are made ready away from the main thread and written on it, as a followed trip is (docs/live.md).

## First day, no position

Without Home and Work one quiet row offers them; with one of them, the other, until it is put away. Without a position there are no cards and no departures, but a row that asks for it
(or opens the iPhone's Settings once it was refused).

## From here

`NearbyDepartures` asks for the boards of the three nearest stops every 30 seconds while the page is on show (every minute in Low Power Mode), and at once when the page comes back or is pulled down; a stop the engine does not know has none, as on its own page (`DepartureBoardLoader`); what live data said is cancelled stays so without live data, until that takes it back or it was to leave (`KnownCancellations`, for every board); `NearbyBoard` says what of one is shown: the next
of each line and direction, four a stop, each until half a minute after it has left. A board older than a minute, or one that could not be renewed, is shown with
its time and without the live dot until a fresh one is there, and without a network with "No connection". A stop without an answer is asked again as a card is (`NowRetry`). Once the network is back it asks at once; a stop
that had no answer at all has a "Try again".

**In the app's first picture** are the cards and departures of the last time (`NowHome`, made with the app; `NowStore.showKept`, `NearbyDepartures.showKept`), always with the time they are of and never with the live dot. Until it is known where you are the
departures stand under "Departures" instead of "From here" and do not say how far away the stops are; once none of the stops is within a kilometre of you, or you are nowhere to be found, they go.

## Standing still

The page is drawn again when an answer says something else, on the minute of the app's clock, and when something has gone (`MinuteTicks`); in between nothing runs. So
that they all step together, countdowns count to the minute something leaves in, rounded down. Not on show it asks and draws nothing.

## Scenes

`now`, `now-first` (App/Shell/ShellScenes.swift), `now-no-location`, `now-offline`, `now-late`, `now-finding`, `now-old`, `now-walk`, `now-reminder`, `now-last-way`, `now-last-way-near`, `now-swipe:-84` and `now-pinned:70` (a card so many points to the side, `now-pinned` for one at rest), `now-rough`, `now-tomorrow`, `now-saved:-84` (saved journeys, the first so far to the side), `now-saved-days`, `now-saved-off`, `now-saved-pinned`, `now-missing` (`NowScenes`; the last one says so after half a minute): cards with times counted from now, so that nothing
is asked for them. The departures below are real.

## Tests

`NowModelTests` (which cards, pins, when a failure is said, what comes of a swipe, which connection, when to ask, what a card says), `SavedCardTests` (the saved journeys' cards: what they say, where they stand, when they are asked for), `NearbyBoardTests` (what is shown of a board), `HereLookTests` (a rough place, or none), `MinuteTicksTests` (when it is drawn), `LastConnectionTests` and `LastWayTests` (which one is the last, when it is asked for and told, its reminder) with `scripts/test-logic.sh`; `NowStoreTests` (one plan a card, offline, moved, late, removed, pinned, cancelled, a rough or old fix), `LastWayStoreTests` (asked, said, booked, moved, opened) and `NearbyDeparturesTests` (slow, missing and unchanged answers) in the app (`scripts/test-app.sh`), with `MenuSwipeTests` (the menu from the edge, one card open at a time, no drag is a tap). To which view iOS gives a finger no test sees ([by hand](../../../docs/no-simulator.md)).
