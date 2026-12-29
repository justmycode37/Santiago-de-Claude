# Shared trips

A shared trip is its link and nothing else: no server keeps anything of it. The link opens as long as the app does, and shows the very trains that were on show, also after a new
timetable.

`https://justmycode37.github.io/Santiago-de-Claude/#Jsru3aQDnx5`

In the short form, what comes after the `#` is 11 characters for a direct trip, 16 with one change, 22 with two. It is written and read once, in Rust
([`engine/rust/crates/share`](../engine/rust/crates/share/src/lib.rs)), and all three apps ask the [rules](../engine/rust/crates/rules/README.md) on the device for it.

## Reading the schedule without a timetable

Share on the website writes a snapshot when the selected journey has all its scheduled calls. The address bar, calendar, phones and trips that cannot be packed keep the short form.
For example, this link includes the scheduled IC8 from Zürich HB to Olten.

`https://justmycode37.github.io/Santiago-de-Claude/#j1.Jsru3aQDnx5.13DzYqW8GKgIwaiBf8JtaDFHXQgV3h`

With the website and its rules already loaded or cached, opening the snapshot needs neither a timetable nor a connection. **Show journey** then looks up the rides against the current timetable.
The phones use the same reader for the timetable lookup. Their offline view and snapshot sender are tracked in [#791](https://github.com/justmycode37/Santiago-de-Claude/issues/791).

- `share.pack` takes the short trip and a schedule. `share.open` returns both. `share.read` accepts either format for planning.
- `j1.<short link>.<details><check>` uses the existing base 62 packing. The details fix the four-year window, restore departure seconds and line names, and add arrival times, places, directions, platforms, through services and walk durations and distances. Vias and stays come from the short trip. Routing preferences, live estimates, geometry and lists of intermediate stops stay out.
- [The codec](../engine/rust/crates/share/src/snapshot.rs) reuses earlier words. Its frozen 1,024-row dictionary comes from the December 2026 ATLAS data in `data/stops/platforms.js`. Rank names by their largest platform count at a stop, multiplied by 100 for rail, break ties by name and sort the selected rows by name. The other two columns are the mean latitude and longitude in units of 0.00001 degrees. They compress nearby platform coordinates by storing the difference. Other positions and names go into the link in full. Never regenerate this file for v1.
- A three-character CRC-16 detects accidental damage. It cannot verify who made a link. The decoder limits the token to 1,800 characters and checks it by writing it back. Run `npm test -- test_trip_snapshot` for round trips and token lengths across the example journeys.

### Link previews

A host serving `GET /j/{token}` can render the title and scheduled times directly from the link. The [preview handler](../engine/rust/crates/server/src/preview.rs) uses no trip storage or planner. It forwards browsers to the published app with the snapshot in the fragment.
To use it, set `journeyPreviewUrl` to the serving HTTPS origin in the sending website's config. Deploy the reader and handler first. Static GitHub Pages builds keep fragment links.

Everyone with a link can read its contents. A preview URL also sends the itinerary to the host and its request logs. A private approach walk is dropped when the sender's position is replaced by the boarding stop, likewise at the end. Where the sender's own pin has to stay, the website uses a fragment even with previews enabled.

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

A saved journey's card asks `GetTrip` with a ride's name as `id` and no date: the answer says in `from_seq` and `to_seq` where one gets on and off.
