# Explore

The third page ([layout.md](layout.md)): what one can do today, each with why and how to get there, and below it large tiles, each opening a list. No map; what
needs one opens it.

## Where the suggestions come from

Everything is in the app; nothing is asked of anybody to choose. `scripts/build-explore-data.mjs` makes `Resources/Data/Explore/explore-*.json` from what the web app has:

| | From | What is in it |
|---|---|---|
| Events | `community-events.json` (the Events add-on) | those of "Events for you" |
| Ski and bike areas | the areas of the ski and bike add-ons (OpenStreetMap) | lifts, kilometres, and the **door**: the bottom of a lift within 1 km of a stop |
| Hikes | swisstopo's open "Wanderland" routes (FEDRO, cantons, SchweizMobil) | stages with length, climb, time, highest point, difficulty, barrier-free ways, whether a stop is near both ends |
| Day trips | the places of the search (OpenStreetMap) | museums, castles, zoos, viewpoints … that have opening hours, a website and a Wikidata item, within 1 km of a stop |

Run the script again when the web app's data is renewed: `node ios/scripts/build-explore-data.mjs [the GeoPackage, already downloaded]`.

## What is good for today

`ExploreQuestion.choose` (`Explore/Model/Suggestions.swift`) is a pure function: the same question has the same answer. At most five, one of each kind before a second one, the
nearest first. Only kinds whose add-on is on; day trips need none.

- **Events**: today at a stated time, still to come when one gets there or on for another 45 minutes, at most 45 minutes away.
- **Skiing**: December to April, two hours of lifts left on arrival (they usually run from 08:30 to 16:30), at least two lifts. The more lifts, the longer the way may be (45 to 150 minutes).
  With *Lift busyness* on, LiftRadar says how many are open, and an area with none is left out; without it the line says "24 lifts, usually until 16:30", not that they are open.
- **Mountain biking**: May to October, two hours of light left.
- **Hikes**: 1 to 5 hours, nothing difficult, a stop near both ends, back half an hour before sunset, not longer to reach than to walk. Below the height that is usually free of snow in that month: a
  rule of thumb (`snowFree`), not a snow report.
- **Day trips**: from 8 km away, at most 90 minutes, open for an hour once one is there, by its own opening hours. Hours the app cannot read (seasons, some holidays) are no promise: the place is left out.
- **Without stairs or in a wheelchair**: ways signed as barrier-free and places marked accessible, no skiing or biking.

Of hikes and day trips the day picks among the eight nearest that hold: another one tomorrow, the same all day. What was shown stays as long as it is true, until one is more than 5 km further on.
After 14:00, with fewer than three left, tomorrow's are shown below.

## How long it takes

The engine is asked only for what is shown (`ExploreStore`): at most ten questions at a time, kept for an hour, cancelled when one leaves the page, not again on every step or in a train (300 m and
five minutes). The position is rounded to about 100 m. What turns out to take too long, or cannot be reached, gives way to the next one. Until an answer is there, and offline, the line says how far away it is.
Settings › Privacy says all of this.

## Left out

- **"Thun and the lake"**: a town or a region as a day trip. No data of the app says which are worth one, so there are only places with opening hours.
- **Events on certain weekdays** ("Thursdays"): their dates are in words, holidays not said. They are in the list.
- **Weather and snow**: the app has no source for them.

Scenes: `explore`, `explore:2027-07-15T09:00`, `explore-first` (no add-ons), `explore-list:hikes` (`ski`, `mtb`, `trips`).
