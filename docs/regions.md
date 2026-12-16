# Regions: Switzerland, Germany and Austria

The planner covers Switzerland (with Liechtenstein), Germany, and Austria. Each is a **region** in
`kante/engine/crates/core/src/region.rs` naming its feeds, stop registries, live sources, maps, address registers,
terrain, credits, and features (`kante build --regions ch,de,at`; see [kante/docs/BUILD.md](../kante/docs/BUILD.md)).
Switzerland alone remains a standalone configuration answering as before. `GetMeta` reports active regions and
features ([engine-contract.md](engine-contract.md)); the app hides anything a region lacks.

## What each region has

| Feature | Switzerland | Germany | Austria |
|---|---|---|---|
| Timetable | opentransportdata.swiss GTFS + ATLAS | DELFI GTFS + zHV | Mobilitätsverbünde Österreich (account needed) |
| Live data | SIRI-ET, GTFS-RT (key) | DELFI GTFS-RT via MOTIS (no key) | none open |
| Platforms | ATLAS, every quay | zHV quays, feed platform codes | national sets' quays, ÖBB-Infrastruktur tracks |
| Coach order | yes | no | no |
| Occupancy | SBB, BLS, SOB, Thurbo, zb forecast | MVV regional buses (historical counts) | no |
| Fare per journey | transport.opendata.ch | inside MVV network (Munich) | no |
| Walks, doors | OSM + swisstopo register | OSM + 15 states' house coordinates | OSM + BEV register |
| Hills | swissALTIRegio | Mapterhorn | Mapterhorn |
| Search | map, register, localities, swissNAMES3D | map, registers | map, register |
| Public & school holidays | OpenHolidays by canton (+ LI) | OpenHolidays by state | OpenHolidays by state |

Germany and Austria have no open train coach order or train occupancy APIs (`live.oebb.at` is unofficial; bahn.de
blocks automated clients), so neither lists `formation`. Germany lists `occupancy` while MVV bus loads are loaded and
`fare` while MVV zones are loaded; Austria lists neither.

## Germany

- **Timetable & stops**: DELFI national GTFS (`raw/de/gtfs/delfi.zip`, weekly, CC BY 4.0 via opendata-oepnv.de) +
  zHV stop register (`raw/de/registry/zhv.zip`, daily, CC BY). Stops use DHID (`de:06412:10:20:1`) and are grouped
  into stations by their first three fields. Many DELFI stops are station-level without platform codes; zHV provides
  quay positions and track labels. Cross-border runs are joined in [kante/docs/JOIN.md](../kante/docs/JOIN.md).
- **Station numbers**: DB InfraGO OpenStation NeTEx (`raw/de/registry/openstation.xml.gz`, `bahnhof.de/daten/netex`,
  CC0) matched by DHID, then Wikidata IBNR (`raw/de/registry/ibnr.tsv`, CC0).
- **Live data**: DELFI GTFS-RT via MOTIS (`germany.motis-project.org/gtfsrt`, CC BY-SA 4.0, no key, polled <= 60 s).
  Env overrides: `KANTE_RT_DELFI=0`, `KANTE_RT_DELFI_URL`, `KANTE_RT_DELFI_FILE`.
- **Line colours & guarantees**: Träwelling `line-colors.csv` (`raw/de/colours/line-colors.csv`, CC0;
  [line-colours.md](line-colours.md)); DELFI `transfers.txt` type 1 rows read as guaranteed connections.
- **Map, addresses & terrain**: Geofabrik `germany-latest.osm.pbf`; 15 of 16 states' house coordinates
  (`raw/de/register/<state>.zip`, `kante_link::register_de`, quality A/B only; NI via unpaged INSPIRE WFS, TH via
  INSPIRE file; Bavaria publishes none, using OSM only; missing postcodes in 8 states filled from OSM within 50 m;
  `"Str."` and municipal titles normalised in search); Mapterhorn Terrarium PMTiles (`download.mapterhorn.com/planet.pmtiles`, z12).

## Austria

- **Timetable & stops**: Mobilitätsverbünde Österreich (`data.mobilitaetsverbuende.at`, free account + accepted
  licence, host credentials only): 9 GTFS sets (`mvo-rail` + 8 regional sets `vor`, `stmk`, `sbg`, `ktn`, `ooe`,
  `tirol`, `vbg`, `linz`) and stop register (`mvo-stops`), sharing IFOPT ids (`at:49:1349:0:4`). All present sets are
  combined; `transfers.txt` type 1 rows become guaranteed connections. ÖBB's own GTFS is unused (none for 2027); Wiener
  Linien's GTFS (`raw/at/colours/wienerlinien.zip`, CC BY 4.0) is read for Vienna line colours only.
- **Tracks & min change times**: ÖBB-Infrastruktur NeTEx (`raw/at/registry/oebb-infra.zip`, EU 2024/490, CC BY 3.0 AT,
  one file per timetable year; `kante_gtfs::infra`). Applied after the join to rail-served stops only (bus-only stops
  keep their own): overrides track labels and official min change times (`transfers.txt` type 2; longest wins on
  duplicates). Expired/out-of-range files are skipped/reported. Site frame (station facilities) is unused.
- **Live data, station numbers, map, addresses & terrain**: no open nationwide live feed; station EVA numbers from
  `mvo-stops` (`extids_obb`, 81-prefix only) then Wikidata (`raw/at/registry/ibnr.tsv`); Geofabrik
  `austria-latest.osm.pbf`; BEV address register (`data.bev.gv.at`, CC BY 4.0, MGI Gauss–Krüger via
  `kante_core::proj`); Mapterhorn PMTiles terrain.

## Station numbers

Ticket links require **EVA/IBNR** numbers (not UIC; e.g. Frankfurt Hbf is EVA 8000105 / UIC 8011068, Wien Hbf EVA
8103000 / UIC 8101003; Wikidata `P954`, OSM `ref:ibnr`). Swiss numbers live in the SLOID. For DE/AT, `kante_gtfs`
(`numbers`) assigns country-matched (80/81) unique numbers from region registries in order, ending with Wikidata IBNR
(`kante/scripts/wikidata.py ibnr`), matched by normalised station name within 300 m. Sent on `Quay.station_number`
where not already in `station_id`. OpenStation accessibility fields are unused (`LevelAccessIntoVehicle` is never set).

## Public and school holidays

One rule across all three countries (`raw/[<region>/]calendar/openholidays` fetched via `kante/scripts/fetch/lib.sh`
from `openpotato/openholidaysapi.data`, ODbL; `holidays` build step -> `holidays.bin`):
- **Areas & grid**: cantons, DE/AT states, or Liechtenstein (`ISO3166-2`/`ISO3166-1` OSM boundaries via
  `kante_osm::boundaries`) rasterised onto a 0.01° grid; border cells belong to both areas. Only public and school
  holidays are loaded (malformed rows skipped and logged).
- **Lookup (`src/holidays.ts`, `src/opening-hours.ts`)**: returns `'all'` (holiday across every area of the cell),
  `'some'` (partial/regional/some school types, off-grid, no coord, or before `GetHolidays` loads), or `''`. School
  holidays (`SH`) use the same logic; conflicting PH+SH days return uncertain. Replaces the old Swiss-only app rules.

## Occupancy of MVV's buses

MVV regional bus load counts (`raw/de/occupancy/mvv-regionalbus` + `SOURCE`, CC BY 4.0, `kante/scripts/fetch/de.sh`)
are loaded live by `kante-server` (`occupancy.rs`, format `mvv-load`, reloaded on change). Levels 1–4 map to API
second-class `1, 2, 3, 3` (first class `0`). Matched by line, station (`Global ID`), day type (`MFS`/`MFF`/`Sa`/`So`
from `holidays.bin`; none on partial holidays), and departure within 2 min (preferring same next stop). Represents
historical counts, not live forecasts.

## Ticket shops, fares and passes

- **Ticket links (`src/ticket-links.ts`)**: chosen by start station `countryOf()`:
  - **CH/LI (and unknown/other starts)**: `sbb.ch/en/offer` when both ends have 7-digit UICs, else start page.
  - **DE**: `bahn.de/buchung/fahrplan/suche#…` with both ends' EVA numbers (`soid`/`zoid` `A=1@L=<EVA>@`), else empty search.
  - **AT**: `shop.oebbtickets.at/de/ticket` with `stationOrigEva`/`stationDestEva` or station names (`stationOrigName`/`stationDestName`).
  - Button labels: `"Get ticket"` (exact sbb.ch) or `"Ticket(s) · <shop>"`. Regional shops are not linked.
- **Fares (`kante_core::region::FareNetwork`, `GetFare`)**:
  - **Outside service (CH)**: `transport.opendata.ch/v1/fare` (`src/app/journey-actions.ts`).
  - **Engine zone tariff (DE: MVV)**: `raw/de/fares/mvv` (`Haltestellen_Tarifzonen_s26.csv` + `SOURCE` -> `fares.bin`,
    joined by 3-field DHID; missing Munich district `09162` stops handled via `ZoneArea` M/M+1 when unambiguous).
    Counts contiguous rings innermost–outermost (border stops pick cheaper; M and zone 1 alone count as 2 zones).
    Hand-maintained adult single prices in `region.rs` (2026 & 2027 lists, validity 2/3/5 h). Covers S/U/tram/bus/RE/RB
    (excludes long-distance 101–105 & coaches 200–209). Short trip (*Kurzstrecke*, €2.10): <= 4 stops (<= 2 rail/ExpressBus `X…`)
    within 1 h, or 1 non-ExpressBus ride inside one non-Munich municipality; cheapest wins. Mixed-kind journeys have no price.
- **Passes (`src/passes.ts`)**: hand-maintained table (`PASS_PRICES_AS_OF`) for Deutschlandticket, BahnCards,
  KlimaTicket Ö/regional, and Vorteilscard. Shows pass coverage on journeys and pass advice against user-entered fares.

## Licences and credits

`GetMeta.attribution` deduplicates credits across loaded regions (`Region::attribution`):

| Source | Licence | Credit |
|---|---|---|
| DELFI GTFS, zHV | CC BY 4.0 | "Timetable: DELFI e.V.", "Stops and platforms: zHV, DELFI e.V." |
| DELFI GTFS-RT (MOTIS) | CC BY-SA 4.0 | "Real-time data: DELFI e.V." |
| Träwelling line colours | CC0 | "Line colours: Träwelling" |
| Wiener Linien GTFS (line colours) | CC BY 4.0 | "Line colours of Vienna: Wiener Linien" |
| DB InfraGO OpenStation, Wikidata (IBNR) | CC0 | none asked |
| Mobilitätsverbünde Österreich | Datenlizenz MVO | "Data source: Mobilitätsverbünde Österreich OG – data.mobilitaetsverbuende.at" |
| ÖBB-Infrastruktur NeTEx | CC BY 3.0 AT | "Data source: ÖBB-Infrastruktur AG" (link to infrastruktur.oebb.at) |
| German house coordinates (15 states) | dl-de/by-2-0, CC BY 4.0, dl-de/zero-2-0 | surveying offices in one line, incl. "LGLN (2026)" and "© GDI-Th" |
| BEV address register | CC BY 4.0 | "© BEV" |
| Mapterhorn terrain | source model licences | "Mapterhorn, from the states' terrain models" |
| OpenStreetMap | ODbL | "© OpenStreetMap contributors" |
| OpenHolidays on OSM boundaries | ODbL | "Holidays: OpenHolidays, on © OpenStreetMap contributors' boundaries (ODbL)" |
| MVV regional bus occupancy (2025) | CC BY 4.0 | "Occupancy of regional buses: Münchner Verkehrs- und Tarifverbund GmbH (MVV), CC BY 4.0 (<file>, as of <date>, retrieved <date>)" from `SOURCE` |
| MVV fare zones | CC BY | "Fare zones: Münchner Verkehrs- und Tarifverbund GmbH (MVV), CC BY (<file>, as of <date>, retrieved <date>)" from `SOURCE` |

Outside base map credit (OpenFreeMap): [map-terrain.md](map-terrain.md). Full host list: [external-services.md](external-services.md).

## Sources not used / not yet read

- **Rejected**: `gtfs.de` (stripped DHIDs/platforms/transfers/colours), ÖBB open GTFS (no 2027), DB RIS::Stations
  (paid), BEV 5 m DEM / Copernicus GLO-30 (Mapterhorn unifies DE+AT), `basemap.de`/`basemap.at` (non-OMT schemas),
  Eurostat GISCO NUTS (non-commercial).
- **Open, not yet read**: DB InfraGO SIRI-FM (`bahnhof.de/daten/siri-lite/fm.xml`, CC0, lift/escalator status),
  ÖBB Relationspreise (`data.oebb.at`, CC BY 4.0, PDF fare tables), DELFI `pathways.txt` & `wheelchair_boarding`.
- **Restricted / gated**: VAO, DB OpenBoards, DB GTFS streams, DB RIS::Transports, VBB/HVV fare APIs, Bavaria LoD2
  addresses, Styrian bus GTFS-RT (no stated licence).
