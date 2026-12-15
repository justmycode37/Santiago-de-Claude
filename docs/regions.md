# Regions: Switzerland, Germany and Austria

The planner covers Switzerland with Liechtenstein, Germany and Austria. Each is a **region** of the engine: a line
in the region table (`kante/engine/crates/core/src/region.rs` and `region/{ch,de,at}.rs`) that names its feeds,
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
| Platforms | ATLAS, every quay | zHV quays, the feed's platform codes | the national sets' quays |
| Coach order, occupancy, fare per journey | yes | no | no |
| Walks, doors | OpenStreetMap + swisstopo's register | OpenStreetMap + 13 states' house coordinates | OpenStreetMap + BEV's register |
| Hills | swissALTIRegio | Mapterhorn | Mapterhorn |
| Search | map, register, localities, swissNAMES3D | map, registers | map, register |

Germany and Austria publish no coach order, no occupancy forecast and no fare for a single journey in the open, so
those regions do not list `formation`, `occupancy` or `fare`. ÖBB's coach order exists only on an unofficial web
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
- **Addresses**: the states' house coordinates (Hauskoordinaten) where they are open: 13 of 16 states, 16.1 million
  addresses (`raw/de/register/<state>.zip`, read by `kante_link::register_de`). Bavaria and Lower Saxony publish none;
  Thuringia's portal answers automated clients with a bot challenge. In those three the engine has OpenStreetMap's
  addresses and mapped entrances only. Only quality A and B rows are read: quality C is the cadastre's internal
  numbering (Baden-Württemberg writes eight-digit numbers made of the coordinates there), not an address. A
  sub-number after a slash, a fraction or a bracket stays apart from the number; letters stay joined ("16a"). Six
  states give no postcode (BW, HE, MV, NW, RP, ST): the search takes it from a matching map point. MV and NW
  abbreviate "Str."; MV, SH and ST add a title to the municipality ("Kiel, Landeshauptstadt"): the search normalises
  both.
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
- **Live data**: none open for the country (Wiener Linien has per-stop departures for Vienna, Styria a regional bus
  feed; neither is read).
- **Platforms**: the sets' own quays, at the register's places. Austria's railways' set names a track at only about a
  third of its calls; no other source has them.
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

## Public holidays

Opening hours say `PH off`; which days are public holidays depends on where the place is (`src/holidays.ts`, asked by
`src/opening-hours.ts` at the place's position).

- Switzerland: national days are "all", cantonal ones "some" (the text then says "may differ on holidays").
- Austria: national holidays only. The states' patron saints' days are school holidays, not days shops close.
- Germany: national days plus each state's own (`DE_STATES`). Days kept in parts of a state only (Corpus Christi in
  parts of Saxony and Thuringia, Assumption in Bavaria's Catholic towns, Augsburg's Peace Festival) count as "some".

The app has no state boundaries. `src/holiday-grid-data.ts` (4.6 kB, loaded only when Germany or Austria is
covered) is a grid of 0.1° cells over the three countries, made by `tools/build_holiday_grid.py` from the feeds'
stops: a German DHID carries its municipality key, whose first two digits are the state. A cell keeps every state
with at least two stops in it; a day is "all" only if it is a holiday in every one of them. An empty cell takes its
neighbours' codes (up to two cells away), else every code. Cells shared with another country count that side as
having no holidays. Rebuild it when the feeds change much (the script's docstring has the command).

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

No machine-readable fare data exists for either country. `src/passes.ts` keeps a hand-made table of the passes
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
| German house coordinates | dl-de/by-2-0, CC BY 4.0, dl-de/zero-2-0 (NRW, Berlin) | the states' surveying offices, named in one line |
| BEV address register | CC BY 4.0 | "© BEV" |
| Mapterhorn terrain | the source models' licences | "Mapterhorn, from the states' terrain models" |
| OpenStreetMap (walks, base map abroad) | ODbL | "© OpenStreetMap contributors" |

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

## Open sources found, not read yet

Checked in December 2026: each downloads without an account, under the licence named. None is read by the build.

| Source | Gives | Licence | Joins on |
|---|---|---|---|
| DB InfraGO SIRI-FM (`bahnhof.de/daten/siri-lite/fm.xml`) | live state of 3,148 lifts and escalators | CC0 | station EVA |
| OpenHolidays data, Eurostat GISCO NUTS | school and public holidays for all three countries, and their areas | ODbL, CC BY 4.0 | region code |
| Thuringia INSPIRE addresses (`geoproxy.geoportal-th.de`, ZIP, about 611,000) | house coordinates | CC BY 4.0 | — |
| Lower Saxony INSPIRE addresses (WFS, 2,646,196, read in tiles) | house coordinates | CC BY 4.0 | — |
| MVV `Haltestellen_Tarifzonen_s26.csv` | MVV fare zone of every stop: a single-journey fare inside Munich's network | CC BY | DHID |
| ÖBB Relationspreise (`data.oebb.at`, PDF tables, 1–2 GB) | ÖBB standard single-journey fares between station pairs | CC BY 4.0 | station name |
| MVV Regionalbus occupancy (`api.opendata-oepnv.de`, yearly CSV) | occupancy forecast per stop pair, regional buses only | CC BY 4.0 | DHID, line, time |

Already on disk and not read: DELFI's `pathways.txt` and `wheelchair_boarding`.

Need an account, a contract or accepted terms (the owner's decision, not taken): VAO (Austria's only nationwide live
data and platforms), ÖBB Infrastruktur's NeTEx (terms checkbox), DB OpenBoards (German platforms per train; terms
forbid commercial redistribution), DB's GTFS data streams (by request), DB RIS::Transports (coach order and
occupancy; railway undertakings only), VBB's and HVV's fare APIs (free key; HVV's terms allow free apps only), and
Bavaria's addresses (only inside the 135 GB LoD2 building models). The Styrian buses' GTFS-RT feeds
(`efa.verbundlinie.at`) state no licence.
