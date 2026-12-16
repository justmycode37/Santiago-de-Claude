# Offline timetables

In a tunnel, up a mountain or roaming without data, the engine cannot be reached. The map still works (the service
worker keeps it, [development.md](development.md#the-map)), and the app keeps a few hours of timetable for the stops
and journeys you use, so that you still see when the next ones leave.

Settings › Offline › **Keep timetables for offline use** switches it on or off (on by default). Off, nothing is asked
for it and everything kept goes at once.

## What is kept

- **Your stops** ([search-history.md](search-history.md#your-stops)): each starred stop's departures for the next
  3 hours (`WINDOW_S`), all lines (the pinned ones are picked from them when they are shown).
- **The stop nearest to you**: the stop within 1 km of where you are, or of where you last were (`lastLocation`),
  when it is not one of your stops. One stop only: when you move on, the old one stays until the new one is kept
  (offline, or the engine down, the old one stays).
- **Your saved journeys** ([search-history.md](search-history.md#saved-journeys)): the engine's connections from the
  journey's start to its end, leaving in the next 3 hours (what the trip's list would show now), at most 12. Saved
  journeys with the same two ends are asked and kept once.

Of each departure: its timetabled time, its line, where it goes, its planned platform. Of each connection: when you
leave and when you arrive, as timetabled, with the walks to the first ride and from the last one (`connSpan()`), its
lines and the first platform (its word, "Platform", "Bay", "Pier", apart from its name, so that the word is translated
and the name is not). Never anything live:
no delays, no platform changes, nothing cancelled (a departure cancelled when it was asked is left out). With the time
it was asked.

## When it is asked

- While the app is open, online and shown: as it starts (once the platform data is there), every 5 minutes, when the
  page is shown again, when the phone comes back online, and when a stop is starred or a journey saved.
- Each stop or journey at most every **15 minutes** (`REFRESH_MS`), answered or not, one after the other, whether its
  record was kept or dropped since (expired, over the size cap). A round asked for while one is at work (a stop
  starred meanwhile) goes round once more after it, and the stops and journeys are read again before each request. One request
  per stop (a second one at a busy station, whose 200 departures end before the 3 hours do), one or two per journey.
- Not with the data saver on, not on a 2G connection (`navigator.connection`, where the browser has it), not while the
  engine is switched off. When a request fails (offline, engine down), the round stops: the rest waits for the next.

## How it is shown

When the engine cannot be reached (offline, or down):

- **A stop's departure board**: the kept departures of that stop that have not left yet, in place of "could not be
  loaded", greyed, under "Timetable from 14:02 — no live data" (the time it was asked). The rows are no buttons (no
  vehicle to follow); Try again stays, and the live board comes back by itself once the engine answers. A board that
  was live and whose departures have all left meanwhile switches to the kept timetable too.
- **Your stops in the search**: once the live times are old (90 s) or gone by and the engine does not answer, the kept
  departures, greyed, after the same label.
- **A saved journey** opened when its trip cannot be planned: the sheet's usual message and Try again, and under them
  its kept next connections, greyed, under the same label.

What is shown follows the clock and what is kept: a departure or connection goes once its minute has begun (a
connection once you can no longer leave for it, its walk included), as on the live board. Once none is left, the board
and the journey say why there are no live ones, as when nothing is kept. When nothing is kept for it, the messages are
those of before. With the engine switched off (`?engine=off`), nothing kept is shown.

## Limits

- 3 hours ahead, at most 300 departures a stop and 12 connections a journey.
- A record goes once all it holds has left, 6 hours after it was asked (`MAX_AGE_MS`), or when its stop is unstarred
  or its journey removed.
- All together at most about 512 kB (`MAX_BYTES`): the ones asked longest ago go first.

Settings › Offline says what is kept ("Stops: 3 · Journeys: 2 · Until 18:40"), and when the device would not save
them (storage full or blocked: they are then kept until the app is closed), and has **Remove kept timetables**.
While the switch is on, they are kept again the next time the app is online.

## In several tabs

The app's tabs share one `localStorage` key, `offline-timetables` ([storage.md](storage.md#the-keys)): when each stop
or journey was last asked, so that two tabs do not ask the same; a count of removals, checked before anything is kept
or written, so that a tab's request made before Remove in another tab keeps nothing, and the other tabs forget what they
hold; and a count of changes, on which the other tabs read IndexedDB again.

IndexedDB closed by the browser (storage cleared) or wanted by a newer version of the app in another tab is let go,
and opened again when next needed. A write that fails is a failure (Settings says so); a Remove that cannot clear the
store deletes the database.

## Privacy

Everything stays on the device, in IndexedDB ([storage.md](storage.md#indexeddb)). The requests are the engine's
usual ones for a board or a trip (the stops and journeys you already keep on the device); nothing else is sent, and
nothing about what is kept leaves the device.

## Code

- `src/offline-timetables.ts`: the rules (what is kept of an answer, due, still to come, expiry, size cap, summary,
  the stop that was the nearest, journeys with the same ends, what the tabs share).
  Does nothing as it loads. Tests: `tools/test_offline_timetables.mts` (in `npm test`).
- `src/app/offline-timetables.ts`: asking the engine, IndexedDB, Settings › Offline, and the readers the others use
  (`keptBoard()`, `keptTrip()`, `timetableLabel()`). Hooks: `load()` / `refresh()` of the board in `platforms.ts`,
  `paint()` in `favourite-stops-ui.ts`, `buildBody()` in `sheet-content.ts`, `start()` in `main.ts`.
