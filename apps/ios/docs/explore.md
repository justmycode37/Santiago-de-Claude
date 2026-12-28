# Explore

The third page ([layout.md](layout.md)): what one can do today and at the weekend, each on a large photo, with when to leave and how long the way is, and between them large tiles, each opening a list. No map; what
needs one opens it.

## The page

- **The cover** (`ExploreCover`): what is good for today, and once hardly anything is left of it for tomorrow ("In the evening", below), one photo from edge to edge under the clock, the next ones beside it. Over the name what it is and when ("Skiing · today"), below it one line, what
  one has to know of today, and on glass when to leave. The photo goes slower than its words as one swipes. After six seconds the second one comes by itself, once, never after a touch, and not with Reduce Motion, VoiceOver or
  Switch Control. A tap opens the suggestion (`SuggestionScreen`): the same photo grows into its head, and "Directions" plans the journey that was promised. A ski area has "Plan a ski day" beside it (with very large text a row of the page instead), which finds its own times ([outdoors.md](outdoors.md), "Ski day").
- **With a photo first**: a town, a castle or a museum without a photo of its own (or whose photo cannot be had: offline, in Low Data Mode, or it failed the last time and there is no second one) is not on the cover but in "More ideas near you" below the tiles, on a plain card. That is a row of three; what has a photo of its own and found no room on the cover comes first there, then what has an example, plain ones last. The choice is made for each by itself, by the same rules, so the
  cover is full wherever there are enough photos. With a single photo one plain card with a time comes behind it, never first (`reviewGuest`); with none the cover shows what the season is best for and says that the ideas are further down. Decided when a card is put on show (`ExploreStore.hadPhoto`): a photo that fails then, or
  one that can be had later, moves no card until one has been away for five minutes.
- **A card needs a journey**: as soon as one of them has a time to leave, those without go (`ExploreStore.cover`); an answer that comes late is put behind. Only while nobody has said any (offline) they say how far away they are.
- **Its lower edge goes over into the page** (`PhotoFinish.End`): the photo grows out of focus, then lighter in a haze of its own colour, and that into white; into the dark page it sinks. The words end above it, and the first tile comes up out of it. With Reduce
  Transparency without the blur. The opened suggestion's photo ends the same way.
- It is as high as leaves the first tile, over the whole width, its name above the strip: at rest the strip lies over one photo only, on every iPhone. With very large text the cover fills the screen; its line and its note go before the rest where there is no room.
- **Before the choice is made**, and where there is nothing for today or tomorrow, it shows what the season is best for, under "Today", or "Tomorrow" once it is known that today has nothing left (`ExploreStore.isTodayOver`). "Nothing more near you today" stands there only when tomorrow has nothing either, or nobody can say how to get there (offline); not when only the questions did not suffice. A card that still waits for its answer has an example or a plain ground and grey words, and cannot be tapped.
- **A tile opens its list at once.** Where its add-on is off, the tap turns it on: it is free and in the app.
- "Explore" is not written on it; VoiceOver has it as the page's heading, first of all, then the cards, each with "1 of 4".
- **Over night**: an opened suggestion belongs to the day it is for and closes when that is over (what was opened from it stays until one comes back). One for tomorrow stays over midnight and says "today" then; its time and "Directions" are that day's, and once the day has begun and the time has gone by, "Directions" asks from now on. So does the cover (`ExploreStore.turnDay`): tomorrow's cards are today's at midnight, the same ones; first seen after 08:00 they go, as some may be over, and before that those one had to leave for already.
- **The clock and the menu's button** are white as long as a photo lies under the clock (`UnderClock`, `AppModel.isTopOnPhoto`). With Increase Contrast and Reduce Transparency too: the photo is shaded for them (on the map the edge is solid then, `isTopDark`). From photo to photo they stay white: the gap between two is not counted, and they go dark only when none has lain there for a moment.

## The photos

`Resources/Data/Explore/photos.json` says which there are (`ExplorePhotos`): of activities, and of places by the file and id of the data ("ski/murren-schilthorn"), each with author, licence, page, the point every crop keeps in
sight, its tone, its season and, where checked, one line in each of the app's languages.

- **Which one**: the place's own or none. A town, a castle, a museum or a viewpoint never stands over the photo of another one: without its own, or until that is there, its card is plain, in the tone of the photo to come or the colour of its kind, with a large quiet symbol of the kind (`PlainLook`), and a row without one is a plain row.
  Only what one *does* has an example (somebody on skis, a hiker, a concert: ski and bike areas, hikes, events), no photo twice as long as there are others. The card and the list's picture then say "Example photo", VoiceOver "The photo is an example."
- **Of the season** (`isSeasonal`): a hike's and a viewpoint's green photo is tagged `summer` and is not shown from December to April; the hike has an example then, the viewpoint none. Towns, castles and museums keep theirs all year.
- **Only with a name**: a photo without author, licence or https page is left out as the file is read, and one that cannot be read takes no other with it.
- **Where from**: the activities and the places most likely suggested are in the app, the others come from Wikimedia Commons when they are shown, at most 40 MB of them stay in the caches (`PhotoFiles`; erased with the search history, also one that is on its way just then). Not in Low Data Mode.
- **Until it is there** (`Pick.next`, `PhotoPoster`) the example or the plain card stands in its place, and the photo comes softly over it. A place's own line stands only on its own photo.
- **Another try** (`PhotoShelf`) when one comes back to the page, when the network is back, and once after Wikimedia's pause.
- **Politely**: only what is on the screen or comes next is asked for, two at a time, none twice at once, nothing that is scrolled by; after a "too many requests" nobody asks for as long as Wikimedia says, else for a minute (`PhotoDoor`). It gets the app's name and version, no address of anybody. Redirects are followed only by https within wikimedia.org, only an `image/…` of at most 6 MB and 40 million pixels is taken.
- **Memory**: only the part that is shown is decoded, at its size (`PhotoCrop.cut`), one photo after the other on a thread of their own (`PhotoLine`: the system's decoder lets its caller wait, and ten at once held up all of the app's background work); what is on no card any more is held up to 32 MB. The shades are worked in in the same line.
- **When they are made** (`PhotoStage`): the app keeps its three pages alive, so at the start only the photo the page opens with is made, the others when Explore is first in front. After a memory warning behind another page all of them go, and are made again when one comes back.
- **White on it** (`PhotoShade`): behind the words, and only there, the photo is multiplied by a shade as deep as white needs on the pixels that lie there: 4.5 : 1, with Increase Contrast 7 : 1. Only the blue of sky and snow keeps its colour in it; every other hue leaves a breath and is nearly neutral, else the shade looks like a filter. The one under the clock has the
  colour of what lies there. `ExplorePhotosTests` looks at every photo in the app at every crop.
- **All of that is in the picture** (`PhotoFinish`): shades and soft end are worked into it once, beside the main thread, for its place, its words and the page's colour. Nothing is blurred or blended while the page moves. A little noise in the rounding keeps slow changes of colour without steps.
- **New ones**: somebody looks at a photo, chooses it, and writes it into `scripts/explore-photos/choice.json` (its line into `lines.json`). `build.py` there loads it from Commons, checks its licence and its width, cuts and shrinks it, and makes sheets
  to look at; `take.py` brings what was made into the app, and `cover.py` shows each as the cover crops it, with the words' area on it: there no face, tower or train is cut off or under the words. Nothing is chosen by a machine.
- **Whose**: "Photo: author, licence" on the opened suggestion, a link to its page; "Photo credits" at the end of the page and of its lists opens Settings › Acknowledgements › Wikimedia Commons, where each has its page and its licence.

## Where the suggestions come from

Everything is in the app; nothing is asked of anybody to choose. `scripts/build-explore-data.mjs` makes `Resources/Data/Explore/explore-*.json` from what the web app has:

| | From | What is in it |
|---|---|---|
| Events | `community-events.json` (the Events add-on) | those of "Events for you" |
| Ski and bike areas | the areas of the ski and bike add-ons (OpenStreetMap) | lifts, kilometres, and the **door**: the bottom of a lift within 1 km of a stop |
| Hikes | swisstopo's open "Wanderland" routes (FEDRO, cantons, SchweizMobil) | stages with length, climb, time, highest point, difficulty, barrier-free ways, whether a stop is near both ends |
| Day trips | the places of the search (OpenStreetMap) | museums, castles, zoos, viewpoints … that have opening hours, a website and a Wikidata item, within 1 km of a stop |
| Historic towns | the federal inventory of townscapes worth protecting (ISOS, Federal Office of Culture) | its towns and small towns |
| Viewpoints, parks, bridges, fountains | the places of the search | those without opening hours that two Wikipedias or more write about (bridges and fountains: three), no towers; how high up one walks to a viewpoint |

Run the script again when the web app's data is renewed: `node apps/ios/scripts/build-explore-data.mjs [the GeoPackage, already downloaded]`, or only parts of it: `… trips sights`.

### The inventory of townscapes: source and terms

- **Data**: "ISOS - Federal Inventory of Swiss heritage sites of national importance since 2021 - Site records" by the Federal Office of Culture (FOC, BAK), `ch.bak.bundesinventar-schuetzenswerte-ortsbilder` on data.geo.admin.ch, file `ISOS_V2_20260915.xtf` (as of 15 September 2026), **fetched on 24 December 2026**. The app has only names, kinds and centre points of towns from it: no plans, texts or photos.
- **Terms**: the [metadata record on geocat.ch](https://www.geocat.ch/datahub/dataset/954451d0-f68a-4785-92e1-60aff077dd91), which geo.admin.ch's [terms of use](https://www.geo.admin.ch/en/general-terms-of-use-fsdi) name as the place for it, says "Opendata BY: Open use. Must provide the source." ([terms_by](https://opendata.swiss/en/terms-of-use/#terms_by)). The licence link of the download service (STAC) points to [terms_by_ask](https://opendata.swiss/en/terms-of-use/#terms_by_ask) instead: the same, but commercial use needs the owner's permission. **Not settled**: ask the FOC before the app is used commercially.
- **Credit**: both ask for "the source (author, title and link to the dataset)", no fixed wording; the record adds "© BAK, Bern". Settings › Acknowledgements has all of it, with the title in German as published.

## What is good for today

`ExploreQuestion.choose` (`Explore/Model/Suggestions.swift`) is a pure function: the same question has the same answer. At most four, one of each kind; a second one
only where the other kinds have nothing. In the ski season skiing comes first, else a hike; within a kind the nearest that is worth it. Only kinds whose add-on is on; day trips need none.

- **Events**: today at a stated time, still to come when one gets there or on for another 45 minutes, at most 45 minutes away. What many go to (a market, a concert, a festival, an
  exhibition, by its name) and what was chosen in "Events for you" before the rest, and what is for somebody in particular (language learners, women, advice …) last. The listings are of community
  events: they have few of the first.
- **Skiing**: December to April, two hours of lifts left on arrival (they usually run from 08:30 to 16:30), at least two lifts. The more lifts, the longer the way may be (45 to 150 minutes).
  With *Lift busyness* on, LiftRadar says from 09:00 how many are open, for four areas an hour at most, and an area with none is left out; else the line says "Ski area · 24 lifts", not that they are open.
- **Mountain biking**: May to October, two hours of light left.
- **Hikes** (on a photo called by the route's own name where the route has only this stage, else by the two towns, "Bern – Münsingen"; opened, with the exact start and end): 1 to 5 hours, nothing difficult, a stop near both ends, back half an hour before sunset, not longer to reach than to walk. Below the height that is usually free of snow in that month: a
  rule of thumb (`snowFree`), not a snow report.
- **Day trips**: at most 90 minutes away. One of each sort (museums, castles, zoos, towns, viewpoints, and as one sort parks, bridges and fountains) before a second one of any, in turn one with a door and one in the open; of two within 300 m only one, also where the other one is suggested already, with or without a photo, today or on another day (`beside`).
  - With a door: from 8 km away, open for an hour once one is there, by its own opening hours (below). Where these cannot be read, or say nothing of holidays on a day that is one, if only in some cantons (26 December), or on 24 December, the row says "check the opening hours",
    comes after those that are open and is suggested for the middle of the day only.
  - In the open: with an hour of daylight; a viewpoint one walks up to only where there is usually no snow; parks, bridges and fountains at most 30 minutes away. That nobody shuts them is all the app knows, so the row says what it is and never "open". Early in the morning one is there at 09:00, or from 10 km on leaves at 08:00 at the earliest.
  - In the open but with hours (viewpoints, towers, gardens, a path among treetops: `isOpenAir`, marked by the script): until its hours end or the sun sets, whichever is earlier, and only with an hour of daylight. What is open day and night is
    a sight like any other. So is the Staubbach fall: its hours in OpenStreetMap are the same all year and say nothing of the fall itself (`NO_HOURS`).
- **Without stairs or in a wheelchair**: ways signed as barrier-free and places marked accessible, no skiing or biking.

The page asks three times for a day: those with a photo for the cover (four); then a row of three, those with a photo first (`ExploreQuestion.own`; a day trip may take two hours there instead of an hour and a half, `isFar`), and what is left of it with those without (`pictured`, `isPlain`). With fewer than two photos all of them are on the cover, and there are up to four without. "For the weekend" takes what has a photo of its own first, too.

Of hikes the day picks among the eight nearest that hold, of day trips among the nearest three of each sort: another one tomorrow, the same all day. What was shown stays as long as it is true, until one is more than 5 km further on.

**Opening hours with seasons**: `SeasonalHours` works out which of OpenStreetMap's rules count on a day, and `OpeningHours` reads those as it does everywhere else. Understood are months, dates and days from Easter, in lists and
ranges, over the turn of the year and with a year; the first or last Sunday of a month; and remarks. What is shut on a day stays shut unless a later rule names that very day, and what is shut for a season unless one names a season or a day; a place that only opens "by appointment" is not suggested. Not known are school holidays, week
numbers, sunset, any other remark, and the hours of a year that has gone by. The place's own page shows such hours as they are written.

**In the evening**: with one or none left for today, the cover goes on with tomorrow ("Skiing · tomorrow", "Leave 08:12"): the same choice as of 08:00 tomorrow, by tomorrow's light, hours, season and events, today's first and four in all. Whether lifts are open then is not known, and
nothing is said about it. A card for tomorrow needs its journey: grey or with its distance while it is asked for, gone when nobody answers, and when the page is left before that (but for the one that was opened: its photo shrinks back into it). One of today's that nobody could say the way to just now still counts as left: a short failure in the morning brings no card for tomorrow. Once that has failed twice in a row it counts no more.

**For the weekend** (below, from Monday to Saturday): the same choice as of 08:00 on Saturday and on Sunday, two for each day (three where only Sunday is left), other ones than the cover's, and on Sunday other kinds
before those of Saturday. A day that is on the cover is not here: on Friday evening it is Sunday alone, and on Saturday evening the row is gone. Whether lifts are open is not known days ahead. On a Sunday after 14:00 with two left for today, or when nobody can say the way to tomorrow's, tomorrow's are here instead.

## When to leave, and how long it takes

The engine is asked only for what is shown (`ExploreStore`): at most fourteen questions at a time, four of them left for the days to come, kept for an hour, no more after a round without any answer (then one the next minute, the one that has failed the least; a round of nothing but such as fail each time ends nothing, twice at most), cancelled when one leaves the page or something lies over it (`AppModel.isOnShow`), not again on every step or in a train (300 m and
five minutes). A way that leaves within half an hour is asked for again after four minutes, or once one is 100 m further on. The position is rounded to about 100 m. Where
none is good enough (`LocationService.goodFix`: under two minutes old, under 500 m off) a new one is waited for, three seconds at most (`keepFixGood` renews it while the page is on show; what the page is drawn by is `hasGoodFix`, not every fix), and then the map's middle is taken. What turns out to take too long, or cannot be reached, gives way to the next one, in the same row (`inPlace`). So that nothing goes away under a finger, a suggestion that may still go is a grey card (`isAsked`) until its answer is there, for four seconds at most (`patience`); one within a kilometre is there at once. Each answer counts as it comes; none waits for the slowest.
**On the cover** one that says there is no way, or too long a one, or that no lift runs, takes its card away, late or not: "29 km away" on a photo over the whole screen promises nothing. (So it was with Les Prés-d'Orvin: its answer, 74 minutes, came after 4.9 s.) Cards that can be read, up to the one in front, stay until their own answer is there,
and none changes its place.
**Of the days to come** a card that can be read stays while the page is in front: a late answer adds the time, and one that says there is no way leaves the card with its distance until the page is left.
Offline, and where the questions are used up, the line says how far away it is.
To an event and to a place that opens later it asks for the journey that arrives in time, else, or when that one has left already, for the next one. One that is cancelled or misses a change is no way there. Once the time to leave has gone by it asks again.
On foot one leaves in time for it, or now. An event whose way nobody has said yet has the time it starts at the end of its row.
Settings › Privacy says all of this.

## Left out

- **"Thun and the lake"**: a region as a day trip. No data of the app says which are worth one; towns are there by themselves.
- **Castles and sights without opening hours**: many are somebody's home, and nothing says which.
- **Events on certain weekdays** ("Thursdays"): their dates are in words, holidays not said. They are in the list.
- **Weather and snow**: the app has no source for them, so skiing is suggested by season, hours and lifts, and never as "with snow".

For pictures with other photos: `-santiago.explore-photos <folder>` with a `photos.json` of its own; `-santiago.explore-turns YES` lets the cover turn by itself.

Scenes: `explore`, `explore:2027-07-15T09:00`, `explore:2026-12-28T22:00` (tomorrow on the cover), `explore-first` (no add-ons), `explore-waiting` (the grey rows, held), `explore-list:hikes` (`ski`, `mtb`, `trips`), `explore-open:0` (a suggestion opened),
`explore-in:ar` (in another language, here from right to left), `explore-scrolled:180` (the page so far down; `0,150`: between two photos of the cover), `explore-meter` (late frames, and memory: at the start, on the page, behind the map and after a memory warning there).
