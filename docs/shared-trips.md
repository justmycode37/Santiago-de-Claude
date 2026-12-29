# Shared trips

A shared trip is its link and nothing else: no server keeps anything of it. The link opens as long as the app does, and shows the very trains that were on show, also after a new
timetable.

`https://justmycode37.github.io/Santiago-de-Claude/#Jsru3aQDnx5`

In the short form, what comes after the `#` is 11 characters for a direct trip, 16 with one change, 22 with two. It is written and read once, in Rust
([`engine/rust/crates/share`](../engine/rust/crates/share/src/lib.rs)), and all three apps ask the [rules](../engine/rust/crates/rules/README.md) on the device for it.

## The timetable in the link

Share always sends the longer form, which has the planned rides in it: times, stops, platforms, lines and directions. For the trip above:

`https://justmycode37.github.io/Santiago-de-Claude/#j1.Jsru3aQDnx5.E9pXjpfgSfJxRoXA2MSB4P30USrO`

It opens like the short one: the app looks the rides up and shows the trip as it is now. Only where that fails, as there is neither a connection nor a timetable on the device, does the page
with **Try again** show the timetable from the link, headed "The timetable as it was shared". The app itself must be on the device, or in the browser's cache.

The address bar and the calendar have the short form. So does a trip on foot, and one the longer form cannot say.

- `share.pack` takes the trip and its `schedule`, `share.open` answers with both, `share.read` accepts either form.
- `j1.<short link>.<details><check>` is packed as the short link is ([the code](../engine/rust/crates/share/src/snapshot.rs)). The details are the four-year window, the seconds of a departure
  and what the short link leaves out. Vias and stays are those of the short link. No walks, delays, settings or stops in between.
- A name that was there before is not written again, and the 1,024 names of [the list](../engine/rust/crates/share/src/stations-v1.tsv) are a number: from the ATLAS data of December 2026
  in `data/stops/platforms.js`, those with the most platforms at one stop, a railway's counted a hundred times. Its two columns are the mean position in units of 0.00001 degrees, to which
  a platform's is a small difference. The list never changes: the links that were sent count its rows.
- The check of three characters finds damage. It does not say who made a link. A link has at most 1,800 characters, and what was read must give the same link again.
- `node apps/web/tests/test_sent_timetable.mts` prints how long the links of the example journeys are.

Whoever has the link can read all of it: the names of both ends too, which the text sent with it has as well.

## How a ride is named

Timetables number their trips anew with each issue, so a trip number says nothing a week later (of 67 trips, 63 had another one). A ride is therefore named by what a
passenger would say of it:

    <station>|<planned departure, seconds since 1970>|<station>|<line>      st:Parentch:1:sloid:7000|1798459620|st:Parentch:1:sloid:3000|IC1

- The stations are `from.quay.stationId` and `to.quay.stationId`, the departure is `from.aimedDep`: the planned one, never the one with a delay.
- The line is `line.name`, or `line.category` where that is empty, without spaces and `|`. A link has only a check of it, one of 62: `~17`.
- The rides of a trip are joined by spaces. On foot there are none: `""`.

The same name is used for everything that is kept: the saved journeys, their cards on the first page, the reminders, Back and a reload.

## What a short link says

The number of rides, their stations and departures, the checks of their lines, the places it goes by and how long one stays there; where it begins and ends only if that is not the first or
the last stop. A place is a station's number or a point to about a metre and a half.

It does not say names (the engine knows what a station is called and what is at a point), the sender's settings, or a description. The numbers are packed one after the other without gaps
and written in letters and digits, so that a message app takes all of it for the link and nothing in it is ever escaped.

A trip is shared from its first stop to its last, not from where the sender stands. Only where there is no such stop does the link say the point itself: on foot all the way, and where a
place one goes by is on the walk to the first stop or is that stop (likewise at the end). A walk is shared at the time one sets out.

The minute of departure starts over after four years: the one nearest to now is meant.

## The questions

    {"share":{"write":{"trip":{"from":{"id":"st:…"},"to":{"lat":47.37,"lon":8.54},"via":[{"id":"st:…","stay":600}],"rides":"…","at":1798459560}}}}
    {"share":{"read":{"link":"Jsru3aQDnx5","now":1798459000}}}

`write` answers with the text after the `#`, or null where the trip cannot be said (a place outside of the area, more than 15 rides). `read` answers with the same `trip`, or null: this is no
link of ours. `at` is when to look from: a minute before the first departure, a quarter of an hour where one walks there.

A link of before December 2026 (`#r=…`) is read as well, with its names and `arrive_by`. It did not say which rides they were, only a number made of the old trip numbers: `rides` is
missing, and the trip opens as a search at its time. The short links of the old server (`#s=…`, `/s/…`) are gone with what it had kept.

## How a trip is found again

The app asks for one `Plan` with the trip's ends, its vias and `at`, and names the rides in `choose.wanted.rides`. The engine looks each ride up in its timetable and puts the trip
together from them ([`plan/restore.rs`](../engine/rust/crates/answer/src/plan/restore.rs)), whatever a search would offer:

- the same stations, the same line, the same minute: that ride;
- the same line up to 15 minutes earlier or later, and not before one is there: that ride, and `choice.changes` says so (`stop`, `dep`, `dep_now`);
- another line at that very minute, and nothing else then: that ride, as the line may have been given another name, and `choice.changes` says so (`line_now`);
- none: `choice.changes` has the ride without `dep_now`, `choice.wanted` is empty, and the offers are what a search finds.

`choice.wanted` is the id of the trip, which is among the offers, and the best one too. Then the app keeps the names of the rides it was given (`rides`) in place of those of the link.

| | The apps say |
| --- | --- |
| a ride is gone | The 14:05 from Olten no longer runs. |
| a ride was moved | Now leaves Olten at 14:07 instead of 14:05 |
| it is of another line | The 14:05 from Olten is now line 7 |
| the link or its places cannot be read | This shared journey could not be read. |

### Without the map

The timetable is on the device, the map of the ways on foot comes in pieces, as a question needs them. Where the server is away and a piece is missing, a search has no answer. A trip that
is known by its rides has one: the engine leaves the whole map aside and puts together that trip alone (`Engine::ask_roughly`, `Plan::known`), without others to choose from. Its rides and
the time for a change are the timetable's. Every walk is estimated from the distance and marked `approximate`, so the apps draw it as a guess and do not call it step-free. A trip on foot
is not told like this.

The names of the ends come from `Reverse`: with `station` for a station, with a position for a point.

The Now card keeps a local copy of the journey, including its walks. Each time the card needs news, the app asks
the local engine to `Refresh` the whole journey. The engine's `said` covers cancellations, skipped stops and missed
connections, including the time needed to walk between platforms. If a timetable update has changed the trip IDs,
the app can use the ride names in the bookmark to find the same journey again. Only the requested match counts.
Without a match, the written bookmark remains available. The local copy never becomes part of the shared link.
