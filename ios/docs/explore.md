# Explore

The third page ([layout.md](layout.md)): what one can do today and at the weekend, each with why, when to leave and how long the way is, and below it large tiles, each opening a list. No map; what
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

`ExploreQuestion.choose` (`Explore/Model/Suggestions.swift`) is a pure function: the same question has the same answer. At most four, one of each kind; a second one
only where the other kinds have nothing. In the ski season skiing comes first, else a hike; within a kind the nearest that is worth it. Only kinds whose add-on is on; day trips need none.

- **Events**: today at a stated time, still to come when one gets there or on for another 45 minutes, at most 45 minutes away. What many go to (a market, a concert, a festival, an
  exhibition, by its name) and what was chosen in "Events for you" before the rest, and what is for somebody in particular (language learners, women, advice …) last. The listings are of community
  events: they have few of the first.
- **Skiing**: December to April, two hours of lifts left on arrival (they usually run from 08:30 to 16:30), at least two lifts. The more lifts, the longer the way may be (45 to 150 minutes).
  With *Lift busyness* on, LiftRadar says from 09:00 how many are open, for four areas an hour at most, and an area with none is left out; else the line says "Ski area · 24 lifts", not that they are open.
- **Mountain biking**: May to October, two hours of light left.
- **Hikes**: 1 to 5 hours, nothing difficult, a stop near both ends, back half an hour before sunset, not longer to reach than to walk. Below the height that is usually free of snow in that month: a
  rule of thumb (`snowFree`), not a snow report.
- **Day trips**: from 8 km away, at most 90 minutes, open for an hour once one is there, by its own opening hours. Hours the app cannot read (seasons) are no promise, nor are those that say nothing of holidays on a day that is one, if only in some cantons (26 December): the place is left out.
- **Without stairs or in a wheelchair**: ways signed as barrier-free and places marked accessible, no skiing or biking.

Of hikes and day trips the day picks among the eight nearest that hold: another one tomorrow, the same all day. What was shown stays as long as it is true, until one is more than 5 km further on.

**For the weekend** (below, from Monday to Saturday): the same choice as of 08:00 on Saturday and on Sunday, two for each day (three on a Saturday, for Sunday), other ones than today's, and on Sunday other kinds
before those of Saturday. Whether lifts are open is not known days ahead. On a Sunday after 14:00, with fewer than three left for today, tomorrow's are shown instead.

## When to leave, and how long it takes

The engine is asked only for what is shown (`ExploreStore`): at most fourteen questions at a time, kept for an hour, cancelled when one leaves the page or something lies over it (`AppModel.isOnShow`), not again on every step or in a train (300 m and
five minutes). A way that leaves within half an hour is asked for again after four minutes, or once one is 100 m further on. The position is rounded to about 100 m. Where
none is good enough (`LocationService.goodFix`: under two minutes old, under 500 m off) a new one is waited for, three seconds at most (`keepFixGood` renews it while the page is on show), and then the map's middle is taken. What turns out to take too long, or cannot be reached, gives way to the next one. Until an answer is there, and offline, the line says how far away it is.
To an event and to a place that opens later it asks for the journey that arrives in time, else, or when that one has left already, for the next one. One that is cancelled or misses a change is no way there. Once the time to leave has gone by it asks again.
On foot one leaves in time for it, or now. An event whose way nobody has said yet has the time it starts at the end of its row.
Settings › Privacy says all of this.

## Left out

- **"Thun and the lake"**: a town or a region as a day trip. No data of the app says which are worth one, so there are only places with opening hours.
- **Events on certain weekdays** ("Thursdays"): their dates are in words, holidays not said. They are in the list.
- **Weather and snow**: the app has no source for them, so skiing is suggested by season, hours and lifts, and never as "with snow".

Scenes: `explore`, `explore:2027-07-15T09:00`, `explore-first` (no add-ons), `explore-list:hikes` (`ski`, `mtb`, `trips`).
