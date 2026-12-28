# Journeys, departures and live data

Everything the app knows about public transport comes from the team's Kante engine (`engine/`, hosted at
the address in `shared/server.json`; its API is protobuf, [`engine/proto/kante/v1/engine.proto`](../engine/proto/kante/v1/engine.proto),
explained in [`engine/docs/LIVE-API.md`](../engine/docs/LIVE-API.md); the app's types are generated from it into `apps/web/src/gen/`). There is no second timetable behind it: when the engine is
switched off or cannot be reached, the app says so where a journey or a departure board would be, and the map,
search, events and places go on working.

## The engine's client: `apps/web/src/engine.ts` (`KANTE`)

The one place that knows where the engine is and whether it is up.

- **Address.** `APP_CONFIG.kanteUrl` in `config.js` (`''` switches the engine off), else our server (`shared/server.json`).
  `?engine=off` or `?kante=off` in the page address switches it off; `?kante=<url>` points the page at an engine on
  this machine (`localhost`, `127.x`, `[::1]`). Any other `?kante=<url>` is ignored (and logged): the engine learns
  where the traveller is and where they are going, so a link may not choose who receives that.
- **In the browser.** Where the server has the files for it, the same engine runs in a worker and answers first
  (`apps/web/src/engine-rpc.ts`, [`engine/client/README.md`](../engine/client/README.md)); not with `?engine=server`.
- **Calls.** gRPC-Web (Connect, binary), each through `call()` with the generated request and answer messages.
- **Availability.** A failed request (no answer, too slow — the timeout covers the body too —, UNAVAILABLE,
  RESOURCE_EXHAUSTED, INTERNAL, UNKNOWN …) marks the engine down; any answer, a refusal included, marks it up. Nothing is held back while it is down: each
  caller asks at its own pace (live trips every 30 s, vehicles every 15 s, Scan every 15 s, the meta every 30 s while
  it is not known), so every attempt is a real request.
  A time limit that fires late means that the page stood still: an answer that came meanwhile gets a second to be read (`limit()`).
- **The same version.** The engine is of the same version as the app, so the app asks for whatever it needs and does not look at what the
  engine can do. `GetMeta` says how long the timetable goes and how the live data is.
- **Errors.** Every call returns the engine's answer (a message of `apps/web/src/gen/`) or throws a `KanteError` whose
  `reason` is `off`, `down` or `refused`, with the gRPC `code`. Only the statuses that say no to the request
  (INVALID_ARGUMENT, NOT_FOUND, FAILED_PRECONDITION and the like: no route, unknown station, no further page) are
  `refused`; only a refusal
  is taken as "none" (no journey, no departures, no earlier or later page). `KANTE.failure(e)` reads it.
  The one exception: `Plan` for a day the engine's timetable does not have is OUT_OF_RANGE, and the trip's sheet says
  so ("The timetable for Thu 17 Dec isn't available yet — it covers trips until Sat 12 Dec.", by the meta's
  `validFrom` / `validTo`) instead of "No public transport connection found".

## The journey model: `apps/web/src/engine-journey.ts` (`KanteJourney`)

A `Journey` (its type is in `apps/web/src/engine-journey.ts`) is the engine's journey from `Plan`, with the fields
the app adds:

| Field | What it is |
| --- | --- |
| everything of the API's `Journey` (`engine/proto`) | `id`, `dep`, `arr`, `transfers`, `walkM`, `legs`, `alerts` as the engine sent them |
| `parts` | the legs as the trip is shown: `JourneyRide`s and the engine's own walk legs (`Walk`); a change at the very same boarding point has no walk |
| `t0`, `t1` | when it starts and arrives as timetabled, ms |

A `JourneyRide` is one of the engine's ride legs, or several when you stay seated while the vehicle goes on as
another trip:

| Field | What it is |
| --- | --- |
| `legs` | the engine's ride legs (`tripId`, `serviceDate`, `line`, `bearing`, …) |
| `stops`, `from`, `to` | the engine's stop calls (`StopCall`: boarding point `quay`, `arr`/`dep` expected and `aimedArr`/`aimedDep` timetabled, `plannedLabel`) at every stop it stops at; one call at the stop where the trip changes |
| `seqIdx` | for each leg, its call's `seq` → the stop's place in `stops` |
| `line`, `headsign` | the first leg's line as the badges read it (`ShownLine`: category and number), and where it goes |
| `live` | for each leg, its trip as it came last (as `GetTrip` answers it) and when that was |

The journey sheet, the map, the pill, tracking, the AR camera, the SBB link and the fare all read these directly:
`stopName()`, `stopUic()`, `liveMs()`, `lateMin()`, `hasForecast()` and `platformOf()` (`apps/web/src/app/journey-steps.ts`,
`live-vehicles.ts`) are thin readers of a `StopCall`. Boarding points are always the engine's
(`KanteJourney.at()`); the app no longer guesses an edge from a platform name and the direction of travel.

`KanteJourney.plans()` asks the engine and answers `JourneyOptions`: the journeys by departure, walking all the way
when the engine offers it, the one to show first, and the engine's pages for "Earlier" and "Later"
(`KanteJourney.more()`). It answers `null` when the engine finds no route and throws when the engine is off or down.

**Which journeys are shown, in what order and which one first, the engine decides** (`engine/rust/crates/answer/src/choose.rs`), so that
it is the same in every app. A request with `choose` says what the traveller wants (less time outside, a journey to find again, the call
they are at on board); the answer's `choice` has the list by id, the best and the wanted one, and its `journeys` are only the new ones to
show. For "Earlier" and "Later" the app sends the last `choice` back as it came, and the new one is of both pages together. An app keeps
the journeys it has by id and shows them as the choice says, without a rule of its own. The website, the
iPhone app and the native Android app do so.

## Flexible times and route preferences

In **When**, turn on **Time range** to reveal the second time. The date belongs to the start. An earlier
end time means the next day, in Swiss local time. Both ends are included. Departure windows constrain when
you leave the starting point and arrival windows constrain when you reach the destination, including walks.

**Options** lets you combine less walking, flatter routes, fewer changes and less time outside. These choices
last for one trip. Change defaults in walking settings on web and iPhone, or select **Use as defaults** in
Android travel options. Accessibility, transport modes, walking pace and transfer margins still apply.

The engine searches the interval before the usual six-journey page cut. It can make a second search with
closer stops, more transfer time or fewer changes, then merges the rides. Within a window the baseline is
door-to-door duration. With no priorities the fastest wins. With priorities the engine averages their costs
in seconds, counting walking time, climb weighted by the average grade of each walk, four minutes per
change and exposure adjusted for shelter. It adds twice this average to the baseline and accounts for missed
connections when exposure matters. The recommendation can take up to ten extra minutes. This is a preference
among the routes found. The router can still discard slower ways before the comparison.

A window returns up to twelve public transport options, with the recommendation first and room for the
fastest and the strongest alternatives for each selected priority. A direct walk is separate. There are no
earlier or later pages outside the window. A single time keeps ordinary paging.

In the API, set `Choose.window_s` to the interval length, up to 25 hours to cover the autumn clock change.
`PlanRequest.time` is the start for departures and the end for `arrive_by`. Set `less_walking`, `flatter`,
`fewer_changes` and `less_outside` independently. The apps check `Choice.ranked` before accepting a range
or the new preferences, since older engines ignore unknown fields. With `strict_walk`, the maximum walk
applies to each individual walk, including transfers and the direct walk. The engine skips its longer-walk
fallback in that case.

## What the engine looks for

- **Changes.** A change takes the walk between the two platforms or stop edges, on the engine's walking network at
  the traveller's pace, and the *Extra change time* of Settings on top (0 unless the traveller sets it; at least a
  minute for a traveller who walks slower than Normal, step-free or in a wheelchair: their walks take longer than
  planned more often, and with none the engine offered changes with "0 s to spare"). The timetable's own minimum change times are not used for this; the sheet says how much time a change leaves.
- **As many rides as it takes.** A journey may have up to fifteen rides: from a village to a mountain valley, two
  town buses, three trains and three valley buses are no exception. For legacy requests with no priorities or strict walk limit, the one shown first is
  the one that arrives first, where one change less is worth three minutes (`quickest()` in `choose.rs`).
  For a search that arrives by a time it is the latest that still arrives in time, below the earlier ones: a new
  list scrolls it into sight, the sheet raised to full height where it is further down than the sheet shows
  (`showChosen()` in `apps/web/src/app/sheet-content.ts`).
- **How far ahead.** The journeys leaving in the next four hours; where that gives fewer than three, in the next
  sixteen; where nothing leaves in sixteen hours (a bus that does not run on Sundays), the first ones after that,
  as far as the day after next.
- **Legacy requests without `strict_walk`** can exceed the maximum for the walk to the first stop and from the last. A longer walk is
  offered where it is far better: the stops up to twice as far (an hour and a half at most) are searched too, and a
  journey that walks to or from one is listed beside the others where it gets there half an hour sooner than
  those within the maximum, or lets you leave that much later. The list tints its walk, and the walk says "Longer
  than your maximum walk". The journeys within the maximum are all still listed. Not for step-free or wheelchair
  routing, and not for a search that arrives by a time (nor its earlier and later pages).
- **Fallback without `strict_walk`.** Where even that leaves nothing — no stop, or only stops nothing calls
  at these days — the engine takes the stops within twice the maximum walk as if within it, then those within an
  hour, before it answers that there is no journey.

`engine/tools/compare/compare.py fastest` checks all this on random trips against SBB's planner
([how](../engine/tools/compare/README.md#does-it-find-the-fastest-journey)).

## Via a station or a place: `setVia()` (`apps/web/src/app/trip-ends.ts`)

As the SBB app's "Via": with a destination chosen, **+ Via** under the fields (beside the time) opens a row between
start and destination, with its own pin. Typing there lists the engine's stations only (no places, categories or
recent searches); a tap or Enter takes one, and the trip is planned again through it (`PlanRequest.via`). Any via is
taken, even at an end of the journey: the engine decides whether it is too close (below). Below, in the place of "+ Via", a chip with the **least stay** there ("No stay", 5 min … 3 h:
the phone's own picker) plans again as it changes. "No stay" lets the journey stay seated through the station; a stay
makes it get off there and board again at least that much later. The row's ✕ takes the via away (`dropVia()`) and plans without
it; Close ends it with the trip, while ⇅, another destination and another time keep it. The start and the time picked
(`journey.query`) go the same way: another destination keeps them, also one picked from a place's card or a category, which
end the trip on show but not its plan (`endJourney(true)`); after Close the next trip leaves now. Leaving the field with no
station picked closes the row again.

**Up to three vias** (`MAX_VIAS`): "+ Via" stays and adds one more, after those there are, as "Via here" does. With
several, each has a row of its own (`viaRowOf()`): its name over its stay (a tap sets it), an arrow to change places
with the one above (the first: below), and ✕. The rows step aside while you search. ⇅ turns their order round too. Adding one when GPS has you
past another takes that one off, and says so. `journey.via` is the first via and
has the others behind it (`JourneyVia.next`; `viasOf()`, `chainVias()` in `apps/web/src/shared-journey.ts`), so whatever passes
the via on passes all: the history, a saved journey, a link, a plan from on board. The stays together are 12 h at most. `placeVias()` in `apps/web/src/app/journey-steps.ts` finds each in the
journey, in order, and marks its steps with its count from the last (the ones you have been to go from the front).
A short link's record holds one via only, so a trip with several is always shared with its `#r=` link (five fields per
via), which a version of the app from before them refuses rather than leaving one out.

Where the trip gets on or off at the via anyway, that stop's own row says so under its name: "Via", or "Via · Stay
30 min" (`viaHost()` in `apps/web/src/app/via-host.ts`), and there is no second row and no pin on the map beside the stop's mark.
It is the via's stop by its id, else by its name: "Zürich HB" and the trams at "Zürich, Bahnhofquai/HB" are one station
(`sameStation()`: under 300 m apart, and the same name but for the words for "station"). A start or a destination that is
the via says it on its row too. A via reached on foot has a row of its own, with the stay ("Via · stay at least
30 min"), between the walk there and the walk on, which leaves after the stay, as the engine has it (`JourneyWalk.waitS`).
Passed seated, it is said under the ride ("Via Olten 10:02"), or by its stop while the ride's stops are open, or where
the vehicle goes on as another line there (`viaStep()` in `apps/web/src/app/journey-steps.ts`). The map shows a smaller pin for
both. The title of a saved journey names a station once (`placeNames()`). Walking all the way is not offered
(it goes through no station), and such journeys have no other ways or other change stops (below). Shared links, saved journeys and a reload keep the via (`SharedJourney.via`,
`viaStayS`; a `#r=` link has five fields more; a saved journey is another one through another via or with another
stay), and a recent trip or place, or an app-icon shortcut, goes without one. Ski and bike add-ons' rows to a lift's
top plan through it too. A version of the app from before
the via (a phone's cached copy) refuses a `#r=` link with them; the short `#s=` link opens there without the via.

Every plan asks for all of the via's stay; the app never shortens it, nor drops the via on its own. Once GPS has you
done with it (`viaDone()` in `apps/web/src/app/tracking.ts`, by `viaNow()` in `apps/web/src/app/journey-steps.ts`: past it, or there
and its stay over, or well on the way on from it; the timetable alone, without a fix on the trip, is no sign of it),
"Replan" and "Update route" (a journey from on board while you follow one) ask "Have you been to …?". Yes drops it
as its ✕ does (`dropVia()` in `apps/web/src/app/trip-ends.ts`: from the trip, the request Earlier and Later ask with, a link's
journey and every history entry at once, before planning again); No, or no answer, keeps it, all of its stay. The
live line counts down what is left of the stay, for display only. A saved journey from "Your location" keeps its
start when the via is the first station boarded or on the way to it. At a change at the via, the stay is not time to
spare: "to spare", tight and missed count the wait less the stay. A stop at the via that the live data has the
vehicle skip no longer counts as going through it: the sheet says "No longer goes through …".

The engine decides when a via is too close: a via station that is an end's station, or a via place under 10 m of an
end. That request is asked again without it (`ask()` in `apps/web/src/engine-journey.ts`), its journeys marked
(`Journey.viaLeftOut`: no via in their timeline), and the app says so; the via stays, and every other request
(Earlier, Later, the next plan) asks through it again. With several vias none is left out:
nothing is planned, and the app says which rule it is (`viaRefusal()`): one is too close to an end, or two places in a
row are within walking distance of each other, which the engine wants as one via with a stay for both. Such a plan may
take 30 s, twice as long as another, before it counts as too slow (`KANTE.plan()`).

The via is any place: its row searches as the
destination's does (stations, stops, addresses, places), and its pin can be dragged or tapped onto the map, or "Via
here" picked on a long press, as the ends' can (`apps/web/src/app/pins.ts`). The plan asks with `Via.place` (a station by its
id too). The engine
walks to the place (`WALK_KIND_TO_VIA`, from the ride before or the start) and on from it (`WALK_KIND_FROM_VIA`, to
the next ride or the destination), the stay between them. `buildSteps()` makes each a walk step of its own (`via:
'to' | 'from'`; no change between the rides around it): the sheet shows "Walk to" the place, its via row with the
stay, then the walk on; the map draws both walks and the via pin at the place. `viaStep()` and the rest find such a
via by those walks, not by a station: on the way it is past once the walk on from it leaves, its stay counted from
the end of the walk to it. Late there by the live times, the walk on leaves the whole stay later (to a ride: not before
the engine has it leave), and a ride it can then no longer catch is said as a missed change is (`viaSpareOf()`).  The list's rows and the journey's header mark where it stops at the via with a yellow
ring (`chainVia()` in `apps/web/src/app/sheet-content.ts`). A `#r=` link keeps the place's name and position (its id field
empty); the links and saved journeys through a station from before still open as they were.

**While you are on a vehicle** a via added, changed (its stay too) or removed plans on from that vehicle, not from the
middle of its line (`replanVia()` in `apps/web/src/app/pill.ts`, through `KanteJourney.onboard()` as in "Another vehicle than
planned" below). `aboardNow()` in `apps/web/src/app/tracking.ts` tells which one: by GPS past the platform you boarded at and not
yet where you get off, or, following without GPS good enough to tell (a tunnel), by the live times. Following but between
vehicles, it plans from where you are (without GPS: from the stop you got off at last by the live times). Either way it leaves now, whatever start and time were picked, unless the trip has
not begun yet. With no answer or no way on, the journey stays as it was, with the via it had.

**Without GPS on the way** the live times say where you are, but never against what is known. You are on no ride that is
cancelled or leaves out your stop, nor on one after it, unless GPS had shown you on it (`mayRide()` in
`apps/web/src/app/tracking.ts`). The last position of 150 m or better on this trip is kept (`tracking.sure`, in memory only,
cleared by a new plan). Where it had you off the way or left behind (`strayed()`), you are only on a ride that leaves
after it by its live time, and whose stop you can have walked to by then, straight, at the pace set and with a minute's
room, or on one after it; positions coarser than 150 m do not change that. On no vehicle, "Replan" and a changed via
both start where you got off last (the stop before, if that one is left out), else at that last position
(`startAgain()`). "Replan" waits a few seconds for a new position first, as a locked phone sends none, but not on board.
Known limit: on board, but beside the drawn line (a diversion) and then in a tunnel looks like having got off early.

Under way the fields are hidden: "Add a via stop" ("Change the via stop", for its stay too) behind the ⋯ button shows them
(`openVia()` in `apps/web/src/app/trip-ends.ts`) until it is planned or you tap elsewhere, and the trip is still followed after.
There is one via at a time there: another takes its place. A trip planned with several is followed with all of them, but
they are changed only before you set off (the ⋯ button and "Via here" are not offered). Replan asks "Have you been to …?"
of each GPS has you done with or at, from the first (`askViasDone()`), and plans on through the rest. A reload finds such a journey again from the stop passed last. While
the vehicle stands at a stop, the way on starts at its next stop, not there.

Changing several vias under way, as the iPhone app does (`TripViasSheet`), is not built. It needs a list of its own in the trip's sheet
(the rows of `showVias()` belong to the search fields, which are hidden there) with add, move, stay and remove; only the vias still
ahead in it, those behind leaving the trip once there is a new way; "Have you been to …?" for one you stand at, as with Replan; what is
left of a stay already begun; and all vias back when there is no way on (`replanVia()` brings back one state, whatever it holds).

Known limits: Replan → Yes while following a vehicle picked under "Already on board?" can end following; and removing
a via with ✕ (or Yes) can extend another saved journey's stored arrival by the old stay.

## Other ways and other change stops: `engine/rust/crates/answer/src/plan.rs`, `apps/web/src/app/sheet-content.ts`

A journey often has leeway that a single plan hides. From the Central to the Polyterrasse the Polybahn, tram 6, tram 10
and the walk all get you there within a few minutes of each other; the 70 and the 7 share the stretch from
Butzenstrasse to Renggerstrasse, so the change between them works at any of its stops. The engine finds both for
every journey it returns, keeping the rest of the journey as it is:

- **Other ways of a ride** (`otherWays` on a ride leg): whatever else gets you from where you are before the ride
  (the origin, or where the ride before left you) to where the journey goes on: the next ride's boarding point in
  time for it, or for the last ride the destination no more than 4 minutes after the journey arrives. That is
  another line, a later vehicle of the same line, staying on the ride before and walking from a later stop, or
  walking. A boarding point within 5 minutes' walk counts (the Polybahn's station beside the Central). Each with
  its departure and when it gets you there; a few departures per line, five lines at most.
- **Change stops** (`changeStops` on the ride before a change): every stop where both rides call with time to
  change there, judged as the router judges a change (the walk between the two boarding points, 2 minutes at
  most unless the planned one is longer, and the *Extra change time*), with the time to spare at each.
- **The best change stop.** The router changes at the first stop of the second ride where it can be caught,
  whatever the walk there and the time it leaves. Of the change stops, the journey takes the one that leaves 2
  minutes to spare, then the one with the least walk (the same boarding point first), then the one with the most
  time to spare (`prefer_change_stops`): with the 11:20 bus the 70 and the 7 change at Morgental (one boarding point,
  5 minutes to spare), not at Butzenstrasse (a minute's walk between the two); with the 11:10 bus at Renggerstrasse
  (a minute to spare), not at Morgental (the tram leaves as the bus gets there). The rides and the arrival stay the
  same.
- **One card per journey.** A journey that is only another way of one beside it (the same rides up to the last
  part, and that part among the other journey's other ways, arriving later) is left out of the list: "70 → 7 →
  walk" is inside "70 → 7 → Polybahn", not a card of its own.

The sheet shows this a step at a time. The list of journeys has nothing new. Under a ride, one quiet line says what
else would do ("Or [6] [10] · walk"); a tap lists them with when each leaves, where you get on and off, and when it
gets you there or how much time it leaves for the next ride. A change whose two rides share a stretch is drawn as a
ladder (`ladderBlock()` in `apps/web/src/app/sheet-content.ts`): the first ride's line runs on into it, the second's runs beside it
over the stops they share, and a capsule across the two marks each stop where the change works (outlined in the
brand colour: the planned one). The capsule is solid where you stay at one boarding point (Morgental) and dotted,
as the timeline draws a walk, where you walk between the two (Butzenstrasse), with the minutes of that walk first
in the line under the stop, then when the second ride leaves there (and from where, when its stop has another name)
and the time to spare. The times on the left are the first ride's all the way down, as in the ride above, so they
run in order. A stop where the change does not work has no capsule and is as quiet as one only the second ride
makes ("7 leaves first"; "7 only", with no time of its own on the left). A change at one boarding point is a ladder too, of that one stop: the 7 and the 6 side by side at the
Central, the 7 going on to Stettbach. A tight or missed planned change keeps its own warning ("1 min 6 s to spare")
under its stop, in place of the time to spare. The second line then curves into the column, and its ride goes on
with where to stand and its own stops. A ladder where the change works at more than two stops shows the planned one
and "Also at …"; a tap shows them all. The stops in between stay folded as before. They are information: the
journey you follow stays the one planned.

## What a journey says: `apps/web/src/app/journey-notes.ts`

Besides its times, the engine says things about a journey: its `alerts`, what is on each walk, how you board, how
often a ride runs. `journey-notes.ts` turns them into plain English, with no page and no settings of its own
(`apps/web/tests/test_engine_journeys.mts` checks it against made-up engine answers). Each fact is said once, where it
matters, as one quiet line or one tag, and nothing is said when there is nothing to say.

| The engine sends | Where it is said |
| --- | --- |
| a ride leg's `cancelled` | the row: "Cancelled" in place of the countdown, the row faded, without platform and delay; the ride: "Cancelled" at its top |
| a stop call's `skipped`, where one gets on or off | the row: "No longer stops at Thun", and no "Leave in …": nobody is to set out on a trip that cannot be made (nor on one with a missed change); the ride: the same |
| the time between two rides, less the walk | the row: the change chip turns "Tight · 1 change · 2 min" or "Missed · 1 change" (the flag first: a narrow row keeps it and drops the rest) (the same thresholds as the sheet's spare line: under 2 min, or under the *Extra change time*; under 0, where it is worse than planned, see below) |
| `alerts`, `severity` warning or severe | the row: the most serious one on a line of its own, truncated. Not one the row says otherwise (cancelled, tight, missed, a long walk), not one about the walk from the start or to the destination (the destination's door would be on every row), not the first ride's changed platform (the row's platform is marked) |
| the same, not about a walk and not said in place | the sheet: a notice at the top |
| an alert about a walk leg | that walk (or a ladder's planned change), as a quiet line (the step-free way not known at a place, a walking time that is a guess) |
| a walk's `stairsUp`, `stairsDown`, `escalators`, `lifts`, `stepFree` | the walk's line: "130 m · 30 steps up, 42 steps down", "lift"; a **Step-free** tag where every part of it is the engine's, none a guess, and it has an escalator or lift or step-free ways were asked for |
| a part of the walk not on the map, step-free ways asked for | "Step-free access not checked: part of this walk is not mapped" (when the engine has not said so itself) |
| a change walk's `officialMinS` | "Shorter than the official 6 min change time here" where the time between the rides is less; plain under a tight change's own warning |
| the first ride later than the plan (`slackS`) | "Leave by 14:02 to be there 3 min early", where it is a minute or more |
| a quay's `access`, step-free ways asked for | the stand card: "Step-free boarding", "Boarding with staff help", "Boarding help must be booked ahead", "Not wheelchair accessible" |
| a ride leg's `headwayS` | under the ride: "Runs about every 15 min; times are approximate" |
| a leg that goes on as another line or headsign (`stayOnBoard`) | the ride, a line at a time: at the stop where it changes, a row headed "Stay on board" in large type ("at Zürich, Bahnhofplatz/HB" under it) with a down arrow on the rail, ringed in the new line's colour, which fades there into the new line's colour; under it that line's card ("[6] → Zürich, Zoo", no Follow of its own: the first card's follows the vehicle on) and its own folded stops ("5 stops · 7 min"). Where a ladder draws that stop, under the ride: "Stay on board, it goes on as [6] → Zürich, Zoo" |
| a train with multiple destinations separated by a vertical bar that continues as one of them at the same station | The boarding instruction names the section and split station even with coach details closed. Live guidance names the section, and the stay-on-board row identifies the split. |
| a stop call's `onRequest` | "On request" beside the stop in the ride's unfolded stops |

**Tight or missed.** The engine offers a change by its own walk; ours (a station model's) may take some seconds longer. A change with too little time by ours is
therefore "Tight connection" while it still fits the engine's, and missed as soon as one of these holds:

1. The time between the two rides as they now run, less a via's stay, is at least a minute shorter than the engine's walk, or there is none at all. Some seconds of
   delay are no reason; both as late is as planned, and so is a delay the change was offered with.
2. One of the platforms is not the planned one (another sector of the same one is no change).
3. The walk is one from where the traveller is, off its way, or they are late at a via, or by now on the way to it.
4. The engine has no walk for it: our own counts.

This rule is the engine's (`at_change()` in `said.rs`), which also leaves out a trip with a missed change while there is another. An app reads it: `isAsPlanned()` in
`apps/web/src/app/journey-notes.ts` asks what is said of the change. Only the third is the app's, since only the phone knows it (`spareOf()` in `journey-steps.ts`): so much
later than said, the engine's own walk has to fit still; the iPhone app: `JourneyTimeline.spare(at:)`. The row, the step, the sheet, Now, the other journeys offered, and the trip under way with its "Not enough time to
change" and "Replan" all ask there (`apps/web/tests/test_planned_change.mts`). The walk on from a via keeps its own rule: too late for its ride, it is missed.

**The engine says it.** With each journey it sends `said` (`JourneySaid` in the schema, worked out by `engine/rust/crates/answer/src/said.rs`; feature "said"): when to
leave and arrive as shown, and for each ride whether it is cancelled, leaves out your stop, is late or leaves from another platform, and for each change how
tight it is. By the rules here; `engine/rust/crates/answer/tests/example_trips.rs` compares it with what the [example trips](../shared/example-trips/README.md) must show. Facts and times only: the words are the apps'. The website (`apps/web/src/said.ts`), the iPhone app (`Journey/Model/JourneySaid.swift`) and Android (`journeys/JourneySaid.kt`) read it ([what they still work out](shared-logic.md)). Two things stay with whoever reads it:

- Its times are by the engine's own walks. An app that measures a walk anew has `beThere` and `freeAt` to add it to, and for each change how long a walk may be before
  it is tight (`tightOverS`) and too long (`missedOverS`; not set where the change stands as planned).
- What only the phone knows comes on top: that one is on board (then a cancelled ride or a left-out stop to get on is no news), a walk from where one is (rule 3: a
  change is missed when the walk gets there after the ride leaves), and the *Extra change time*.

**A trip that is open** is brought up to date with one question, `Refresh` (feature "refresh"): the app sends the rides and walks as they came with the journey (which
trips, from which stop to which, the times, no place and nothing the phone has measured) and its `said` (none yet for one the app has put together itself, `fill()` in `said.rs`: then no stay is known), and gets every trip once, as `GetTrip` answers it, and a new
`said` for each journey. The walk at the start moves with its ride since the journey was planned, never later for a cancelled one; what follows a ride moves with its arrival.
`hold()` in `said.rs` shows what is sent, and with it goes what the app knows last (`last…`, `said`): that stands for a ride that is over, a trip nobody knows any more, and one with
only the timetable left for these stops where a delay was known. Such a trip is not in the answer, and the others get their news all the same. When an answer has nothing of a
ride whose arrival has passed, the ride is over (`last_at` is then the time of that answer). Without a connection
the last `said` stands, and "Leave in" runs on, as it is `leave` less the phone's clock.

**Cancelled journeys** are listed, marked, rather than hidden: a traveller who knows the 08:12 is cancelled should
see why it is not there to take. They are never the journey shown first (where every ride is cancelled, walking is, when the engine offers it),
and they never make another journey look needless (`quickest()` and `beats()` in `choose.rs`); a journey
with a missed change is dropped while a sound one is left. A ride the trip's live data calls cancelled is marked
the same way, on the shown journey's row and in its sheet. In practice the engine plans around a cancelled trip (it skips every stop of it), so plans have
none; the handling waits for one that is cancelled after it was planned.

**Which walk times a row.** A walk redrawn by a station's 3D model takes the model's time, which may differ a lot
from the engine's (step-free and slow: a 5 min walk can be a 10 min way to a lift). Every row of the list is timed
as its journey opened is, so the two never disagree on when to leave, how long the walks are, the time to spare at
a change or when you arrive: the row of the journey on show by the sheet's own steps, every other row by steps of
its own whose walks through a station model are routed the same way in the background (`rowSteps()` in
`apps/web/src/app/routing.ts`; the row changes a few frames after the list is drawn, as the sheet does). The same walk asked
for again has the same answer (`stationWalk()` keeps it for the trip), and a journey opened from its row starts
with the row's times (`rowTimesInto()`). A station model's walk has no step counts, so a walk drawn by one shows none.

**Where a station model's walk begins and ends.** Where the trains stand, as in the iPhone app: `s3End()` in
`apps/web/src/app/station-walk.ts` passes the quay's own point along (`spot`), which is the middle of its sectors where those are known,
and `resolve()` in `apps/web/src/station-route.ts` starts or ends the way there if the platform is within 9 m. Where the timetable has only
the station's own position for a platform (`QuayPrecision.EDGE_AT_STATION`), that is no place on it: then the platform counts as
a whole, and the way is the one between the two platforms' nearest points. Asked that way for all, as before, walks were too
short. Measured over 498 planned changes of 28 December 2026 between 164 pairs of platforms: the walks are now longer by 25 s in the
middle (at most 2:06 min) in Zürich HB, 85 s (3:15) in Bern and 103 s (4:51) in Basel SBB, and 7 s in the middle from the engine's own
time instead of 43 s. Of the 57 changes the engine leaves less than two minutes to spare, 18 showed it before and 51 do now; one
the engine makes with not a second to spare (Zürich HB 41/42 to 14) is 11 s short, which is said as tight, not missed (see "What a journey says"). Which coach is best
is still asked for the platform as a whole, and the nearest door is looked for where the walk comes to the platform (`arrivalAt` in
`apps/web/src/station-view.ts`), not where the train's middle is.

**How the list is kept up to date.** It is built again every 5 s and with each live update, but only the rows that
came out differently are replaced (`updateItems()` in `apps/web/src/app/sheet-content.ts`). They are compared with what each was
built from, not with the page, whose words may be translated by then. A replaced row passes the focus on to the
new one, and while a finger is down on the list nothing is replaced until the tap is through.

**What is not said.** "On request" stops: the Swiss timetable the engine reads marks none, so it shows only once a
feed does. "Leave by … early": the engine plans the walk to the first stop to arrive about 30 s before the ride,
and the walk follows the ride's live departure (below), so it hardly ever shows; never for a cancelled ride (its walk
keeps its plan, and there is nothing to be early for) nor for a walk rerouted from where you are.

## Live data: `apps/web/src/app/live-engine.ts`

While a journey is on (from 30 minutes before to 30 minutes after) and a ride is still to come, the engine is asked
for all of it with one question (`Refresh`, see "The engine says it") every 30 s, when the tab comes back and when one has taken another train. A ride whose arrival has passed is still
to come until an answer from two minutes after it says so: with the phone locked or offline meanwhile, it may have
become late (`livePoll()` in `apps/web/src/app/live-engine.ts`). `KanteJourney.applyTrip()`
writes the answer into the ride's stop calls (times, delays, boarding point); `KanteJourney.requay()` then moves the
boarding points and the walks to them when the platform has changed. The trip's `position` places the vehicle on the
map (`tracking.ts`), its `liveInfo` says how sure that is, and a cancelled trip offers "Replan". So does a ride that
leaves out your stop (`skipped`), the one to get on or the one to get off: "S1 no longer stops at Thun"
(`rideTrouble()` in `apps/web/src/app/ride-trouble.ts`, for the header, the ride's card, the stop alarms, the notification and the
spoken news alike). Both count by what was heard last, however long ago: without a signal a cancelled ride stays cancelled
until a newer answer says otherwise, also one that was cancelled when it was planned. The stop to get on is of no matter once GPS has shown you on board, past its platform; without GPS the warning stays. A change the live
times make impossible says "Not enough time to change" with "Replan", also when the next ride has already left
while you are still on the one before. A walk you leave for another way to the same place is rerouted from where you
are, and the times after it follow the new walk ([how](walking-routes.md#leaving-the-walks-way)); the rides are not
planned again. "Replan" on a vehicle plans on from it (`aboardNow()`, as with a via changed on board, above), else, or
when it is cancelled, from where you are. With no answer (no signal, the engine down) or no journeys it leaves the
journey as it was, followed as before, and says so (`keepShown()` in `pill.ts`).

A trip that starts on foot leaves as its first ride does: the walk to it moves, its own time kept, by as much as
the ride's departure has moved since the engine planned it (its departure then, not the timetable's: a ride already
late then was planned for), so the header, the list's row, the leave reminder and where the trip without GPS puts
you count from the late departure, as for a trip that starts with the ride. Later only for a ride that runs (a
cancelled one gains you no time); earlier for one that leaves early, so that the walk never gets there after it
(`applyLiveTimes()` in `apps/web/src/app/journey-steps.ts`). A ride known to be late keeps its delay when only
the timetable is left. A walk rerouted from where you are keeps its own time. The trip stays on (live times asked, GPS followed) from 30 minutes
before the earlier of its start as planned and as it now stands, so a big delay does not switch the live times off
until then (`tripLive()` in `apps/web/src/app/tracking.ts`).

When the live times stop coming (no connection in a tunnel, or the engine not answering), the header of a trip you
follow, or of a ride under way, says since when its times are: "No connection · last live update 09:28" as soon as
the phone is offline, or "Last live update 09:28" once the newest answer is over 75 s old (two missed). The trip's
notification on the lock screen (Android) says the same after its line. Back online, the trips are asked again at
once (`liveStale()`), and so is the engine's feature list when the page started offline and has not got it yet (the
vehicles, the live stream and the "on another vehicle" check wait for it, so they are drawn as it arrives, not 30 s
later: `apps/web/tests/test_app_journey.mts`).

A journey's live times never go back: the engine drops live times that cannot be true (a vehicle logged onto the
wrong run, a frozen clock) and keeps every trip's times running forward
([what it leaves out](../engine/docs/LIVE-API.md#what-is-not-taken-from-the-feeds)), and offers no
journey whose times would go back all the same (`runs_forward()` in `engine/rust/crates/answer/src/plan.rs`).

`apps/web/src/live.ts` (`KANTE_LIVE`) holds the pure helpers this uses, and that the live vehicles on the map
(`live-vehicles.ts`, `StreamVehicles` or `Vehicles`) use: positions moved on in time, km along the drawn ride,
the honest wording of how a position was worked out, and the bounding boxes. Where each vehicle on the map is drawn,
frame by frame, is `apps/web/src/live.ts` (its body as rigid carriages, kept behind the one in front without ever going
back); buses are laid onto the roads the base map draws (`apps/web/src/live-lines.ts`, from the base map's own tiles read by
`apps/web/src/live-lines.ts`, in a worker: `apps/web/src/app/lines-worker.ts`); vehicles on rails keep the engine's way, which runs on
the drawn rails already, and are drawn dashed in a tunnel by the drawn track they are matched to. On the tilted map
they stand on the land in 3D, and under it in a tunnel ([map-terrain.md](map-terrain.md#the-live-vehicles-in-3d-appswebsrcappvehicle-3dts)).
At most 24 of those tiles (zoom 14) are held, the nearest the map's middle first (`lineTiles()`): when more are needed,
the ones out of view go and those in view stay, so a vehicle does not lose its road as the map moves. Once a journey's route
is chosen, the vehicles of its rides show at any zoom, whether Settings has live vehicles on or not.

### Waiting for a ride that is late

A ride whose time has passed is not "Missed" at once: trains and buses run late before the live data says so
(`missedRide()` and `rideGone()` in `apps/web/src/app/tracking.ts`, `MISSED_MS`):

- **Measured gone**: the trip's `liveInfo` has a departure measured at your stop, or anything measured at a stop after
  it. Then 90 s after it left: "Missed S1? It left at 12:04", with Replan.
- **Not measured, and you are at its stop** (within 50 m of the end of the walk to it, or along its platform, see
  below): never
  "Missed". The live line says "At Platform 7 · S1 due 12:04 · no departure reported yet", with no "Replan": you are
  waiting for it, and see it come or go.
- **Not measured, on your way there**: 3 min after the time it was due when the engine has a live forecast for it,
  8 min when it has only the timetable, and its vehicle (placed by its times) more than 400 m on: "Missed S1? It was
  due at 12:04", with Replan. Till then the line says it was due, not that it left.

You may stand anywhere along the platform, so the start of a ride's line counts as its stop (`platformKm()` and
`movedOff()` in `apps/web/src/app/journey-steps.ts`): the first 300 m for a train, 100 m for anything else, at most half way to
the next stop. There you are neither "Off the route" nor on board, for the live line, the stop alarms' skipped stop, a
via behind you and AR alike. You are on board further on, or, still beside the platform, once the fixes since a minute
before its time went 6 m/s along the line for 8 s, not in one jump of GPS (`noteRolling()` in `apps/web/src/app/tracking.ts`). Under a roof a
position drifts as fast, so only fixes good to 30 m count, to 60 m when the phone measures 6 m/s too, and none while it
measures under 3 m/s.
A journey planned from on board has you on it from the start.

Whoever gets off a long train further along the platform than its line ends is on the way too (`onArrivalPlatform()` in
`apps/web/src/app/arrival-platform.ts`): up to 200 m straight on from the line's end, beside it as far as a position may be off a walk
(45 m with good GPS), for five minutes or until you have gone down your walk. The engine is asked for the way from where you
stand; until it answers, or without an answer, the metres along the platform are added to the walk (`aside`). Where the next train
leaves from the same platform (the walk stays on it, without stairs, and 50 m of it are left at most) you are at it already: "At …", and nothing is asked. Trains only. The
platform's own length is not known: the known edges are single points.

A change the next ride can no longer make says "left" only when its departure was measured, else "was due"
(`apps/web/src/app/live-line.ts`). Tested by `apps/web/tests/test_walk_nav.mts` (15).

### The vehicle you are riding

The vehicles on the map, the follow camera and the journey's fallback marker are placed from the live times alone.
Your GPS position never moves them: it shows where you are (the blue dot) and tells tracking which part of the journey
you are on, but it is not used to pull your vehicle to you, so following a ride and riding it draw the same vehicle.

## Your position on coarse GPS: `apps/web/src/gps-filter.ts`, `apps/web/src/app/tracking.ts`

Where you are (the blue dot, `userLngLat` in `location.ts`) is the fixes steadied by `apps/web/src/gps-filter.ts`
(`apps/web/tests/test_walk_nav.mts`). A fix 20 m accurate or better is taken as it is, as before. A coarser one (a street
canyon, inside a train, a fix from the mobile network) is blended with where you were: the coarser it is next to how
sure that still is, the less it moves you. How sure that is fades with the time since and twice as fast as you go, so
on a train coarse fixes keep up; nothing is carried on by a speed, so a turn or a stop is never overshot. The result is
never surer than 60 % of the fix's accuracy unless a precise fix came shortly before. A coarse fix further off than
three times both accuracies (plus 30 m) is left out unless others agree with it: one 2 s later, both 150 m accurate
or better, or two more of any accuracy. After 30 s without a fix the next one is where you are, and how fast you went
no longer counts. The halo stays around the fix itself, as accurate as it says. Telling which vehicle you are on, the
walking pace and the 3D station view get every fix as it comes, left out or not: one `Fix` (`apps/web/src/gps-filter.ts`) handed
to each subscriber of `onFix()`, with whether it was taken (the GPS course ignores those left out), and the last two and a half minutes of them in
`recentFixList()`. Which way and how fast the fixes say you go is worked out in one place each (`courseOf()` in
`apps/web/src/compass.ts`, `speedOf()` in `apps/web/src/gps-filter.ts`), every caller with its own need of how fresh and how sure. GPS counts as on (`gpsOn()`) by the accuracy the phone gives (under 400 m), not the steadied one.

What must not go by a position steadied between fixes goes by the fix behind it (`takenFix()`): how coarse GPS is,
"Off the route" and arriving for good (the fix itself within 20 to 40 m of the destination, by its own accuracy).

Following the trip (`trackOnce()`), on GPS coarser than 50 m:

- **Where on the trip**: the metres off a line count less in the snap within reach (`offWeight()`: 30 / accuracy,
  0.3 to 1), so keeping on along the trip decides more than which line a coarse fix is nearest. A jump elsewhere on the
  trip needs the fix half its accuracy (25 m at least) nearer there.
- **Off the route**: the tolerance by the fix's own accuracy, not the steadied one. Three fixes beyond it, the first 8 s old, rather
  than two; back on it takes two fixes in a row near it rather than one.
- **On board** (GPS well along a ride, 300 m from where it starts, after it has left): the blue dot sits on the ride's
  line within 30 to 120 m of it. With no fix for 15 s (a tunnel), the bar and the live line follow the vehicle's live
  times when they are further on, up to the ride's end, and never go back for the same fix. That is only shown, never taken as where GPS put you: it does
  not board you, get you off or have you arrive.

## Another vehicle than planned

Travellers sometimes board another vehicle than the planned one (an earlier bus that goes there too, the next run
of the line). `apps/web/src/app/pill.ts` notices it.

**Another vehicle of the planned line** that stops at the same stops from where you board to where you get off is still
the planned ride, only at other times: nothing is asked, and the ride goes by that vehicle's own times and platforms
from there on (`rideOn` in `apps/web/src/engine-journey.ts`), so the arrival is right wherever it is shown, "Get off" comes in
time, a change is judged by it and "Replan" goes on from it. Its trip was asked for to tell the vehicle, and is asked
for with the live times in place of the planned one's. It is said once ("Looks like you're on an earlier 12"). With a
change to come the way on from it is planned once, and offered where it arrives at least a minute earlier than the
journey now does. This needs you between those stops, and one trip all the way (not where you stay seated as it goes
on as another); until the vehicle is told for sure, and in the app out of sight, where no vehicles are asked for, the
planned times stay. A shared link still names the planned rides.

**Any other vehicle** is offered, never taken by itself: the journey from on board it, as
"Looks like you're on bus 10 to Wankdorf · Update the route? Arrive 14:32", "Looks like you're on an earlier 12 ·
Update the times?" (the same line to the same stop with other stops between, the rest as planned) or "Still on 12?" (stayed on past the
planned stop). Closing it leaves that vehicle alone for the rest of the trip; it goes by itself once the vehicle has
not fitted for a minute.

What decides is the pure `apps/web/src/app/ride-detect.ts` (tested on made-up tracks: `apps/web/tests/test_live_transit.mts`), on the
fixes of the last two minutes since the last gap of more than 30 s and since you last stood still for 45 s (waiting
at the stop), each within 60 m:

- **Moving like a vehicle**: 4 fixes over 40 s at least, 300 m from the first to the last, 3.5 m/s on average and
  6.5 m/s over 15 s at some point. Waiting at the stop, walking and running for the bus do not count.
- **On a trip**: 80 % of the fixes (and the last) within their accuracy plus 30 m (40–90 m) of the trip's way, going
  forward along it (on a way that passes the same place twice, along whichever pass fits), and where its vehicle is by its live stop times when each was taken: a median gap of 90 s at most
  (150 s on timetable times), none over 180 s (240 s). The vehicle positions in Switzerland come from those times, so
  this is being with the vehicle. The fixes before the first one on its way (the walk to the stop) are left out.
- **One answer**: when a planned ride fits best, or another trip fits within 40 s of the best (another line on the same
  road, a bus bunched with the next one), nothing is said; and only when the same trip is named twice, on fixes at
  least 15 s apart.

The journey's own rides are checked first, without asking the engine anything. Only when none fits are the vehicles
around you asked for (`Vehicles`, a box that grows with your speed; at most every 20 s, every 60 s while none
fits) and the trips of up to six going your way within 400 m of their way between the stops around where they are
drawn (`GetTrip`). The journey offered is the engine's from
on board (`onboard` in `Plan`, from the stop ahead of you while the vehicle has still to get there),
`KanteJourney.onboard()`: not one with a cancelled ride or a missed change, nor one that has you get off where you have
been, its first ride drawn from the stop you passed last (`apps/web/tests/test_engine_journeys.mts`). It is offered when it gets there no
more than half an hour after the journey on show (or after now), and not when it has you get off at the next stop to
ride back further from the destination. "Update route" asks again before it shows the new journey. The vehicles
around you and their trips are found by `apps/web/src/app/pill.ts`, which "Already on board" below uses too.

## Already on board: `apps/web/src/app/sheet-content.ts`

At the top of the journeys to choose from, a card asks **Already on board?**: for a traveller who is on a tram, bus or
train already (any one, going there or not) and wants to know where to get off. It is there when the trip starts
where you are, now (not from a start you picked, not at another time), and you are not following a journey; also
above the journey when there is only one, and under "No connection found". Nothing is asked of the engine until it is
tapped. Then:

1. **Which vehicle.** The vehicles around you (`Vehicles`, a box of 3 to 8 km across by your speed), those
   whose way passes within 800 m of you, and the trips of up to twelve, nearest first and those going your way before
   the others (`ride-near.ts`). The fixes of the last two and a half minutes are kept from the start (`recentFixList()`
   in `location.ts`), so a tap made while riding has them. `rank()` in `ride-detect.ts` orders the trips: those moving
   with you (the same `match()` as above) come before all others; then the rest by the newest fix alone (`nearby()`,
   at most 90 s old and 400 m out): within 800 m of the trip's way (twice the fix's accuracy when that is more), its
   vehicle within 7 minutes of you by its live times. Lower comes first: the seconds between you and its vehicle, half
   a second for every metre off its way, a twentieth of a second for every metre its vehicle is from you, and its
   direction against yours:
   - **By GPS**, when the fixes say which way you go (from fixes within 50 m that moved further than both their
     accuracies together, over the last 20 s; else the course the phone gives with the newest fix while it moves at
     1 m/s or more): up to 150 s more at right angles to you, 300 s going the opposite way.
     Someone moving away from their destination is offered the vehicles going away from it first.
   - **Towards the destination**, when they do not: one that does not take you nearer to it (50 m, or a quarter of
     the way when it is closer) over the next kilometre, or as far as the destination is, counts 120 s more.
2. **You pick.** The card asks "Which one are you on?" with up to eight, each with its line, where it goes, its next
   stop ("Next: Zytglogge", which tells two of one line apart as their displays do), how far its vehicle is from you,
   and which way it goes ("moving with you", "your way", "heading your way"…; the line wraps rather than lose it).
   Back (or the card's ✕) goes back to the card's question, not out of the trip: the card asked is a layer of its
   own (`onboardLayer` in `apps/web/src/app/sheet-content.ts`). **I'm walking** is one of
   the rows: first when GPS says you walk (0.4 to 2.6 m/s over the last minute) or stand with no vehicle within 150 m,
   else last. It goes back to the journeys from where you are. With no vehicle near, the card says so and offers that
   row alone; "Look again" asks once more. It stays beside "Try again" when the position or the engine fails.
3. **The way on.** The journey from on board that trip (`KanteJourney.onboard()`, as above), asked with its newest
   times when the pick waited more than 20 s. It is shown even when it has you get off at once and ride back: for
   someone on the wrong vehicle that is the advice. It opens like a journey from the list and is kept as one more
   row in the card ("On board"), so "All journeys" leads back to the others; "Not this vehicle?" asks again.
   A reload, a link and a saved journey find it, like one from "Update route", from the stop the vehicle passed last,
   not from the trip's own start (`onboardStart()` in `apps/web/src/app/journey-actions.ts`).

An answer that comes after another trip has been planned is dropped. What fails is said: no position yet, the engine
not answering (also when it gives none of the vehicles' trips), or no way on from that one, each with "Try again".
Where the journey from on board is the only one (none was found from where you are), "Not this vehicle?" sits above
it. `apps/web/tests/test_live_transit.mts` tests `rank()`.

## The screen while you follow a trip

It stays on from Start (`keepScreenOn()` in `trip-ends.ts`) until you stop following, have arrived, or the journey ended
two minutes ago ("This journey has ended"), and again should a new plan have you under way (`updateProgress()` in `pill.ts`).

## Where to get off

Every ride in the journey ends on a row that says **Get off at** the stop, with its time and platform; the ride you
are on already (a journey from on board) starts on "Already on [line] · since …" instead of a boarding stop. Under
way, the header's live line (`liveParts()` in `live-line.ts`) is "[line] Get off at Stop · 3 stops · 14:32", the stops
counted by GPS (in a tunnel by where the ride has got to since the last fix) or else by their times, without those the ride leaves out; when your stop is the next one it becomes "[line] Next stop: Stop · get off", and "[line]
Get off at Stop" once you are there, on a tinted background so it stands out.

## Following one vehicle: `apps/web/src/app/vehicle-follow.ts`

A ride in the journey sheet (its line and where it goes, marked "Follow") and a ride in the bar at the top under way
follow that ride's vehicle on the map; a second tap, "Stop" on the card at the top, or dragging the map stops it (a
pinch or the wheel only zooms). A ride you stay seated on follows the trip that runs now. The bar's taps
(`apps/web/src/geom2d.ts`) are stretches of at least 44 px: a change too short for one goes half to each ride beside
it (only a long walk or wait is a target of its own, showing that step), and when the bar is too narrow for every
ride (many rides on a small phone) neighbouring rides share a stretch, which follows the one being followed (to stop
it) or else the first of them not over yet. The bar never draws past its own end: its parts shrink alike instead. The live layer
(`live-vehicles.ts`, `vehFocus()`) draws the vehicle with a ring and moves it on every frame; the camera reads where
it is drawn every frame and eases a little ahead of it a few times a second, so the map glides along without moving
on every frame (each camera move runs the map's `moveend` handlers). Where the live layer does not have it, the card
says how it is placed instead: the trip's `GetTrip` position moved on along its way (also before your stop), "Not
on its way yet: due to start at … at …" with the map showing where it starts and your stop, cancelled, ended, or no
live data (with your stop's time by the timetable). The trip is asked again every 30 s while that lasts, and the
journey's vehicles are asked for around where it is said to be, so the live layer picks it up as it comes.

The search lists lines too (`apps/web/src/app/search-pins.ts`, matching in `apps/web/src/live.ts`): "Tram 9", "9", "Bus 12",
"S1", "IC 8" typed where to go are matched against the live vehicles around where the search measures from (about
9 km across, else 45 km; the engine has no list of lines). Choosing a line (or Enter) shows only its vehicles on the
map, at any zoom, and the card lists the nearest to follow one, or "Follow the nearest coming your way" (with your
position: the nearest whose next stop is nearer you than the stop it left, within 2 km of you; otherwise "the
nearest", measured from you or the middle of the map). A vehicle tapped on the map offers "Follow" on its card.

A departure tapped on a stop's board follows its vehicle too, outside a journey. Live vehicles are off in Settings
by default, so while the map shows none the live layer asks for that one vehicle only (`followOnly()`, mode
`trip:<key>`), around the map and where its trip's answer says it is, and draws it at any zoom. Before, it was never
asked for, and the camera followed the trip's `GetTrip` place with nothing drawn there. Stopping ends that stream.
During a journey, whose vehicles alone are asked for, the one followed from a board is kept as well.
Where the live layer still does not draw it, a dimmed marker (`showPlaced()`, the ride marker's look, line badge
and mode) sits where its times place it, so the camera never follows an empty map. A journey's ride under way
uses `tracking.ts`'s marker instead. Test it by blocking `*Vehicles*` over CDP (`Network.setBlockedURLs`).
The vehicles' canvas is `aria-hidden`: TalkBack reads the follow card instead.

The vehicles are drawn on a canvas over the map's, from [lon, lat] with the map's camera: in a frame the
map draws, from its `render` event (it applies a drag's, a pinch's or a wheel's moves inside its own frame, so drawn
before that they would trail it by a frame); in the other frames (the map still, a finger resting on it in the middle
of a gesture) from a loop of their own, which leaves out a frame when the map has one of its own coming, and with the map still and none followed draws only
as often as shows (`repaintDue()`): 4 times a second with no vehicle in view or none moving more than 4 pixels a second
(far zoomed out, all standing), 20 times up to 20 pixels a second, else (also tilted) every frame. Their own motion and spacing are worked out in every frame they
are drawn, the map moving or not. Whether the map is moving (`isMoving()`) never holds drawing back: it stays true while a
finger rests on the map and the map draws nothing, which used to freeze them.

## Which way you face, and the map following you

From zoom 14, a train or tram in a tunnel keeps its line colour and casing, with the colour paler and dashed.
The selected ride reads the rails in the base map's loaded transportation tiles (from zoom 11), even with live
vehicles switched off. Tilted, its tunnels are drawn under the land ([map-terrain.md](map-terrain.md#a-journeys-rides-through-tunnels-appswebsrcappxrayts)). A small arch marks where the matched track changes between surface and tunnel and the map joins the two.
Where the map has no matching track the line stays solid.

The blue dot's beam (`apps/web/src/app/location.ts`) shows which way the phone faces, from its compass (`apps/web/src/compass.ts`) turned
from magnetic to true north (Swiss declination, fitted to NOAA's WMM2025: about 3.4° in Bern). Without a compass it
shows the direction you go: the course the phone gives with a fix, else the line between two fixes once you have
moved clearly further than both may be off. iPhones (and recent Chrome) give a page compass readings only once it
has asked from a tap: the page asks on Start, on a tap on the dot, and on the first tap outside a text field once
there is a dot; access given before is picked up as the page loads. It is the page's one compass: Scan and AR (where
the camera looks) and the indoor position (`apps/web/src/indoorloc.ts`) read the same readings, true north, from `apps/web/src/compass.ts`
(`onCompass()`, `compassNow()`), and every question to iOS for the motion or orientation sensors goes through its
`askSensor()`.

After Start, `apps/web/src/app/follow-cam.ts` keeps you low in the free part of the map, tilted 45° and turned so that up is
the way you go: on foot the compass, drawn towards the direction you walk (unless the two differ by more than 60°,
when you are looking elsewhere); on a ride the way the track or road goes where GPS puts you on it (`tripHere()`,
`tracking.ts`). It moves only when that changes enough to see, a few times a second at most, since every camera move
runs the map's move handlers. Dragging the map or picking a step, direction or stop hands the camera back (a pinch
only changes how close it follows); "Back to where you are" takes it up again, and the north button turns the map
north up. Two fingers dragged down lay the map flat, dragged up tilt it again (a drag of at least 16° of tilt, 32 px; less
springs back): the camera follows on that way, still turned the way you go, and the choice is kept on the device
(`followFlat`) for later trips. Leaving the trip puts the map back north up and flat.

**Two fingers** zoom the map and, twisted on purpose, turn it (`apps/web/src/geo.ts`, put in place of MapLibre's own
test in `apps/web/src/app/map.ts`). MapLibre turns the map once the fingers have moved some 25 px along their circle (about
10° for fingers 300 px apart), and a pinch to zoom always turns a little, so the map turned (and a followed vehicle or
the follow camera let go) while you only meant to zoom. Now a turn starts once the line between the fingers has
turned 20° since they touched, or more while the fingers are close together: never less than MapLibre's 25 px along
their circle at the spread they have now (48° for fingers 60 px apart, where a zoom-in starts; at most 90°), so
fingers that touched close together and spread into a twist need only what that spread needs. A gesture that has
zoomed 0.35 levels (the fingers 27 % further apart or 22 % closer) without ever turning 10° only zooms until the
fingers lift; a twist already under way (10° once) still turns, even when it swings back past where it started. Settings › Map and display › "Turn the map with two fingers"
switches turning off altogether; the compass, the follow camera and the north button still turn it.

**A buzz before your stop** (`apps/web/src/announce.ts`): while you follow a trip (Start), the phone vibrates once a ride
(180 ms, a pause, 180 ms) once your stop is the next one and less than five minutes away (`SOON_OFF_MS` in
`apps/web/src/app/live-line.ts`): on a train without a stop between it is the next one from the departure on, and the line says
"Next stop: …" with its time until then. With GPS it is also less than five minutes away by the share still to go of the way from the stop before (`isClose()`): on
an earlier bus than the planned one, or ahead of time, the planned arrival would come too late. It works from GPS and, without it, from the live timetable. A ride already seen before Start still buzzes once you press
Start. Settings › Walking and accessibility › "Vibrate before your stop" (on by default). Chrome on Android and the
Android app vibrate; Safari has no vibration, and nothing happens there. A page may only vibrate after a tap on it,
which Start is.

**Reminders with the screen off** (`apps/web/src/app/trip-reminders.ts`; the Android app only, whose `Remind` plugin sets an
alarm that posts a notification: a page cannot wake itself at a set time, so a browser shows none of this). They are in
the app's language (`say()` there): the texts are asked for ahead, without the names and times, which are put in after and so
never translated; one whose translation is not there yet is in English. The lock screen's line is the page's own, as translated.

- **When to leave**: a bell at the end of the journey's "Leave in …" row (or the GPS line before the trip starts),
  offered while leaving is at least 3 minutes off. A notification comes a minute before it is time to go: "Time to
  leave · Leave now for the IC 6 at 22:34 from Bern". It is for that one departure (the same line an hour later is
  another trip), moves with the live times while the app is open, and goes with the journey, another trip planned,
  or once you press Start. The first tap asks for Android's permission to notify; refused, a note says where to allow
  it.
- **Your stop**: while you follow a trip with "Vibrate before your stop" on, and the app goes out of sight (the screen
  off, another app), a notification two minutes before each ride still ahead reaches your stop (not once you have
  arrived, nor for a ride cancelled or no longer stopping there, nor for one arriving within those two minutes: the app has buzzed for it). They
  follow the live times polled meanwhile: a ride's arrival moved more than 30 s sets its notification again (one now
  arriving within the two minutes, or already past, before it came: at once), a ride cancelled, missed or behind you
  takes its notification back, and one no longer cancelled gets it again (at once, should it be that close). One that
  has come stays, and a ride skipped as the screen went off stays without one. "Update route" while out of sight
  gives each new ride its own. What is set is kept, so an app Android starts again meanwhile still moves and takes
  them back. Back in sight, they are taken back: the app buzzes itself then. They are booked
  without a dialog (none could be answered then), so Start asks for the permission to notify.
- What is set is kept (`reminders`), so an app that Android ended in the background, started again, can still take
  its alarms back.
- **Trip on the lock screen**: while you follow a trip, a quiet notification (no sound, no buzz) titled with where
  you are going and when you arrive ("Thun · 22:55"), its text the journey's live line ("At Platform 1 · IC 6 in
  2 min"). It follows the line as it changes and goes when the journey ends or you close it; it also lapses on its own
  10 minutes after the arrival. Settings → "Trip on the lock screen" turns it off (the row shows in the app only).
  It has a "Stop following" button, which stops following without opening the app. On Android 16 from its later
  releases it is a Live Update: a chip in the status bar says how long until what comes next, the next ride leaving
  or, on one, your stop ("4 min"; an hour or more off, the time), from `chipText()` in `trip-reminders.ts`.
- **A change while you are not looking**: while you follow a trip the live times are asked for every 30 s, out of
  sight too (`livePoll()` in `live-engine.ts`; not for a journey only on show). With "Trip on the lock screen" on and
  the app out of sight, a ride still ahead that is cancelled ("Ride cancelled · The 8 at 05:50 from Thun is
  cancelled. Open the app for another way.") or leaves from another platform than the one shown when you last looked
  ("Platform changed · The S1 at 05:10 from Bern leaves from Platform 12, not 7.") comes as a notification with sound,
  in the *Trip reminders* channel. So does a stop of yours a ride leaves out ("Stop skipped · The S1 at 05:10 from Bern no
  longer stops at Thun. Open the app for another way."), the one to get off also while you ride. It is one notification: a later change is added to it (each ride by its latest
  change, "Ride cancelled" while one is; a ride no longer cancelled is taken out of it at once, and the notification goes
  when nothing is left to say), and it goes when the app is back in sight (the sheet says it then) or the journey is no longer followed. A ride behind you
  or one that has left is not in it any more at the next change, nor are the rides of the journey before a new one. "Still
  ahead": not behind you by GPS, and not more than 2 min past its departure (a train not come yet at its time, then
  cancelled, is still said). A poll that names no platform is no change; the rides of a journey planned again or
  opened again out of sight are noted before its first poll (`seeRides()`). Tested in `apps/web/tests/test_app_journey.mts`;
  a real change could not be made on the emulator.

## Departure boards: `apps/web/src/engine-departures.ts` (`KANTE_BOARD`)

**Departures** is the first chip under "Nearby" in the empty search: it opens the board of the stop with the edge
nearest to you (to the map's centre without a position), within 1 km, as a tap on that stop's dot does, all its
departures, with the focus on the stop's name (`openNearestBoard()` in `apps/web/src/app/platforms.ts`). Under its name, "Also
near:" offers up to 3 other stops within that kilometre ("Bern · Train", "Bern, Bahnhof · Tram"), nearest first: the
stop nearest to you at a station is often its bus stop, not its trains. They sit in one row that scrolls sideways,
and the map flies the stop to the upper part of the screen so its card opens under it. It is the way to a
board that needs no map: a screen reader cannot reach the dots, and a dot shows only zoomed in. The dot beside the
name shows what stops there (the mode's icon), and a railway's whole stop is a Station.
In the Android app, a long press on its icon offers the same as **Departures near you** (`#go=departures`, main.ts):
it waits up to 5 s for your position, then opens the board (without one, the stop nearest to the map's centre).

**A stop found by searching** has "Departures" at the end of its grey line ("Train · 96.0 km · Departures"): its board,
without planning a trip there (a tap on the row still plans it). It goes by the stop's UIC number from the engine's id
(`openBoardById()`), and for a stop found elsewhere by the stop nearest to it. Small, in the grey line, so the name
keeps its room beside ☆ and ↖ (`withBoard()` in `apps/web/src/app/search-pins.ts`). Not shown while setting Home or Work.
A board opened from the search, the widget or this chip stays put when your first position of the visit comes in
(the map used to jump to you, the card left behind: `viewChosen()` in `apps/web/src/app/location.ts`); so does a map you have
dragged or zoomed before it came. Tested in the APK (Zürich Stadelhofen; a cold start from the widget's link).

**A stop the base map shows** (a station's red square, a tram or bus stop's icon, or its name) opens its board on a
tap, at any zoom, before its dots show: the map's `poi` layers give the stop's UIC number as `station_id`
(`baseStopAt()`, `openBaseStop()` in `apps/web/src/app/platforms.ts`). A number the platform data has not falls back to its
nearest stop within 150 m; a vehicle under the tap keeps it (its card), and the app's own dots and place icons come
first. Tested in the APK: Zürich HB, Zürich Bus Station, the tram stop Bahnhofstrasse/HB by its name.

**A board closes when a trip's start or destination is picked** (from the search, the map, an event): it would stand
over the trip at a stop the map has left (`closeBoard()` in `apps/web/src/app/platforms.ts`, from `apps/web/src/app/trip-ends.ts`). A
trip opened again after a reload leaves it, so a board the widget opened in the meantime stays.

**A departure on any board is a button:** a tap follows that vehicle on the map, as a ride of a journey does
(`followDeparture()` in `apps/web/src/app/vehicle-follow.ts`): where it is now, "Not on its way yet: due to start at …" before
it sets off, "Cancelled today". The board stays open under it, hidden (`keepUnder()` in `apps/web/src/app/platforms.ts`): Back
or Stop ends the following and brings the board back where it was, the map as it was, its departures asked again and
the focus on the departure tapped. Back once more closes the board. A tap on the map meanwhile leaves the hidden board
as it is; another stop tapped ends the following and opens that stop's board instead, which Back then closes.

**Each row's platform** is at its end where it is news: on a whole stop's board, under "From other platforms", and
where it is not the platform tapped. A platform changed today is in the warning colour (a screen reader hears
"Platform 12, not 7"), and a departure planned from the tapped platform but moved is listed there too, with the one
it leaves from now. Changed means another number or letter (`platformKey()`): the engine names each sector's quay by
its platform alone, so a move from 12 A–C to 12 D–F comes as "12, planned 12" and is no change here. **A cancelled departure stays on the board**, struck through, "Cancelled" in place of its delay
(it was left out before: the train you waited for went from the list without a word); Scan leaves it out.
A card lists 6 departures; **Later departures** adds 6 more each time (as far as the board goes: about an hour at
Bern), the focus on the first one added (scrolled into view in a shortened list). A card grown past the bottom of the
screen is moved up by the map, as far as the search card lets it; one over its stop that grew past the top, under the
search card, is moved down, as far as the bottom lets it; its list then scrolls inside it. This waits for the map to
stand still, and runs as the card first loads too. A board redrawn with a fresh answer keeps the focus where it was.
Tested in the APK at Bern.

**On the home screen (the Android app):** a whole stop's card has a button that puts its departures on the home
screen as a widget (`apps/web/src/app/platforms.ts`; the launcher asks where). A widget added from the launcher's list
shows the stop whose card was opened last. The widget asks the engine itself, so it needs the engine's id of the
stop (`KANTE_BOARD.stationId()`) and the engine's address from the page; a tap on it opens the stop's card in the
app (`#go=board&id=<UIC>`, `openBoardById()`). The button sends the card's departures too (as the widget keeps them:
the badge's text, today's platform, the planned one when it changed): the launcher's dialog shows this stop's widget
with them, and the new widget has them at once. How it asks and when: the wrapper's README (`BoardWidget.java`).

The card of a tapped platform and Scan both read `KANTE_BOARD.load()`: the engine's departures for the stop
(`Departures`), each with the edges of `data/stops/platforms.js` it leaves from. A departure whose boarding point the
engine does not place on an edge has none (`[]`) and is listed under "From other platforms" on an edge's card.
A stop's board loaded in the last minute (`KANTE_BOARD.recent()`) is shown at once when the same stop is tapped
again, or another of its edges, while it is asked afresh; the rows change only if the new answer differs.
An open card asks again every 30 s while the page is shown, and at once when it is shown again or the phone comes
back online, so departures that have left go and delays follow. The rows stay as they are until the answer, and stay
if it fails; with no connection the card says "No connection · departures as of 09:41" until an answer comes.
The home sheet's nearby stops do the same (`apps/web/src/app/home.ts`): when a refresh fails, each keeps its last board, without the
live marks and with "Departures as of 09:41" under it, until those departures have left.
Only the rows that changed are drawn again (rows are keyed by trip, service day and stop sequence): the others stay
the same elements, so a row TalkBack is on keeps the focus; if that departure has left, the focus goes to the row now
in its place. A card that grew or shrank is fitted on the screen again, unless you have moved the map since it opened.

## Sharing a journey: `apps/web/src/shared-journey.ts`

Share sends the journey to the engine, which keeps it whole (both ends, the time, the exact rides, the
description) under a 10-character id (`engine/rust/crates/server/src/main.rs`). The link is the engine's
page for it, `<the engine's address>/s/<id>` (about 55 characters). It names the journey for link previews and
leads to the app at `#s=<id>`, which asks the engine for the journey and plans it again, picking the same connection
by its rides. Without the engine, the link carries the journey itself (`#r=`, about 150 characters, without the
description). Links from before (`#journey=`) still open. "Your location" and "Map centre" would mean the reader's own,
so a link starts at the first stop instead (its name and place, not where you are; "Shared start" on foot, `namedForAll()`), and links from before open that way.
A link that cannot be read (cut off) says so; one whose `~` a messenger turned into `%7E` opens.

## Joining a friend's trip: `apps/web/src/join-trip.ts`, `joinTrip()` (`apps/web/src/app/journey-nav.ts`)

**Join this trip**, on a shared journey and under "···" on any other, keeps that journey's rides and plans from where
you are (or a start you pick, when your location is off or is their start) onto them. For every stop of their rides up
to where they get off, also those before they get on, it asks the engine for the latest way there, checks the walk to
the platform (at least a minute to spare), and goes on with their rides from there.

- **What is offered** (`rankWays()`): the latest departure, then each earlier one that gains at least as much time
  together as it costs. Leaving up to five minutes earlier counts as the same. The rest are behind "More ways to
  meet". "+30 min" is against going alone and arriving at the same time; going alone is listed too when every way
  together costs five minutes or more.
- **Whether it runs** is asked of the engine for all of them (`Refresh`). Without an answer, or with one by the timetable alone, what was said
  of the two journeys a way is put together from counts still (`saidOfBoth()`, `JoinPlanner.said` on the iPhone): with a cancelled train
  of theirs it is no way. Such ways say "Live times unavailable" and come after those that are known to run, going alone among them.
- **What it shows:** each row draws both ways on one time scale, theirs above; the map has their way dashed; the
  journey says "Together from". Changing the start looks again; another destination, time or via ends it, and Back
  returns to their journey.
- **None of their trains can be caught:** a message says so, above the way alone that arrives with them. If that has
  left too, the trip is planned from now.
- **No answer from the engine** (offline, or down): when neither a way together nor the way alone was found, the sheet says so, with "Try
  again". It is asked six things at a time, and nothing more after six failures in a row.
- **Limits.** The joined journey is put together in the app, so a reload or its shared link plans an ordinary journey,
  which may not find it again. It is not planned again when a train is late, does not know trains that split or stops
  only for getting off, and is not offered for a journey with a via.

## Where a trip starts: `planOrigin()` (`apps/web/src/app/state.ts`), `startJourney()` (`apps/web/src/app/pill.ts`)

The start picked, else where you are, else the map's centre ("Map centre"). Where you are is `hereNow()`
(`apps/web/src/app/location.ts`): a fix less than 90 s old, however coarse (indoors). `userLngLat` stays where the last one was,
so nothing starts from it. With only an older one, a new fix is asked for each time and waited for, 5 s at most: a
precise one, and a coarse one (network, for indoors) once that failed or half the time is over (`askAgain()`). When
none comes, the last position counts while it is less than 15 min old (`YOU_MS`, `hereLately()`); with a much older one
it goes on as if there were none. The same limit holds for a "Your location" planned from before (`at`,
`keptOrigin()` in `apps/web/src/app/state.ts`), but not for a journey you follow, found again from where it began. The trip's start, swapping the ends, Replan, joining a trip, a ski or bike
route and the nearby departures go this way, mostly through `onceHere()`; "Show my location" waits up to 15 s, its button busy, and shows only a new
one (`hereNow()`). Two cases are not planned from the centre:
- **Before the first fix of this visit** (the app opened by a shortcut or a place shared from another app: a fix
  takes a few seconds), "Finding where you are…" waits for it, 5 s at most, and not again until a fix has come
  (`whenLocated()`, `fixComing()` in `apps/web/src/app/location.ts`; at once when location has failed). The browser's cached
  position it may answer with first, up to 10 minutes old, does not count.
- **No fix, and the centre is no place of yours**: the map still on the app's default view (Bern, nothing saved of
  where you were, not moved by you: `openedOnFallback`, `viewChosenYet()`), showing a whole region (zoom under
  11), or centred on the destination itself (within 200 m). The sheet asks "Where are you starting from? Pick a
  start above, or turn on location.", the map shows the destination, and the start's field ("Where from?") is
  focused with your saved places and recent searches. The same trip planned again (another time) asks again; a fix
  that comes plans it.

While it waits or asks, the trip has no start (`journey.origin` is `null`), so nothing takes the map's centre for
one: a reload or Back reopens the trip and asks again, another time asks again, and ⇅ makes the destination the
start and asks where to (`swapEnds()` in `apps/web/src/app/trip-ends.ts`).

↱ beside the search with a place's card open plans the way to that place, as the card's Directions button does
(`placeView.directions` in `apps/web/src/app/state.ts`, set by `apps/web/src/app/place-sheet.ts` while a card is open); with no card it
opens the two fields.

Location refused says what to do for the phone and browser it is on (the Android app: Android's settings, with a
button to them), at start as from "Show my location" (`sayBlocked()`).

## The last way home: `lastConnection()` (`apps/web/src/last-connection.ts`), `apps/web/src/app/last-way-home.ts`

In the evening, with a [Home saved](search-history.md#saved-places), the app says when the last sensible connection home
leaves. The time is when to leave where you are, the walk to the stop included.

**Which one is the last.** An evening belongs to its day from 17:00 and goes on to 04:00 the next morning
(`eveningOf()`). The engine is asked for the way home that arrives by 05:00, and of its answer the last one counts that

- has a first ride that leaves before 04:00 (a first train at 04:30 is no way home, a night bus at 02:10 is),
- is not cancelled and has no change that is already missed, and
- takes at most an hour longer than the quickest one of the answer (not a night spent at a station).

The number of changes does not matter; of two that leave together, the one with fewer changes counts. Weekends need no
rule of their own: the night network is in the timetable. A night connection that leaves before 04:00 but is home only
after 05:00 (a long way on a Saturday night) is not found; the one before it is named instead.

**Where it shows.**

- **The home sheet**, under Home and Work: "Leave by 00:06", from half an hour before "Leave in 23 min", then "Time to
  leave", and once its first ride has left "Left at 00:11". A tap plans that journey (once it is time to leave: the way
  home from now).
- **A warning** half an hour before, once, and again when the time has become more than 5 min earlier (a cancellation,
  another place): "Last way home: leave by 00:06", with "Show"; or "The last way home has already left, at 23:11" where
  the one it told of is cancelled and the one before is gone. Only while the app is open.
- **An open journey** that arrives in the evening: "Last way home from there" below its last stop, or a notice at the top
  when it arrives after that one has left.

**When it says nothing.** No Home saved; no position; home less than 500 m away, or no longer a walk than the maximum
walk of Settings; faster than 5 m/s (riding); the way home is planned already; following a trip that has not arrived.

**What it asks.** `lastConnection()` plans once, and asks for up to three pages before it where it holds only cancelled
connections or those of the next morning ("Less outside" adds one request to the first). The home sheet's and the
open journey's answer are each kept for 10 min or until you have moved 500 m, and for a minute from the warning until half
an hour after its first ride has left (delays), or when the engine could not be reached. Changed routing settings ask again.

## When the engine cannot answer

| Where | What it says |
| --- | --- |
| Journey sheet | "Journeys come from the Kante engine, which isn't answering right now." with **Try again** (from the same start as the plan that failed); "… which is switched off for this page." without it |
| Platform card | the same for departures, with **Try again** |
| Scan | the same for departures, with **Try again** (it also asks again by itself every 15 s); rows already shown stay, marked "Not updated since …" |
| Live data, live vehicles, `Due` | the journey keeps its last times (a trip followed, or a ride under way, says "Last live update 09:28" once two answers are missed: `liveStale()`), the map shows no vehicles |

With no connection at all (the phone offline: a tunnel, airplane mode), the journey sheet and the platform card say
"No connection. Journeys load once you're back online." (departures alike), and ask again by themselves as the
connection comes back (the page's `online` event); **Try again** is still there.

A "Leave now" list whose departures have all left (the phone was locked meanwhile) is planned again as the page comes
back, from where you are then (`replanGone()` in `apps/web/src/app/pill.ts`). Not with a time picked, nor a trip followed, shared,
joined or marked on board; without a position (`hereNow()`) or an answer the list stays.

A journey that is opened again and cannot be planned (Android started the app again after ending it, or a reload, with
no connection or the engine down) shows under that message the copy kept of it as it was last seen: "Your journey as
it was at 00:05", then each ride with its times, line, stops and platforms (`apps/web/src/app/journey-actions.ts`). The copy is
made as the page goes out of sight (the moment Android may end it), and again at each live change while out of
sight; it is kept while the trip waits to be planned again (for your position first) and goes when the journey is
closed. It is shown only for the trip this visit opened again from its history entry (not a new trip to the same
place), and not for a journey that ended over half an hour ago or was seen over 12 hours ago
(`apps/web/tests/test_app_journey.mts`). Once the journey is planned again, the live one replaces it, and the copy is not
offered again this visit (another start or time to the same place, offline, shows the message alone).

## The fare

The fare in the journey's footer comes from transport.opendata.ch's fare service (`POST /v1/fare`,
`apps/web/src/app/journey-actions.ts`), the only call the app makes there. That service prices a connection of its own
timetable and names operators its own way ("SBB" where the engine says "Schweizerische Bundesbahnen SBB"), so the
engine's rides are first found among its connections by their stops and times; only an exact match is priced.
Without an answer the footer shows no price and the SBB ticket link still works.

### The ticket

**Get ticket** opens sbb.ch (`ticketLink()`; in the iOS app `TicketLink`). A journey of one ride opens SBB's offer for its first
connection from that minute on (`/en/offer?stops=…&trip=0_0`): that is this one. A journey with changes opens SBB's list of
connections by the same way, with each change from train to train as a "via" (`/en?stops=A~change~B&via=true`), to choose
from. SBB's first connection may leave in the same minute and go another way, and a ticket counts only on its own way: on
28 December 2026 the 09:53 from Oberdiessbach to Zug went by Bern and Zürich here (CHF 74, arriving at 11:59) and by Luzern
at SBB (CHF 41, arriving at 12:21), whose list leaves out changes it holds for too short. sbb.ch shows prices with the Half
Fare Travelcard to everybody who has not chosen otherwise.
