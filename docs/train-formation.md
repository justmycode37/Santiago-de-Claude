# The vehicles at the platform (3D station view)

The 3D station view shows the vehicles of the journey where the walk meets them: the train (tram, bus) the walk
leads to, the one it starts from when you arrive, and both at a change. For a train:

- the train as a **hologram on its track**: double-deck coaches (the IC 2000 / Twindexx / KISS shape most SBB trains
  have) and locomotives, each at its real length, with windows, doors, the yellow band of 1st class, the red one of a
  dining car and the class numerals by the doors;
- **which way it goes**: two faint chevrons over the track just ahead of its leading end (also for a tram or bus), from
  the way the ride's path leaves (board) or arrives (alight) along the rails; none for a train whose path there is only
  the straight line to the next stop, or runs nearly across the track;
- **which coach**: one coach chosen for the whole ride (below), drawn in the way's yellow with its stretch of
  platform lit: "Get on here Â· sector C" where you board, "You get off here" where you arrive. The walk leads to its
  door and on into the coach (a short stretch of the way drawn through the door), and where you arrive it starts
  inside the coach;
- **how full**: the occupancy forecast for each class (few, some, many people), as a coloured strip under each coach
  and as bars on the labels and in the card;
- a **card** with the coaches in a row as they stand (sector A on the left), wheelchair, bike and family coaches,
  closed coaches struck through, and where the train splits.

## Which coach

Chosen once per ride (and class and access settings), the same at every station of it (`src/coach-plan.ts`): among
the coaches that suit you (below), the one with the shortest walk **to its door** where you get on plus **from its
door** where you get off: to the next platform or the way out at a change or at the end. Each walk is the station
router's, to the door itself (the router aims at the point of that platform's walkway in front of the door, `{ stop:
{ at } }`; where the door is not near the walkway, at its sector). A walk is weighed only where the station has a 3D
model; the card says which were. A ride on which you stay seated across trips (another train number) is chosen at
the boarding end only.

**Trains in a row** (a change from train to train, without a walk out of the station between) are chosen together,
for the shortest walk over all of it: to the first train, from coach door to coach door at each change, and from the
last train (dynamic programming over the coaches of each train; `planChain` in `coach-plan.ts`). So the coach of the
first train can be one nearer the stairs to the next platform rather than nearer the way in. A change that cannot be
weighed (a station without a model) counts as nothing; a train that cannot take part (no formation, no coach of your
class) leaves the others to be chosen on their own, each from the door of the coach before.

When the train you arrive in and the one you take stop at the **same track** (or the same tram or bus stop), they are
there one after the other: the view draws the one you take, and the card of the other has a button to show it
instead.

**Crowding does not take part.** SBB forecasts coach-level occupancy for some trains for its own displays, but no
open feed publishes it: the open forecast is one figure per class for the whole train, which cannot tell two coaches
of your class apart. A rule such as "coaches near the stairs fill first" would steer you away from the stairs you
need, without any observation behind it. So the card shows the forecast per class as it is ("expected from here,
for the whole train"), and the coach is chosen by the walk alone.

## In the journey sheet

Under each **train** ride the journey sheet shows the coaches where you board, in a row as they stand (sector and
class of each, 1st class marked), and the forecast how full each class is (`src/app/boarding-strip.ts`). Trams and
buses get no coaches; a bus with the engine's forecast from where you board (MVV's regional buses) gets the crowding
line alone, one level without a class, and any other none: no source has crowding for them. When something could not be loaded (no answer, the
engine out of requests) the strip asks again after 2, 6, 15 and 40 s while it is on screen, then offers *Try again*.
A railway that publishes neither (RBS, MGB, AB, …: not in the formation service nor the forecast) gets one line
saying so; a formation not yet published (it comes about three hours before the train starts) says when.

## Trams and buses

The live map draws a typical vehicle for the operator and line. In Bern, line 6 gets the 42.5 m Tramlink, the
other lines the seven-part Combino XL. Zürich gets the seven-part Flexity on the lines VBZ designated for it,
and the five-part Cobra elsewhere. Basel gets the short five-part Flexity on the Bruderholz lines 15 and 16
and the long seven-part model on other BVB lines. BLT city trams and Geneva get their respective six-part Tango.
BLT line 19 gets its seven-part Tramlink. Lausanne's m1 and m2 are shown as a single two-part unit. An m1 service can couple two units.

The trip feed has no fleet number or unit count. Where a line has a mixed fleet and the operator publishes no
breakdown by line, the shape represents a common type in its fleet. An unfamiliar tram operator gets the
generic five-part shape. The joint positions follow the operators' and builders' drawings (sources beside
the dimensions in `src/live-layout.ts`). At zoom 17 and above the vehicle you follow or take also shows door
marks where the fleet drawing locates them.

In Basel-Stadt the canton's directional stop inventory locates the painted stop bar. The map matches the
national station number and tram line, with just one matching bar within 10 m of the boarding point and that
bar within 5 m. At that quay the engine's position along the track places the cab. The body moves into
that position over the last 100 m and eases out of it on departure. A second tram waits behind the first.
[Basel-Stadt stop inventory](https://data.bs.ch/explore/dataset/100065/) ·
[How the canton locates the stop](https://media.bs.ch/original_file/55da8ffa95909d00808cd982493989d6a5b2d2b7/geoforum14-05-5-behig-datenbank.pdf)

Elsewhere the register describes a tram boarding edge by a point, sometimes with a length or compass direction.
The map centres the body there through approach, dwell and departure. An OSM stop position or the end of a
platform outline alone doesn't establish which vehicle stops with its front there. Near a focused stop the
map can trace a mapped tram platform edge, or on rail show ATLAS sector letters and the surveyed edge
where the station model has one. [Federal stop data model, §2.4.1](https://www.geocat.ch/geonetwork/srv/api/records/b452703b-c339-4624-8989-d6151f89dee0/attachments/modellbeschreibungoev_haltestellenbav_id_98_2_V2.pdf)
· [OSM stop positions](https://wiki.openstreetmap.org/wiki/Tag:public_transport%3Dstop_position)

The separate 3D station view uses a simpler approximate shape: a 36 m tram in four parts or an 18 m
articulated bus. It places the front at the stop, pointing the way it travels, a tram on the nearest tram
track of the model and a bus in the lane beside the stop. The label and card say the shape and place are
approximate. Without the direction of travel it is not drawn. The walk leads to the stop as before.

## Without the order of the coaches: the nearest door

When no coach of your class can be chosen (no formation: the engine has no key, or the train has none; or none suits),
the way still leads into the train (`planNearestDoor` in `src/coach-plan.ts`): the train is laid over the sectors the
timetable gives it ("7A-D"), each coach a usual 26.5 m, and of all their doors the one with the shortest walk is
chosen. That coach is drawn in the way's colour ("Nearest door Â· sector C"), the walk goes through its door, and the
card says why it is not a coach of your class ("Where its 1st class coaches are isn't published for this train", with
how to tell them on the platform). Without the timetable's sectors either, four coaches stand round where the way
reaches the platform and the card says the stopping place is not known. When the formation is known but none of its
coaches suits (no open coach of your class, none with wheelchair spaces), it is the nearest door of an open coach
with seats of the train as it stands (never a locomotive, a closed coach or the part of a splitting train that goes
elsewhere); when the data cannot say which part goes on, none. Where the model has no sectors at that
platform, nothing is planned (where the train stands would be a guess). No keyless source has the coaches' positions
at a platform, so it cannot be the nearest coach of your class.

A coach chosen after you started the steps, first person or the play-through (the formation arrives late) does not
throw you back to the start: the way is aimed anew and you stay at the step nearest where you were
(`reaim` in `src/station3d-solid.ts`).

## Who may get on

Only coaches that fit are suggested: open, of your class, with wheelchair spaces when a wheelchair is set in
Settings, and, on a train that splits on the way, in the part that stops where you get off. When the data cannot
confirm one of these, the card says which, and the walk leads to the platform as before.

## Where the data comes from

| What | Source | Key |
| --- | --- | --- |
| The coaches, their order, the sectors each stands in at each stop, classes, wheelchair / bike / family spaces, closed coaches, where the train splits | [Train Formation Service](https://opentransportdata.swiss/de/cookbook/formationsdaten/) of opentransportdata.swiss, `formation/v2/formations_full` (SBB, BLS, SOB, Thurbo, RhB, zb, TPF, transN, MBC, OeBB (Oensingen-Balsthal), VDBB, SZU), by way of the engine; for a train that has nothing there, on its day, `formations_stop_based` (below) | yes |
| The same, where the engine has none (or none with the stop shown) or cannot ask now | [transport.opendata.ch](https://transport.opendata.ch/docs.html#formation)'s `/v1/formation`, the same service asked with its own key, by the trip's id (`parseTripFormation`); no coach lengths, one sector per coach | no |
| How full, per class | opentransportdata.swiss's [occupancy forecast](https://opendata.swiss/en/dataset/occupancy-forecast-json-dataset) (SBB, BLS, SOB, Thurbo, zb), from the Kante engine with the plan (the boarding call's `occupancy`; engines listing "occupancy"). For a train it has none for, or from an older engine: [transport.opendata.ch](https://transport.opendata.ch/docs.html)'s station board (`capacity1st` / `capacity2nd`), matched by train number and departure time, which also gives TPF's trains a figure | no |
| How full, a bus | MVV's regional buses: the load each counted bus had between two stops over a year ("MVV Regionalbus Verkehr Auslastung", opendata-oepnv.de), from the engine with the plan; a bus of the timetable takes the load of the row of its line at the stop it leaves, on its day type (Monday to Friday in school time or in the school holidays, Saturday, Sunday and public holidays, by the holidays there), within two minutes ([regions.md](regions.md), "Occupancy of MVV's buses") | no |
| Where it stops, without the formation | the sectors the timetable gives the train's platform ("7A-D") | no |
| The platform's sectors in 3D | the station model (`sectorSpans`, else `sectors`; SBB open data) | â€” |

The occupancy forecast is **one figure per class for the train** (from this stop to the next), not per coach: no
open source has the crowding of single coaches. The view says "expected" next to it, and where it came from
("occupancy forecast: opentransportdata.swiss", "via transport.opendata.ch" when the station board gave it). The
engine's and the station board's figures were the same for all 7,599 train-stops both had one for
([external-services.md](external-services.md#measurement-occupancy)).

The formation says which sectors a coach is in, not where in them. The coaches are laid end to end at their real
lengths and the whole train slid along the track to where it fits the sectors best (`src/train-layout.ts`).
Where the model has no sectors for the platform (Bern's RBS platforms 21â€“24, many narrow-gauge and smaller
platforms), the 3D view still draws the train, along the platform's own walkway (`layoutTrain(â€¦, { approx: true })`:
centred on it, or filling it), single-deck on narrow-gauge track; such a layout is `guessed`, so no door is planned
from it.

Germany and Austria publish neither a coach order nor an occupancy forecast of their trains in the open, so their
feeds do not list `formation`, and Germany's lists `occupancy` only for MVV's buses ([regions.md](regions.md), "What
each region has"). What is asked for a train goes by its
trip's feed (`feedHas(t.feed, 'formation')`, `src/regions.ts`): a Swiss-feed train keeps its coach order at a
German station, and a DELFI train gets none, so the station view shows the platform's sectors only and the journey's
boarding strip (`src/app/boarding-strip.ts`) is not shown (unless the engine gave the train a forecast where you
board, which it has for none today). ÖBB's coach order exists only on an unofficial web
backend, which the app does not use: it is no open interface and could change or close without notice.

### The key

The formation service needs a key, and a key cannot go into a public page. So the app asks the Kante engine,
`GetFormation` with `evu: "SBBP"`, `date: "2026-11-24"`, `train: "1083"`, which holds it and passes the service's
answer on as the API's `Formation` (`kante/engine/crates/server/src/formation.rs`): answers are kept ten minutes (also when there is none),
requests for the same train at once share one call, and no more than 45 calls a minute and 18,000 a day go out
(the plan allows 50 a minute, 20,000 a day). A request over the minute's budget waits up to 4 s for a slot (a
train's second call, to the stop-based view, waits on its own); one that still cannot be asked, or whose call fails,
gets the last answer kept for that train (up to 2 hours old) if there is one, and for 30 s after a failed call it
gets that answer without another call. A train whose asking failed after it had spent a call is not asked for again
for 3 minutes (the failure, or the last answer, meanwhile), so a train the service keeps failing for does not spend a
call on every request. The day's count is kept in `<data>/state/formation-calls` (on the host a folder outside the
releases, `~/kante-host/engine-state`), so a restart or a deploy does not begin it again. A call runs to its end and
is kept even when the app has given up waiting for it (after 8 s).

**Two views of the service.** `formations_full` answers only where both of the service's sources have the train
and agree: SBB's formation service (FOS: the vehicles, their type, seats, length) and SKI's real-time system (CUS:
where they stop, the sectors). Elsewhere it answers 400 ("Der Dienst stellt nur dann alle Daten … zur Verfügung, wenn
alle Quellen über alle erforderlichen Daten verfügen", the cookbook). transport.opendata.ch asks
`formations_stop_based` instead (CUS alone), which is why it had trains the engine had not: IC 616, IC 817, IR 2320
and most of SOB's on 9 December 2026 (measured below). So for a train `formations_full` has nothing for, on its
operating day (the stop-based view has today only), the engine asks `formations_stop_based` too and reads its short
string per stop (`@A,[(LK,1:11@B,2:12#BHP;NF)]`: sector, kind, number, offers; `short_vehicles()` in `formation.rs`)
into the same `Formation`, with `shortKind` on each vehicle: no type, seats or length (the view draws such a coach
26.5 m long), one sector a coach at each stop, a coach the same at every stop by its number. Engines that do this list
the feature `formation-stops`. That second call counts against the same budget.

On the server: subscribe the key to **Train Formation Service** in the
[API manager](https://api-manager.opentransportdata.swiss/) and add it to `secrets/otd.json` as `"formation"`
(`{"siri-et": "â€¦", "formation": "â€¦"}`), or set `KANTE_OTD_FORMATION_KEY`. Without it `GetFormation` answers FAILED_PRECONDITION,
and the view lays the train over the timetable's sectors (coaches without classes) and leads the way to its
**nearest door** instead of a coach of your class (below).

The page never asks the service itself: it asks the engine, and transport.opendata.ch's `/v1/formation` where the
engine has none (above). To try the engine's on your own machine, run an engine with the key (`kanteUrl` in
`config.js`). (A `formationKey` in `config.js`, with which the page asked the service itself, was
removed in December 2026.)

The service has today and up to three days ahead (the stop-based view: today).

### Measurement: the engine against transport.opendata.ch

`tools/formation_parity.mts` takes today's trains of the railways the service has from transport.opendata.ch's
station boards (those leaving from 90 minutes ago to two hours ahead, whose formation it has fetched by then) and asks
for each, one right after the other, `/v1/formation` and the engine's `GetFormation`. A **miss** is a train
`/v1/formation` has coaches for and the engine has none. At both ends of the train both are read as the app reads them
and compared. `--engine http://127.0.0.1:<port>` measures an engine not deployed yet (on its host; no key needed
by the tool).

9 December 2026, 17:30–19:30, the public engine before the stop-based fallback: **2,173 trains, 181 misses (8.3 %)**,
and no train the engine had and transport.opendata.ch had not.

| Railway | Trains | Misses |
| --- | ---: | ---: |
| SBB | 1,117 | 61 (5 %) |
| BLS | 329 | 7 |
| Thurbo | 217 | 5 |
| RhB | 141 | 1 |
| SOB | 128 | 66 (52 %) |
| zb | 83 | 4 |
| TPF | 62 | 28 (45 %) |
| SZU | 46 | 9 |
| transN, MBC | 50 | — (neither has coaches) |

Every miss is a train `formations_full` answers with 400 and `formations_stop_based` (transport.opendata.ch's
source) has: the stop-based fallback asks exactly that, with the same key, so it closes them; to be confirmed on the
host once deployed (`--engine`). The coaches at both ends (3,884 ends of trains both had): the same number of coaches at 91.0 %, the same
classes in order at 84.3 %. Thurbo's agreed at 27 %: two errors of the app's reading of `formations_full`
(`parseFormation`), not of the service. The parts of a GTW unit (cab coaches, power module, middle coach) all carry
the unit's EVN, by which the app told vehicles apart, so a six-coach train was two; they are now told apart by type
and place. And a vehicle's list of stops can run past its own part of the journey (`fromStop`…`toStop`), so where a
second part ran its coaches were counted twice (SBB S 19262, BLS S 15463); a vehicle is now at a stop only within
its part. With both fixed, another 343 trains that evening (7 more misses, all SBB): **the same number of coaches at
99.1 % of 670 ends** (Thurbo 32 of 32), the same classes in order at 94.6 %, the same sectors at 97.6 %. Where the
classes differ the two views classify a coach differently: a coach `formations_full` gives seats of both classes is
a 1st class one in the short string (SBB) or the other way round (zb, RhB), and the short string writes some
multiple units' coaches as classless `K` (the cookbook: units without 1st class in the middle) where the full view
has 2nd class seats. Neither is a coach lost.

**Not yet in the engine: "not published yet".** transport.opendata.ch answers `pending` with `availableFrom` for a
train it has not fetched yet (it fetches each three hours before the train starts); the engine answers "no formation"
and asks again after ten minutes. When the engine has none, the app still asks `/v1/formation`, which is where that
hint comes from. Before the fallback goes, the engine needs to say so too (it knows the train's start from its
timetable), measured against when `formations_full` and `formations_stop_based` begin to answer for a train, which
needs the key.


## Code

| File | Does |
| --- | --- |
| `src/train-formation.ts` | loads the formation and the forecast, reads the formation's answer, picks the coaches for your class |
| `src/coach-plan.ts` | the coach for the whole ride: the walks to and from its doors at both ends |
| `src/station-route.ts` | `{ stop: { at } }`: the router's endpoint at a point of a platform (a coach door) |
| `src/train-layout.ts` | lays the coaches along the platform's track of the station model; a tram or bus at its stop |
| `src/station3d-solid.ts` | draws the hologram, the boarding zone and the labels (`setTrain`) |
| `src/station-view.ts` | the card, your class, aims the walk at the sector |
| `src/app/sheet-content.ts` | `s3Plan()` hands the vehicles of the rides before and after the walk to the view, with both ends of each ride |
| `tools/formation_parity.mts` | the engine against transport.opendata.ch's `/v1/formation`, train by train (below) |
| `tools/test_train_formation.mts`, `tools/test_coach_plan.mts` | tests (made-up answers in the service's shape, read into the engine's `Formation` by `tools/formation-answer.mts` as `formation.rs` reads them; real station models) |

`station3d-solid.html?key=bern&from=entrance:Bahnhofplatz%20(main%20hall)&to=stop:8507000:7&train=demo` shows a
made-up IC 2000 at Bern platform 7 (`&train=sectors&sectors=A-C`: the timetable's sectors alone; `&step=last`: the
last step, close up).
