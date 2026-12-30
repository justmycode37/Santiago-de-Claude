# Shared trips

Share makes the link on the device. It needs no upload, account or stored trip. Web, iPhone and Android use the same
[Rust rules](../engine/rust/crates/share/src/lib.rs). A direct ride can fit in 11 characters, a trip with one change in 16.

`https://samuelserver.tail41f314.ts.net:10000/j/Jsru3aQDnx5`

## Who sees what

- A chat service fetching a preview, or a browser opening the link, sends the path to the [engine](../shared/server.json).
  The [preview handler](../engine/rust/crates/server/src/preview.rs) matches the rides against the current timetable.
  It returns Open Graph tags with station names, scheduled times in Swiss local time and lines. If a ride is missing,
  it leaves out the times. If a station is unknown, it still offers a link to Santiago.
- The picture in the preview is `/j/<key>.png`, 1200 × 630, drawn by [`card.rs`](../engine/rust/crates/server/src/card.rs) as the
  apps draw a trip: when each ride leaves and from where, its line in its [colour](line-colours.md), and when one arrives.
  With more than four rides the changes are only counted. A trip on foot, or one whose rides are gone, has the app's icon.
  `CARDS=<folder> cargo test -p kante-server card` writes examples.
- A browser continues to the website with the short key after `#`. The native apps can read a path directly.
  All three resolve names and plan the trip locally from the timetable and map. They need no old share
  records. A browser following the preview URL still needs the preview host to be reachable.
- For a trip with any coordinates, only the public rides go in the path. The complete key, including points and stays,
  goes after `#`. The browser uses that key when opening the app. The preview request omits it. A walk with a point
  has no rides to preview and links straight to the website with a fragment.
- Anyone with the complete URL can read it, including any coordinates. The chat service that receives the message
  has that URL too. A preview request can happen before anyone taps the link.

## Older links

The website's own short fragments, such as `https://justmycode37.github.io/Santiago-de-Claude/#Jsru3aQDnx5`, open as before in all three apps. The address bar shows that form.

## How a ride is named

Timetables number their trips anew with each issue, so a trip number says nothing a week later (of 67 trips, 63 had another one). A ride is therefore named by what a
passenger would say of it:

    <station>|<planned departure, seconds since 1970>|<station>|<line>      st:Parentch:1:sloid:7000|1798459620|st:Parentch:1:sloid:3000|IC1

- The stations are `from.quay.stationId` and `to.quay.stationId`, the departure is `from.aimedDep`: the planned one, never the one with a delay.
- The line is `line.name`, or `line.category` where that is empty, without spaces and `|`. A link has only a check of it, one of 61: `~17`.
- The rides of a trip are joined by spaces. On foot there are none: `""`.

The same name is used for everything that is kept: the saved journeys, their cards on the first page, the reminders, Back and a reload.

## What a link says

The number of rides, their stations and departures, the checks of their lines, the places it goes by and how long one stays there; where it begins and ends only if that is not the first or
the last stop. A place is a station's number or a point to about a metre and a half.

It does not say names (the engine knows what a station is called and what is at a point), the sender's settings, or a description. The numbers are packed one after the other without gaps
and written in letters and digits, so that a message app takes all of it for the link and nothing in it is ever escaped.

A trip is shared from its first stop to its last, not from where the sender stands. Where a place one goes by is on the walk to the first stop, or is that stop, the trip begins at that
place (likewise at the end). Only of a trip on foot all the way does the link say the sender's point. It is shared at the time one sets out.

The minute of departure starts over after four years: the one nearest to now is meant.

## The questions

    {"share":{"write":{"trip":{"from":{"id":"st:…"},"to":{"lat":47.37,"lon":8.54},"via":[{"id":"st:…","stay":600}],"rides":"…","at":1798459560}}}}
    {"share":{"read":{"link":"Jsru3aQDnx5","now":1798459000}}}

`send` returns the path and optional fragment for Share, or just the fragment for a walk with points.
`write` answers with the short key, or null where the trip cannot be said (a place outside of the area, more than 15 rides). `read` answers with the same `trip`, or null: this is no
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

The timetable is on the device, the map of the ways on foot comes in pieces, as a question needs them. Where the server is away and a piece is missing, an ordinary search has no answer (a personal one is
[estimated](../engine/client/README.md#without-the-map)). A trip that is known by its rides has one: the engine leaves the whole map aside and puts together that trip alone (`Engine::ask_roughly`, `Plan::known`), without others to choose from. Its rides and
the time for a change are the timetable's. Every walk is estimated from the distance and marked `approximate`, so the apps draw it as a guess and do not call it step-free. A trip on foot
is not told like this.

Such an answer has no live data (`PlanResponse.realtime`). While the trip is open and the traveller is not following it, the apps can ask again
for the same rides. The first live answer replaces the estimated walks and adds other connections. The original privacy restrictions apply on every retry.
The local engine reads existing geographic files for saved trips and private locations.
A public station link may allow it to download missing files. The station lookup itself runs locally.

The names of the ends come from `Reverse`: with `station` for a station, with a position for a point.

The Now card keeps a local copy of the journey, including its walks. Each time the card needs news, the app asks
the local engine to `Refresh` the whole journey. The engine's `said` covers cancellations, skipped stops and missed
connections, including the time needed to walk between platforms. If a timetable update has changed the trip IDs,
the app can use the ride names in the bookmark to find the same journey again. Only the requested match counts.
Without a match, the written bookmark remains available. The local copy never becomes part of the shared link.
