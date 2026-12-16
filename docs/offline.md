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
  when it is not one of your stops. One stop only: when you move on, the old one goes once the new one can be
  asked (offline, the old one stays).
- **Your saved journeys** ([search-history.md](search-history.md#saved-journeys)): the engine's connections from the
  journey's start to its end, leaving in the next 3 hours (what the trip's list would show now), at most 12.

Of each departure: its timetabled time, its line, where it goes, its planned platform. Of each connection: its first
ride's timetabled departure, its last ride's timetabled arrival, its lines and the first platform. Never anything live:
no delays, no platform changes, nothing cancelled (a departure cancelled when it was asked is left out). With the time
it was asked.

## When it is asked

- While the app is open, online and shown: as it starts (once the platform data is there), every 5 minutes, when the
  page is shown again, when the phone comes back online, and when a stop is starred or a journey saved.
- Each stop or journey at most every **15 minutes** (`REFRESH_MS`), answered or not, one after the other. One request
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

When nothing is kept for it, the messages are those of before.

## Limits

- 3 hours ahead, at most 300 departures a stop and 12 connections a journey.
- A record goes once all it holds has left, 6 hours after it was asked (`MAX_AGE_MS`), or when its stop is unstarred
  or its journey removed.
- All together at most about 512 kB (`MAX_BYTES`): the ones asked longest ago go first.

Settings › Offline says what is kept ("Stops: 3 · Journeys: 2 · Until 18:40") and has **Remove kept timetables**.
While the switch is on, they are kept again the next time the app is online.

## Privacy

Everything stays on the device, in IndexedDB ([storage.md](storage.md#indexeddb)). The requests are the engine's
usual ones for a board or a trip (the stops and journeys you already keep on the device); nothing else is sent, and
nothing about what is kept leaves the device.

## Code

- `src/offline-timetables.ts`: the rules (what is kept of an answer, due, still to come, expiry, size cap, summary).
  Does nothing as it loads. Tests: `tools/test_offline_timetables.mts` (in `npm test`).
- `src/app/offline-timetables.ts`: asking the engine, IndexedDB, Settings › Offline, and the readers the others use
  (`keptBoard()`, `keptTrip()`, `timetableLabel()`). Hooks: `load()` / `refresh()` of the board in `platforms.ts`,
  `paint()` in `favourite-stops-ui.ts`, `buildBody()` in `sheet-content.ts`, `start()` in `main.ts`.
