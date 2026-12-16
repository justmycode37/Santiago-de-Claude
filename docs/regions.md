# Regions: Switzerland, Germany and Austria

The planner covers Switzerland with Liechtenstein, Germany and Austria. Each is a **region** of the engine: a line
in the region table (`kante/engine/crates/core/src/region.rs`) that names its feeds,
stop registries, live sources, maps, address registers, terrain, credits and the features it can have. An engine is
built for any selection of them (`kante build --regions ch,de,at`; how: [kante/docs/BUILD.md](../kante/docs/BUILD.md));
Switzerland alone stays a configuration of its own and answers as it always did.

The engine says in `GetMeta` which regions it covers and what each has ([engine-contract.md](engine-contract.md),
"Regions in `GetMeta`"). The app hides what a region lacks; nothing is assumed from the country.

## What each region has

| Feature | Switzerland | Germany | Austria |
|---|---|---|---|
| Timetable | opentransportdata.swiss GTFS + ATLAS | DELFI GTFS + zHV | Mobilitätsverbünde Österreich (account needed) |
| Live data | SIRI-ET, GTFS-RT (key) | DELFI GTFS-RT through MOTIS (no key) | none open |
| Platforms | ATLAS, every quay | zHV quays, the feed's platform codes | the national sets' quays, ÖBB-Infrastruktur's tracks |
| Coach order | yes | no | no |
| Occupancy | forecast of SBB, BLS, SOB, Thurbo, zb | MVV's regional buses (what was counted over a year) | no |
| Fare per journey | transport.opendata.ch | inside MVV's network (Munich) | no |
| Walks, doors | OpenStreetMap + swisstopo's register | OpenStreetMap + 15 states' house coordinates | OpenStreetMap + BEV's register |
| Hills | swissALTIRegio | Mapterhorn | Mapterhorn |
| Search | map, register, localities, swissNAMES3D | map, registers | map, register |
| Public and school holidays | OpenHolidays by canton (and Liechtenstein) | OpenHolidays by state | OpenHolidays by state |

Germany and Austria publish no coach order and no occupancy forecast of their trains in the open, so those regions
do not list `formation`; Germany lists `occupancy` while MVV's bus loads are loaded (below), and `fare` while MVV's
zones are; Austria lists neither. ÖBB's coach order exists only on an unofficial web
backend (`live.oebb.at`); the app does not use it, since it is no open interface. DB's coach order and occupancy are
not reachable (bahn.de blocks automated clients; DB's API marketplace needs an account).

## Germany

- **Timetable**: DELFI's national GTFS (`raw/de/gtfs/delfi.zip`, about 670 MB, a new file about weekly, each valid
  for about four months), through opendata-oepnv.de's sharing link, no login, CC BY 4.0. In December 2026: 3.64
  million trips, 549,000 stop rows, 76 million stop times, 1,211 agencies. Stops are named by DHID
  (`de:06412:10:20:1`: quay 1 of area 20 of station `de:06412:10`); only 1.7 % of called stops name a parent, so
  the engine groups stops into stations by the first three DHID fields. About 400,000 of 500,000 called stops are
  station-level ids or have no platform code (Frankfurt (Main) Hbf is one station-level stop for every train), so
  many German calls show no platform. DELFI also carries Swiss and Austrian runs; the join takes care of them
  ([kante/docs/JOIN.md](../kante/docs/JOIN.md)).
- **Stops and platforms**: zHV, Germany's central stop register (`raw/de/registry/zhv.zip`, daily, CC BY): 546,000
  quays with their own positions. It places 86 % of DELFI's called stops exactly (median 0 m) and names the track
  where the feed's platform codes are not what the signs say.
- **Station numbers**: the stations' EVA numbers, which the ticket links take ("Station numbers" below), from DB
  InfraGO's OpenStation NeTEx (`raw/de/registry/openstation.xml.gz`, `bahnhof.de/daten/netex`, daily, 19 MB gzip,
  CC0, no account; about 5,700 DB stations by DHID), then from Wikidata (`raw/de/registry/ibnr.tsv`).
- **Live data**: DELFI's GTFS-RT through the MOTIS mirror `germany.motis-project.org/gtfsrt` (CC BY-SA 4.0, no
  key; polled every 60 s at most, 1,800 times a day). 99.6 % of its trip ids match DELFI's static feed. The
  official feed (Mobilithek) needs a subscription. `KANTE_RT_DELFI=0` switches it off, `KANTE_RT_DELFI_URL` and
  `KANTE_RT_DELFI_FILE` point it elsewhere.
- **Line colours**: Träwelling's `line-colors.csv` (`raw/de/colours/line-colors.csv`, from
  github.com/Traewelling/line-colors, CC0, 0.6 MB), keyed by DELFI's agency id and the line's name, for the lines
  DELFI does not colour: 7,209 lines beside DELFI's own 804 in December 2026 ([line-colours.md](line-colours.md)).
- **Guaranteed connections**: DELFI's `transfers.txt` type 1 rows (21,424: 18,851 between two stops, 2,573 between
  two lines) are read as every feed's are ([kante/docs/JOIN.md](../kante/docs/JOIN.md), "Guaranteed
  connections"); 22 of them have a more specific type 2 or 3 row of the feed that speaks against them for some pairs
  of vehicles (counted, the guarantee kept).
- **Map**: Geofabrik's `germany-latest.osm.pbf` (about 4.9 GB), whole.
- **Addresses**: the states' house coordinates (Hauskoordinaten) where they are open: 15 of 16 states, 19.0 million
  addresses (`raw/de/register/<state>.zip`, read by `kante_link::register_de`). Lower Saxony and Thuringia give theirs
  as INSPIRE addresses. Thuringia's is a file (`geoproxy.geoportal-th.de`): 557,442 addresses, and 66,360 more without
  a position, not read; the state's download portal answers automated clients with a bot check and is not used. Lower
  Saxony's is a WFS that pages nothing, read in square tiles by the fetch: 2,646,097 addresses, in about three hours
  (the service now and then holds a request for minutes); 99 more point at a street name the service does not have. Bavaria publishes none: there the engine has OpenStreetMap's
  addresses and mapped entrances only. Only quality A and B rows are read: quality C is the cadastre's internal
  numbering (Baden-Württemberg writes eight-digit numbers made of the coordinates there), not an address. A
  sub-number after a slash, a fraction or a bracket stays apart from the number; letters stay joined ("16a"). Eight
  states give no postcode (BW, HE, MV, NI, NW, RP, ST, TH): the search takes it from the same address on the map (same
  street and number, within 50 m), where there is one. MV and NW abbreviate "Str."; MV, SH and ST add a title to the
  municipality ("Kiel, Landeshauptstadt"): the search normalises both.
- **Terrain**: Mapterhorn's Terrarium tiles (`download.mapterhorn.com/planet.pmtiles`, zoom 12, about 13 m a pixel,
  built from the states' 1 m models). Checked against NRW's 1 m model: 0.4 m height error, about 1 % grade error.
  The build reads only the tiles the walks need and keeps their heights.

## Austria

- **Timetable**: Mobilitätsverbünde Österreich publishes the whole country in nine GTFS sets and a stop register,
  behind a free account that has accepted the portal's data licence (`data.mobilitaetsverbuende.at`): the railways'
  set (`mvo-rail`: ÖBB, WESTbahn, Raaberbahn, Montafonerbahn and foreign railways' trains in Austria, every train
  with its number), the eight associations' sets (`mvo-vor`, `-stmk`, `-sbg`, `-ktn`, `-ooe`, `-tirol`, `-vbg`,
  `-linz`) and the stop register (`mvo-stops`, 39,917 stations). Ids are IFOPT (`at:49:1349:0:4`), the same quay
  under the same id in every set. None of them is required: the timetable is made of those the host has. The
  account lives on the host only ([kante/docs/BUILD.md](../kante/docs/BUILD.md), "Fetching").
- ÖBB's own open GTFS is **not used**: ÖBB published none for 2027. Wiener Linien's own GTFS
  (`raw/at/colours/wienerlinien.zip`, CC BY 4.0, 36 MB, no account) is read for its lines' colours alone (its
  `routes.txt`, by operator and line: 173 of Vienna's lines in December 2026, which the Eastern Region's set
  mostly leaves uncoloured); its journeys are in the Eastern Region's set, which also has the platforms, floors and
  names it lacks.
- **Guaranteed connections**: the sets' `transfers.txt` type 1 rows, all between two trips (the Eastern Region's
  115,986, Styria's 157,292, Upper Austria's 9,304, …), read as every feed's are.
- **Tracks and change times at ÖBB's stations**: ÖBB-Infrastruktur's NeTEx (`raw/at/registry/oebb-infra.zip`,
  data.oebb.at, the data set of EU regulation 2024/490, CC BY 3.0 AT, a file a timetable year, 0.5 MB; read by
  `kante_gtfs`'s `infra`). Its service frame names the track of 2,191 platform edges under the quay ids the sets
  use ("Absdorf-Hippersdorf G2"), and the least change time between two of them (2,422, ÖBB's network statement).
  Both are applied once the sets are one timetable, to the stops a train of any set calls at: the track is the
  quay's label, over the set's own code, as zHV's tracks are in Germany. In December 2026 that is 2,002 stops
  (1,448 had no label; at the railways' set's quays, which carry about half of its calls, a track was known at
  32 % of them before, about 80 % with it); 16 disagree with the set's code ("g1", "A", and a few real ones),
  counted in the import's report. The 12 stops under a track's id where only buses call (such as Ternitz's bus
  bays) keep their own. Its change times are the official ones of those stops, over the sets' own (`transfers.txt`
  type 2), longer or shorter: 3,834 between two stops, 1,386 of them over a set's own (844 longer, 468 equal, 74
  shorter); where two of its connections give a pair different times (2 do), the longer counts. The router times a
  change by the walk, as everywhere; the official time is what the journey says about a tight change and the change
  time of a stop that stands for a whole station (kante/docs/JOIN.md). The fetch takes the newest file the data
  set's page links (each year's has an address of its own). The file
  holds for one timetable year: one that holds for none of the timetable's days is not read, one that has run out
  is said. Its site frame (step-free use of stations and platforms, lifts, ticket offices, car parks) is not read:
  ÖBB's step-free access is using the platform on one's own, not boarding the vehicle that the app's "step-free
  boarding" says, and the engine has no station facilities for any country.
- **Live data**: none open for the country (Wiener Linien has per-stop departures for Vienna, Styria a regional bus
  feed; neither is read).
- **Platforms**: the sets' own quays, at the register's places; their tracks at ÖBB's stations from
  ÖBB-Infrastruktur (above). Elsewhere a track is what the sets name.
- **Station numbers**: the register's own (`extids_obb` of its quays: ÖBB's numbers of a stop, an EVA number only
  where it is one of Austria's, 81…; at 172 stations, not Wien Hbf), then Wikidata (`raw/at/registry/ibnr.tsv`).
- **Map**: Geofabrik's `austria-latest.osm.pbf` (about 820 MB).
- **Addresses**: BEV's address register (`data.bev.gv.at`, 2.5 million addresses, CC BY 4.0, updated April and
  October; positions in MGI Gauss–Krüger, converted in `kante_core::proj`).
- **Terrain**: Mapterhorn, as Germany's (built from BEV's and the states' models; 1.2–1.6 m error in Innsbruck and
  Salzburg against BEV's 5 m model).

## Station numbers

Ticket and timetable links need a station's EVA number (IBNR), not its UIC number, and the two differ: Frankfurt
(Main) Hbf is EVA 8000105 and UIC 8011068, Wien Hbf EVA 8103000 and UIC 8101003 (in Wikidata P954, not P722; in
OpenStreetMap `ref:ibnr`, not `uic_ref`). A Swiss station's number is in its id (its SLOID). A German or
Austrian one's is not: the timetable step gives the stations their numbers from the region's station registries, in
the region table's order, the first that has one giving it (`kante_gtfs`'s `numbers`); a number is one of the
station's own country (80 Germany, 81 Austria) and is given to one station only. The last of them is Wikidata's
IBNR of the country's railway stations and stops, not its tram and bus stops (`kante/scripts/wikidata.py ibnr`,
one query to query.wikidata.org), matched to a station with tracks within 300 m whose name has the same words
("Linz Hauptbahnhof" and "Linz/Donau Hbf"), and to no other; where entries with different numbers fit one
station, the nearest gives it. The engine sends the number with a quay (`Quay.station_number`) where the station's
id does not say it.

OpenStation also has platform lengths, heights and accessibility; none is read, since the app shows no such fact
for Swiss quays but step-free boarding, and OpenStation's `LevelAccessIntoVehicle` is never true (its
`StepFreeAccess` is per station: getting to the platforms, not into the train).

## Public and school holidays

Opening hours say `PH off` or `SH Mo-Fr 09:00-12:00`; which days are public or school holidays depends on where the
place is. One rule for all three
countries:

- **Days**: OpenHolidays' calendars ([openholidaysapi.data](https://github.com/openpotato/openholidaysapi.data), ODbL;
  each region's `calendar` in the table, `raw/calendar/openholidays` for Switzerland and Liechtenstein and
  `raw/<region>/calendar/openholidays` for the others, fetched by `kante/scripts/fetch/calendar.sh`, the project's
  main branch with its commit in `SOURCE`). Public and school holidays; days of other types (optional days off, bank
  holidays) are not holidays here.
- **Areas**: a German or Austrian state, a Swiss canton, or a country without either (Liechtenstein). A day holds in
  the whole area (a row for the state, or for the whole country), or in part of it ("some": a row for some of its
  municipalities or districts, a half day, a school holiday of some school types only).
- **Where**: the areas' boundaries from the region's own map extract (the administrative relation with the area's
  ISO 3166-2 code, `ISO3166-1` for a country; `kante_osm::boundaries`), drawn on a grid of 0.01° cells (about a
  kilometre) by the `holidays` step of `kante build` (`holidays.bin`). A cell on a border is in both areas.
- **At a place** (`src/holidays.ts`, asked by `src/opening-hours.ts` at the place's position): "all" when the day is a
  holiday in the whole of each of its cell's areas, "some" when in one of them or in part of one, none otherwise. A
  place in no area (abroad, Lake Constance), or no place, may be in any area. Until the app has the holidays
  (`GetHolidays`, asked once the meta lists `holidays`; a year back and two ahead) every day is "some": a place
  whose holiday hours differ from the week's is then not said to be open or closed. School holidays (`SH`) are read
  the same way, with the area's school days; a day that may be both, where both name hours of their own, is not said.

A row whose days cannot be read is left out and named in the build's log. Two errors in the data in December 2026
(to be reported upstream): Vaud's Lundi du Jeûne 2026 is on Sunday 20 September (it is Monday 21 September), and Zug's
spring holidays 2029 start on "2029-04-4" (left out).

Switzerland had its own rules in the app before (national days "all", every cantonal day "some", Easter and Whit
Sunday "some"). By canton the answer is now the canton's: Berchtoldstag, Good Friday, Easter and Whit Monday,
Labour Day, 26 December and the like are "all" where they are holidays and none elsewhere; Easter and Whit Sunday
are none (Sundays anyway); some municipalities' patron saints' days in Schwyz, Solothurn and Obwalden are new
("some"). Liechtenstein has its own days (no 1 August; 8 September).

## Occupancy of MVV's buses

MVV publishes how full its regional buses were ("MVV Regionalbus Verkehr Auslastung", CC BY 4.0, on
opendata-oepnv.de): for each counted bus of a year (2025's file: 202 lines, 184,738 rows), its load between two
stops in four levels, by day type (`MFS` Monday to Friday in school time, `MFF` in the school holidays, `Sa`, `So`
for Sundays and public holidays). `kante/scripts/fetch/de.sh` fetches it into `raw/de/occupancy/mvv-regionalbus`
with `SOURCE`; the running engine reads it (region table `occupancy`, format `mvv-load`;
`kante/engine/crates/server/src/occupancy.rs`) and reads it again when it changes.

A bus of the timetable takes the load of the row of its line at the station it leaves (the row's `Global ID` as the
timetable's station key), on its day type, leaving within two minutes of the row, a row to the same next stop first.
The day type comes from the holidays where the bus leaves (`holidays.bin`: public holidays make it `So`, school
holidays `MFF`); without the holidays, or on a day that is a holiday in part of the station's area only, the bus has
no load. The four levels are the API's 1, 2, 3 and 3, in second class (first class 0: not known), so the app shows
one level, no class. Rows without a load (3,665) or a next stop (8,910, the last stop) are left out: 172,163 rows.

Against DELFI's timetable of 2026-11-28 to 2027-03-31 (one day of each type: 12 January, 9 February, 16 and 17
January 2027), **81.5 %** of the rows find their bus (station, line, day type, two minutes): 82.6 % of `MFS`, 82.7 %
of `MFF`, 75.3 % of `Sa`, 78.5 % of `So`; 78.7 % when the next stop must match too. Every one of the 202 lines is in
the timetable. The other way, of the timetable's departures of those lines between the file's stations, 22.7 % have a
row: the file holds the buses that were counted (line 210 on a school day: 1,867 rows against 3,046 departures at its
stations in the timetable), so most buses have no load. The loads are last year's, of a timetable since changed;
they say how full that bus usually is, not a forecast of the day.

## Ticket shops

The ticket button links the shop of the country the journey starts in (`src/ticket-links.ts`; the country is
`countryOf()` of the start's station id). Formats checked in a real browser on 14 Dec 2026; both shops block
automated browsers, so the tests check the links' form only.

- Switzerland and Liechtenstein: sbb.ch for this connection when both ends have a seven-digit UIC number (German and
  Austrian stations can have one too), else sbb.ch's start page.
- Germany: `bahn.de/buchung/fahrplan/suche#…` with both ends' EVA numbers (`soid`/`zoid` as `A=1@L=<EVA>@`; a
  station's number is its id's, else the one the engine sends with its quay: "Station numbers" above); names alone
  find nothing, so without numbers the link is bahn.de's empty search.
- Austria: `shop.oebbtickets.at/de/ticket?stationOrigEva=…&stationDestEva=…&outwardDateTime=…`, or by names
  (`stationOrigName`, `stationDestName`), which also works.
- Any other start (the Swiss timetable's Milano Centrale, Paris): sbb.ch, as before.

The button names the shop ("Ticket · bahn.de", "Ticket · ÖBB"). Regional shops (MVV, VBB, …) are not linked.

## Fares and passes

A region's fare comes from one of two kinds of source, its `fare_networks` in the region table
(`kante_core::region::FareNetwork`):

- **An outside service** the app asks: Switzerland's, transport.opendata.ch (`/v1/fare`, for what sbb.ch's ticket
  link sells; `src/app/journey-actions.ts`). The engine has no part in it; the region lists `fare` always.
- **A tariff of zones** the engine prices (`GetFare`; [engine-contract.md](engine-contract.md), "Fares"). One so far,
  MVV's, Munich's network:
  - **Zones**: MVV's stops with their zones (`Haltestellen_Tarifzonen_s26.csv`, 9,627 stops, zones M and 1–12, 1,005
    of them on the border of M and 1), fetched by `kante/scripts/fetch/de.sh` into `raw/de/fares/mvv` with
    `SOURCE` (the file, its date, the day it was taken), read by the `fares` step into `fares.bin`, joined to the
    timetable's stations by their DHID (three fields, `de:09162:6`). 8,775 of its stops are in DELFI; of DELFI's
    stations in the 18 districts wholly inside the network, 90 to 99.5 % have a zone (December 2026).
  - **Stations the file lacks**: of the 9,334 stations DELFI serves in the file's municipalities (by zHV's
    municipality codes), 560 are not in it (0.73 % of their calls). Nearly all are in municipalities the file has
    only a few stops of, at the network's edge (Aichach 58, Seeon-Seebruck 32, Schierling 31, …), whose other stops
    are other networks' and have no MVV zone: no price there, the reason being "no zone for …". The tariff says one
    area's zone as a whole: "Tarifzone M für das Stadtgebiet von München" (MVV-Gemeinschaftstarif, Teil B 1.2 (1)),
    the stations of DHID district 09162 (in zHV exactly the municipality's). A station of it the file lacks (7, such
    as Carl-Wery-Straße and Brienner Straße) is in M and may be on the border of M and 1, as 471 of the city's 1,151
    in the file are: a journey through it is priced where both give the same ticket (Marienplatz to Ottobrunn is M
    either way), and otherwise has no price, saying so (`ZoneArea` in the region table). A zone by the municipality's
    other stops, or by a stop of the same name, was measured and not taken: the tariff does not give zones by
    municipality, and the 8 names that match are other stops.
  - **Counting**: a ticket pays every ring from the innermost to the outermost one the journey's calls are in (from
    boarding to getting off, every ride), each once; a stop on a border counts in whichever ring is cheaper; M counts
    as two zones, and zone 1 alone as two (the lists price it with M). Zone 3 to zone 3 through the city is M–3.
  - **Prices**: MVV publishes none to read: `region.rs` has its single-ticket prices ("Einzelfahrt Erwachsene")
    entered by hand from its price lists, with their dates (from 1 January 2026, Stand 08.05.2026; from 1 January
    2027, Stand 18.09.2026: 2.70 for one zone to 29.40 for fourteen and more), and how long a ticket holds (two hours
    for M or two zones, three from three zones, five from seven). A journey is priced by the list of the day it
    starts, and not at all when it is longer than its ticket holds. Add a list when MVV publishes one.
  - **Trips**: S-Bahn, U-Bahn, trams, buses, on-demand buses and regional trains; not long-distance trains (route
    types 101–105; ICE, IC, EC, EN, NJ, RJ, RJX, FLX, …) or coaches (200–209). A journey is priced only whole: every
    ride on such a trip and every station with a zone.
  - **Short trip** ("Kurzstrecke", 2.10 in both lists): at most 4 stops after boarding, every ride's together, at
    most 2 of them by S-Bahn, U-Bahn, regional train or ExpressBus (its lines are named "X…"), within an hour; and,
    outside Munich, one bus ride (not an ExpressBus) that stays in one municipality (the zone file's
    `Gemeindegebiet`), whatever its stops. Where a journey is one, its fare is the cheaper of the short trip and the
    zones. The stops counted are the timetable's calls: a stop a train or an ExpressBus passes without calling is
    not in it, so a ride over such stops can be taken for a short trip when MVV would count it as longer. MVV allows
    changes on a town bus ride too; one ride only is taken for it here.
  - **Shown**: "€8.60 · MVV single ticket, zones M–2" or "€2.10 · MVV short trip", no Half Fare; a pass that covers
    the journey still comes first.

A journey whose rides are in regions of both kinds, or of none, has no price. Elsewhere in Germany and Austria no
machine-readable fare exists in the open (ÖBB's fare tables are PDFs by station name and route: not used).
`src/passes.ts` keeps a hand-made table of the passes
(Deutschlandticket, BahnCards, KlimaTicket Ö and the regional KlimaTickets, Vorteilscard), with the date it was last
checked (`PASS_PRICES_AS_OF`), from the operators' pages and the press. A journey shows whether a pass the traveller
holds covers it; no price for a single journey is invented. Update the table when the prices change.

## Licences and credits

`GetMeta.attribution` lists the credit lines of the regions the engine covers, each once, and each `Region` its own
(only feeds that are loaded are credited). The lines live in the region table:

| Source | Licence | Credit |
|---|---|---|
| DELFI GTFS, zHV | CC BY 4.0 | "Timetable: DELFI e.V.", "Stops and platforms: zHV, DELFI e.V." |
| DELFI GTFS-RT (MOTIS) | CC BY-SA 4.0 | "Real-time data: DELFI e.V." |
| Träwelling line colours | CC0 | "Line colours: Träwelling" (not required; given all the same) |
| Wiener Linien GTFS (line colours) | CC BY 4.0 | "Line colours of Vienna: Wiener Linien" |
| DB InfraGO OpenStation, Wikidata (station numbers) | CC0 | none asked |
| Mobilitätsverbünde Österreich (timetable, stops) | Datenlizenz MVO: commercial use, redistribution and change allowed | "Data source: Mobilitätsverbünde Österreich OG – data.mobilitaetsverbuende.at" (as the terms ask) |
| ÖBB-Infrastruktur NeTEx (tracks, change times) | CC BY 3.0 AT | "Data source: ÖBB-Infrastruktur AG" (the terms ask "Datenquelle: ÖBB-Infrastruktur AG", linked to infrastruktur.oebb.at) |
| German house coordinates | dl-de/by-2-0, CC BY 4.0 (Lower Saxony and Thuringia too), dl-de/zero-2-0 (NRW, Berlin) | the states' surveying offices, named in one line, with "LGLN (2026)" and "© GDI-Th" |
| BEV address register | CC BY 4.0 | "© BEV" |
| Mapterhorn terrain | the source models' licences | "Mapterhorn, from the states' terrain models" |
| OpenStreetMap (walks, base map abroad) | ODbL | "© OpenStreetMap contributors" |
| OpenHolidays (holidays), on OpenStreetMap's boundaries | ODbL | "Holidays: OpenHolidays, on © OpenStreetMap contributors' boundaries (ODbL)", every region's |
| MVV's regional buses, load between two stops ("MVV Regionalbus Verkehr Auslastung", 2025) | CC BY 4.0 | "Occupancy of regional buses: Münchner Verkehrs- und Tarifverbund GmbH (MVV), CC BY 4.0 (mvv-regionalbus-verkehr_2025_auslastung.csv, as of 2026-05-15, retrieved 2026-12-15)": the dates from `SOURCE`, while loaded |
| MVV's stops with their fare zones | CC BY (version not stated; the terms ask for MVV's name, the data's date and the day it was taken) | "Fare zones: Münchner Verkehrs- und Tarifverbund GmbH (MVV), CC BY (Haltestellen_Tarifzonen_s26.csv, as of 2026-04-28, retrieved 2026-12-15)": the dates from `SOURCE`, while loaded |

The base map beyond the border (OpenFreeMap) is credited by the app ([map-terrain.md](map-terrain.md), "Beyond the
border"). Every outside host the app, the engine and the builds reach is in
[external-services.md](external-services.md).

## Sources looked at and not used

- **gtfs.de**: DELFI's data stripped of DHIDs, platforms, transfers and colours.
- **ÖBB's open GTFS**, and **Wiener Linien's GTFS** for its journeys: see Austria above.
- **DB station data (RIS::Stations)**: paid; DB InfraGO's OpenStation (below) gives the EVA numbers in the open.
- **BEV's 5 m terrain model** and Copernicus GLO-30: Mapterhorn is one source for both countries and read in ranges
  (Copernicus is a surface model, with buildings and trees).
- **basemap.de and basemap.at**: German-only or Austrian-only, other schemas than swisstopo's; see
  [map-terrain.md](map-terrain.md), "Beyond the border".
- **Eurostat GISCO's NUTS boundaries** (for the holidays' areas): not open for commercial use ("the data will not be
  used for commercial purposes", © EuroGeographics); the areas come from OpenStreetMap's boundaries instead.

## Open sources found, not read yet

Checked in December 2026: each downloads without an account, under the licence named. None is read by the build.

| Source | Gives | Licence | Joins on |
|---|---|---|---|
| DB InfraGO SIRI-FM (`bahnhof.de/daten/siri-lite/fm.xml`) | live state of 3,148 lifts and escalators | CC0 | station EVA |
| ÖBB Relationspreise (`data.oebb.at`, PDF tables, 1–2 GB) | ÖBB standard single-journey fares between station pairs | CC BY 4.0 | station name |

Already on disk and not read: DELFI's `pathways.txt` and `wheelchair_boarding`.

Need an account, a contract or accepted terms (the owner's decision, not taken): VAO (Austria's only nationwide live
data and platforms), DB OpenBoards (German platforms per train; terms
forbid commercial redistribution), DB's GTFS data streams (by request), DB RIS::Transports (coach order and
occupancy; railway undertakings only), VBB's and HVV's fare APIs (free key; HVV's terms allow free apps only), and
Bavaria's addresses (only inside the 135 GB LoD2 building models). The Styrian buses' GTFS-RT feeds
(`efa.verbundlinie.at`) state no licence.
