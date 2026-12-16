# Search history, saved places and remembered options

The app remembers what you search for, the places you save (Home, Work, starred), the journeys you save, and a few
choices you made last time, on the device only (localStorage).
Nothing is sent anywhere. Every read and write is guarded: with storage blocked or full, the search works as
before and simply remembers nothing.

## What you see

- **Empty search box**: first one row of your [saved places](#saved-places) (Home, Work, starred), your [saved journeys](#saved-journeys) and [stops](#your-stops) (where to), then "Recent" (the last 4) and "Frequent" (up to 3 more, those used more than once lately),
  above the categories. A tap opens the entry again: a place becomes that end of the trip, a category puts its
  places on the map, a trip plans both ends at once, leaving now. × forgets one entry; "Clear" (tapped twice)
  forgets all of them.
- **× in a field** clears its text. In the start field it also starts the trip from where you are again; in the
  destination field of a trip on show it clears only the text: the trip stays until another place is picked, and
  leaving the field brings its name back (the sheet's ✕ ends the trip).
- **Where the trip starts** ("From") lists places only. Categories are offered only while no trip is on show
  (their places are not on the map during one).
- **While typing**: up to 2 of your saved places the text matches (by name, the name you gave it, or "home" /
  "work"), then up to 2 of your entries the text matches (every typed word starts a word of the name, accents
  ignored) show with a clock above the results, unless the list already has them (the place among the results,
  the category the text names). Not a trip once you have picked a start: it would replace it. Enter opens the
  history row on top, the one drawn there; Enter works because the form has a hidden submit button (with two
  fields, HTML submits on Enter only through one).
- **↖ beside a suggestion** (the results, and the places among your typed history rows; `src/app/search-fill.ts`,
  `fillButton()` in `search-pins.ts`) puts its name into the box without picking it: the keyboard stays up and the
  search runs again for the new text, so you can type on. An address goes in without its house number ("12", "12a",
  "12 bis", "7-9", "29,31", "12/14/16") while no number of your own is typed yet ("Kramg" → "Kramgasse "), ready for
  the number you want; that is the point when setting Home or Work, whose number is rarely the one suggested. A
  number in the street's own name ("Rue du 31-Décembre") stays, and typing it does not count as a house number. Once
  a number is typed, or for anything else, the whole name goes in, with a space after it.
  - ↖ is at the right edge of its row, and the gap and padding beside it are its own to tap, so a finger slightly off
    never picks the row. Its label ("Fill in the search box") names no place, so the page's translation sends no
    place name to Google Translate.
  - A word the keyboard was still composing when ↖ was tapped (Gboard's underlined word) is taken out again if the
    keyboard commits it after the fill.
  - Without a mouse or touch it cannot be reached: the result rows themselves are not reached by Tab either (Enter
    opens the top one).
- **No connection** (the phone offline): a search that finds nothing says "No connection. The search works again
  once you’re online." and runs again by itself once the phone is online, if the same text is still in the field
  (`searchWhenOnline()` in `src/app/search-places.ts`). The places bundled with the app (shops, restaurants, toilets…)
  still answer offline; stops and addresses come from the engine and swisstopo, both online. A list of bundled places
  alone ends with "No connection: stops and addresses show once you’re online." (TalkBack hears it after the count),
  and is searched again once the phone is online. Online, but with neither stops nor addresses answering, it ends with
  "Stops and addresses could not be loaded." (`searchState.partial`).
- **Settings › Search history**: "Remember searches" (on by default) and "Clear search history". Off: nothing new is
  kept and the search shows none of it; what is kept stays until it is cleared. Another open tab follows the
  switch.

## What is kept

`search-history-v1` holds at most 40 entries, each with when it was last used and how much:

| Entry | Data |
| --- | --- |
| a place you picked from the search (also from its pins or a category's cards) | name, the grey line without distance, rating and "Open/Closed", its kind (for the icon), where the result came from, coordinates to ~1 m, the Kante engine's id if it has one |
| a category you opened | its key and name (a category named by a typed word, e.g. "dentist": also the words) |
| a trip | its two ends as above, when both are places you searched for (not your location, the map centre or a dropped pin) |

No icons (they are drawn from the kind), no photos, no times, no positions of yours. The same place from two
sources is one entry: the same engine id, or the same name within 150 m (addresses: 30 m) when one has no id.

## Ranking

Each use adds 1 to an entry's score, and the score halves every 30 days (`s · 0.5^(age / 30 days)`, worked out
when read). Picking the same thing again within 15 minutes only makes it recent (the score fades on). A trip or
place picked again from a source without the engine's id keeps the id it had. "Frequent" needs a score of 1.5:
two uses stay frequent for about 12 days, three for about a month. When there are more than 40 entries, the
lowest score goes, but never one of the 8 newest, so a run of new searches cannot be pushed out by old favourites.

## Saved places

Home, Work and the places you star. Unlike the search history they do not depend on "Remember searches" (you saved
them on purpose), and neither "Clear search history", "Clear" in the search list nor "Reset all settings" touches
them; each of those says so.

- **In the search**: nothing typed, one row of chips above "Recent" in both fields (where from, where to): Home,
  Work, then the starred places in the order starred. A tap uses it as picking that place in the list would (a
  starred restaurant as the destination opens its card). Home and Work are planned at once: as the destination from
  your start (where you are), as the start to the destination on show. Home and Work show "Set home" / "Set work"
  until they are set.
- **Setting Home or Work** ("Set home", or "Set" / "Change" in Settings): the search box asks for it ("Search for
  your home") and the list offers "Pick a spot on the map" and your recent places instead of categories. The next
  place picked (any result: address, stop, place, a Google prediction, a recent place; Enter takes the first, and does
  nothing with nothing typed) is saved, not planned; × clears only the text, the trip on show stays. "Pick a spot on the map" arms the next tap on the map (the pin hint says so, Cancel undoes);
  the spot is named by its address when one is found. Leaving the search box ends it.
- **Starring**: ☆ beside every result row (not while setting Home or Work), and "Save" on a place's card. Filled:
  starred; a tap takes it away. Your Home or Work shows its own icon there instead.
- **Settings › Saved places**: all of them. Home and Work: Change, Remove (then "Not set" and Set). Starred places:
  Rename (in place; Enter or leaving the field keeps it, Escape does not, empty gives back its own name), Remove.
  Remove asks first (there is no undo).
- **On the app's icon**: a long press on the installed app's icon offers "Home" and "Work" (`shortcuts` in
  `manifest.webmanifest`; the Android app has its own). They open the address `#go=home` / `#go=work`: the trip there
  from where you are, once the map has drawn, or the search for that place while it is not set. `main.ts` reads the
  address as the layers do (`LAYERS.readAddress`), as the page starts and when it changes while the app is open; it
  opens no layer, so the address is written without it and a reload or Back does not plan it again.
  - The Android app also offers your last 2 places or trips there, newest first, from the [history](#what-is-kept):
    a place you saved has its own row and is left out, and so is a category (`src/recent-shortcuts.ts`). Each opens
    `#go=recent&id=…` and plans that trip again from where you are, without the place's card (`openRecent()` in
    `search-history-ui.ts`); one no longer in the history says so. Like Home and Work, a start picked before (a
    trip card left open), the start and the time of the trip on show are let go: it leaves now (`startHere()`). They are given to the app as it starts, 2 s after the history, your saved
    places or "Remember searches" change, and as the page goes out of sight, when they changed since Android last
    took them (`src/app/recent-shortcuts.ts`, the plugin's `shortcuts()`; refused, they are given again next time);
    with the history switched off or cleared, they go too. A browser's installed web app cannot change its shortcuts.
- **From another app**: a place shared with the app (Android's share sheet: the Android app, or the installed web app
  through `share_target` in `manifest.webmanifest`), or an address tapped in another app (a `geo:` link, the Android
  app), becomes the trip there from where you are:
  - Where the share holds a point, the destination's pin goes there, with the place's name where the share gives one.
    A point can come as a `geo:` link, coordinates in a map's link (Google's pin `!3d…!4d…` before its view's `@…`,
    `?q=`/`?query=`/`?ll=`, also `loc:`; Apple Maps' `coordinate=`; OpenStreetMap's `#map=` and `mlat=`; OsmAnd's
    `lat=`/`lon=` and `pin=`), plain coordinates, or degrees and minutes (a dropped pin). A link's numbers count only
    with decimals and nothing after them (not `?q=3,5-Zimmer`), and a message's are not read as a link's (`@14.30`).
  - Otherwise its address (or its name) is put in the search box and searched, for you to pick the right result. An
    address over two lines (street, then postcode and town) is searched as one. A map's short link alone
    (`maps.app.goo.gl/…`) names no place the page can read, and says so.
  - It arrives as `#go=share&title=…&text=…&url=…` (the Android app), or as the share target's
    `?title=…&text=…&url=…`, which is taken out of the address so a reload does not share it again.
- **Once**: a saved place is left out of Recent, Frequent and the typed history rows (it is offered above them); a
  typed match already among the results is not repeated (its row's star is filled).

`saved-places-v1` holds `{ v: 1, items: [{ id, role: 'home' | 'work' | 'fav', p, name?, t }] }`, where `p` is a place
as the search history keeps it (above; a spot picked on the map also has origin `pin`), `name` the name you gave it,
`t` when it was saved. One Home, one Work, at most 30 starred, and one entry per place (the same place as in the
history: the same engine id, else the same name close by): making a starred place Home moves it (Home made Work
too; its toast says so), and Home cannot also be starred. Stored data is checked as the history's is; what is not right is left out.

## Saved journeys

The bookmark beside Share in a journey's action bar saves the journey on show (filled: saved; a tap again removes
it; "Journey saved. Find it in the search."). Like the saved places they do not depend on "Remember searches", and
neither "Clear search history", "Clear" in the search list nor "Reset all settings" touches them.

- **Which journeys**: one with a ride; not a walk only (the same at any time), not one already gone (below). The same
  rides between the same two ends (within about 10 m; a start at a station: the same station, on any platform) are
  one journey: saved once.
- **In the search**: nothing typed, in where to (not while setting Home or Work), "Saved journeys" above "Recent",
  soonest departure first: "Bern → Zürich HB", then "Tomorrow · 14:05 – 15:10 · IC 8" (the times the journey's
  headline showed). Three rows, then "Show all" (back to three once the search closes). × removes one (no undo, as
  Recent's). The rows are drawn from what is kept alone: no engine, no network.
- **Opening one** plans its trip again at its time, from its start, and picks the same rides, as a reload opens the
  journey it had ([back.md](back.md)): with the trip's list under it (Back leads there; a trip of one journey
  adds no entry for it), not as a shared journey. Only the very same rides are it (not another bus to the same
  train), on later pages and after "Try again" too; cancelled, it opens and shows so. Back while it loads ends the
  trip: an answer that comes later opens nothing. Not offered any more (the timetable changed): the trip's list,
  with "That journey isn't offered any more. These are the journeys for the same trip." Engine down: the journey
  sheet's own message and Try again (which looks for the same journey again); engine off or the day not in the
  timetable: only the sheet's message; no connection at all for the trip: only "No public transport connection
  found". With "Less outside" on it is also looked for among the journeys that walk less ([less-outside.md](less-outside.md)).
- **Offline**: its next connections are kept on the device while you are online; opened when its trip cannot be
  planned, the sheet shows them under its message, greyed, "Timetable from 14:02 — no live data" ([offline.md](offline.md)).
- **Gone by itself** 2 h after it arrives (`KEEP_AFTER_S`): there on the way, a delay included, and just after. Gone
  ones are left out when read and dropped at the next change. Late, it is kept until 2 h after it arrives now, but
  only while that journey is on show: its bookmark moves `arr` later as live times come in. A delay learnt with the
  journey closed keeps nothing longer.
- **At most 20** (`MAX_JOURNEYS`): a 21st is refused with a toast ("Remove one first").
- **A start that was where you were** (or the map centre) is kept as the stop the journey boards first ("Bern": its
  name, place and station), the walk to it dropped: opened later you are somewhere else, and the list says more.
  Saved from two spots near the same stop, it is one journey. Departing, it is looked for from a minute before its
  first ride is timetabled (not from when the walk started).
- **Not kept**: the routing settings it was planned with; opened, it is planned with the ones you have then. Only a
  shared journey found at its sender's pace alone keeps theirs (`options`), as a reload does.
- **A tap on the bookmark** of a journey over for more than 2 h since the bar was drawn saves nothing: the bookmark
  goes, with a toast saying so. A filled one whose entry is gone meanwhile (removed in another tab) shows unfilled.

`saved-journeys-v1` holds `{ v: 1, items: [{ id, j, dep, arr, t }] }`: `j` is the journey as a shared link carries
it (`SharedJourney` of `src/shared-journey.ts`: both ends, depart or arrive by, the time it was asked for, the
rides, its description, checked by that module's `valid()`; `options` only as above), `dep` and `arr` when it leaves and
arrives as shown (whole Unix seconds that make a date; `arr` moved later by a delay seen since), `t` when it was
saved. What is not right is left out, as for the saved places.

## Your stops

The star in a stop's departure board (the card of a tapped stop or platform) keeps the stop; a tap again removes it
("Stop saved. Find it in the search."). Like the saved places they do not depend on "Remember searches", and
neither "Clear search history", "Clear" in the search list nor "Reset all settings" touches them.

- **Pinning a line**: once the stop is kept, each departure has a pin button beside its row (a button of its own, so a
  screen reader reaches it and a tap on the row still follows the vehicle; its name is "Pin this line to your stop",
  then the departure's words). It pins that line towards that place (`9` towards Wabern; the same text as the badge and
  the destination on the row). With lines pinned, the search shows only those at that stop; none pinned: all lines.
  A stop removed takes its pins with it. Changes on the board and in another tab show on each other at once.
- **In the search**: nothing typed, in where to (not while setting Home or Work), "Your stops" above "Recent": each
  stop with its next 3 departures as countdowns ("9 in 3 min · 10 in 7 min", the clock time from an hour on; none
  that has left or is cancelled). Three rows, then "Show all". A tap opens the stop's board, × removes it.
- **Fresh while seen**: one engine request per stop, the same board the card asks for (`KANTE_BOARD.load()`; a board
  loaded in the last minute seeds a stop never answered, with the time it was really asked), asked again no sooner
  than an open board asks (30 s after its last ask), one stop after the other, only for the rows on show while the
  page is visible and the list open (stops shown meanwhile, "Show all", are taken in the same round; stops no longer
  shown are not asked); back online or shown again, what is due is asked at once, nothing more. The countdowns are counted again every 10 s without the engine. When the engine does not
  answer, the last times stay, greyed, with their age ("2 min ago", first, so that it is never what is cut) once
  older than 90 s; with all of them gone by it says "Departures could not be loaded." with the age; a stop never
  answered says it in grey. Never a toast. Kept in memory only: after a reload they are asked again.
- **Offline**: with the engine out of reach, once those times are old or gone by, the stop's timetable kept for
  offline use takes their place, greyed, "Timetable from 14:02 — no live data" ([offline.md](offline.md)).
- **Settings › Your stops** (shown while any is kept): in your order, with what each shows ("All lines" or its pinned
  lines), Move up, Move down, Remove (asks first). New ones go last. At most 12 stops (`MAX_STOPS`; a 13th is refused
  with a toast) and 8 pinned lines at a stop.

`favourite-stops-v1` holds `{ v: 1, items: [{ id, name, mode, lines?: [{ line, to }], t }] }` in your order: `id` the
stop's UIC number, `name` and `mode` as the platform data has them, `t` when it was starred. What is not right is left
out, as for the saved places.

## Remembered options

Settings already keep every journey preference (accessibility, walking speed, changes, transport types, map
layers, the satellite view). In addition:

- **Depart at / Arrive by**: the time sheet, opened from the "Leave now" chip, starts on the mode you last planned
  with (`timeMode`, a key of its own: writing the settings would save this tab's copy of all of them; "Now" sets
  it back to departing, "Reset all settings" removes it). Only the mode: a date or time from last time would be
  out of date.
- **Events and places** (the button in the menu): on again at the next visit if it was on (`eventsOn`), once the
  map has drawn.

Not remembered on purpose: the departure time itself, the public transport / walk tab (it follows the best
journey of each trip), and the category on the map (opening the app on a category you looked at yesterday would
be a surprise; it is under "Recent" instead).

## Code

- `src/search-history.ts`: storage, validation, ranking. Does nothing as it loads; `settings.ts` hands it the
  switch (`rememberWhen`). Tests: `tools/test_search_history.mts` (in `npm test`).
- `src/saved-places.ts`: saved places, their storage and rules. Tests: `tools/test_saved_places.mts` (in `npm test`).
- `src/saved-journeys.ts`: saved journeys, their storage and rules. Tests: `tools/test_saved_journeys.mts` (in `npm test`).
- `src/app/saved-journeys-ui.ts`: the bookmark and the rows. Its hooks elsewhere are one line each: `renderFoot()` in
  `sheet-content.ts`, `renderEmptyQuery()` in `search-pins.ts`; a row opens with `openSaved()` in `journey-nav.ts`.
- `src/favourite-stops.ts`: your stops, their storage, and which departures to show. Tests:
  `tools/test_favourite_stops.mts` (in `npm test`).
- `src/app/favourite-stops-ui.ts`: the list in the search and Settings (hooks: `renderEmptyQuery()` in `search-pins.ts`,
  `start()` in `main.ts`); `src/app/board-favourites.ts`: the star and the pins on the board (`openPlatform()` in
  `platforms.ts`).
- `src/app/saved-places-ui.ts`: the chips, setting Home or Work, the stars, the typed rows, Settings › Saved places.
  Its hooks elsewhere are one line each: `render()` / `renderEmptyQuery()` / `pick()` in
  `search-pins.ts`, `choose()`, the form's Enter and the field's blur in `trip-ends.ts`, `renderTypedHistory()` in
  `search-history-ui.ts`, `armMapPick()` in `pins.ts`, the card's actions in `place-sheet.ts`.
- `src/app/search-fill.ts`: what ↖ puts in the box (`fillText()`); the button is `fillButton()` in
  `search-pins.ts`. Tests: `tools/test_search_fill.mts` (in `npm test`).
- `src/shared-place.ts`: what a share holds (`sharedPlace()`); `src/app/shared-place-ui.ts` plans the trip there.
  Tests: `tools/test_shared_place.mts` (in `npm test`).
- `src/app/search-history-ui.ts`: the rows, and the `remember…` calls. Its hooks elsewhere are one line each:
  `render()` in `search-pins.ts` (empty and typed), `choose()`, `swapEnds()` and the form's Enter in
  `trip-ends.ts`, `enterCategory()` in `categories.ts`.
