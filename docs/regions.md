# Regions: Switzerland, Germany and Austria

Each region in `kante/engine/crates/core/src/region.rs` defines its feeds, registries, live sources, maps, address
registers, terrain, credits, and features (`kante build --regions ch,de,at`; [kante/docs/BUILD.md](../kante/docs/BUILD.md)).
CH-only remains standalone; `GetMeta` advertises active regions/features ([engine-contract.md](engine-contract.md)) and
the app hides unavailable features.

| Feature | Switzerland | Germany | Austria |
|---|---|---|---|
| Timetable | opentransportdata.swiss GTFS + ATLAS | DELFI GTFS + zHV | Mobilitätsverbünde Österreich (account) |
| Live data | SIRI-ET, GTFS-RT (key) | DELFI GTFS-RT via MOTIS (no key) | none open |
| Platforms | ATLAS, every quay | zHV quays, feed platform codes | MVO quays, ÖBB-Infrastruktur tracks |
| Coach order / Occupancy | yes / SBB, BLS, SOB, Thurbo, zb | no / MVV regional buses (counts) | no / no |
| Fare / Hills | transport.opendata.ch / swissALTIRegio | MVV network (Munich) / Mapterhorn | no / Mapterhorn |
| Walks, doors & search | OSM + swisstopo register + swissNAMES3D | OSM + 15 states' house coords | OSM + BEV register |
| Holidays | OpenHolidays by canton (+ LI) | OpenHolidays by state | OpenHolidays by state |

## Germany & Austria data

- **DE**: DELFI GTFS (`raw/de/gtfs/delfi.zip`, weekly) + zHV (`raw/de/registry/zhv.zip`, daily) grouped by 3-field DHID;
  station EVA numbers from DB InfraGO OpenStation NeTEx (`openstation.xml.gz`) then Wikidata (`ibnr.tsv`); live feed via
  MOTIS (`germany.motis-project.org/gtfsrt`, <= 60 s; env `KANTE_RT_DELFI=0`, `KANTE_RT_DELFI_URL`, `KANTE_RT_DELFI_FILE`);
  line colours from Träwelling (`line-colors.csv`, [line-colours.md](line-colours.md)); `transfers.txt` type 1 guarantees;
  Geofabrik `germany-latest.osm.pbf`; 15 states' house coords (`register_de`, quality A/B; Bavaria uses OSM only; missing
  postcodes filled from OSM <= 50 m); Mapterhorn Terrarium PMTiles (z12).
- **AT**: 9 MVO GTFS sets (`mvo-rail`, `vor`, `stmk`, `sbg`, `ktn`, `ooe`, `tirol`, `vbg`, `linz`) + `mvo-stops` (IFOPT
  ids, type 1 guarantees; host credentials); Wiener Linien GTFS (`wienerlinien.zip`) for Vienna line colours only;
  ÖBB-Infrastruktur NeTEx (`oebb-infra.zip`, `kante_gtfs::infra`) applied post-join to rail-served stops for track labels
  & type-2 min change times (longest wins; expired skipped); EVA from `mvo-stops` (`extids_obb`, 81-prefix) then Wikidata
  `ibnr.tsv`; Geofabrik `austria-latest.osm.pbf`; BEV address register (MGI GK via `kante_core::proj`); Mapterhorn terrain.
- **Station numbers (`kante_gtfs::numbers`)**: ticket links need **EVA/IBNR** (not UIC; e.g. Frankfurt Hbf EVA 8000105,
  Wien Hbf EVA 8103000). Country-matched (80/81) unique numbers assigned from region registries, ending with
  `kante/scripts/wikidata.py ibnr` (normalised name <= 300 m); sent on `Quay.station_number` when not in `station_id`.
- **Holidays (`holidays.bin`)**: OpenHolidays (`raw/[<region>/]calendar/openholidays`, `fetch/lib.sh`) on OSM
  `ISO3166-2`/`ISO3166-1` boundaries rasterised to 0.01° (border cells hold both areas). `src/holidays.ts` /
  `src/opening-hours.ts` return `'all'`, `'some'` (partial/off-grid/unloaded/conflicting PH+SH), or `''`.
- **MVV bus occupancy (`occupancy.rs`)**: `raw/de/occupancy/mvv-regionalbus` + `SOURCE` (`mvv-load`, live-reloaded).
  Historical counts 1–4 map to 2nd-class `1,2,3,3` (1st `0`), matched by line, `Global ID`, `MFS`/`MFF`/`Sa`/`So` day type
  (via `holidays.bin`), and dep <= 2 min (preferring same next stop).
- **Tickets, fares & passes**:
  - `src/ticket-links.ts` by start `countryOf()`: CH/LI/other -> `sbb.ch/en/offer` (7-digit UICs); DE -> `bahn.de`
    (`soid`/`zoid` EVA); AT -> `shop.oebbtickets.at/de/ticket` (EVA or names). Label `"Get ticket"` or `"Ticket(s) · <shop>"`.
  - `GetFare` (`region::FareNetwork`): CH uses `transport.opendata.ch/v1/fare`; DE MVV (`raw/de/fares/mvv` -> `fares.bin`,
    3-field DHID + Munich `09162` `ZoneArea` fallback) prices contiguous rings (M+1 alone = 2 zones; hand-maintained
    2026/2027 adult singles in `region.rs`; excludes 101–105 & 200–209; *Kurzstrecke* €2.10 <= 4 stops / <= 2 rail/X-bus
    in 1 h or 1 non-X bus ride inside one non-Munich municipality). Mixed-kind journeys return no price.
  - `src/passes.ts` (`PASS_PRICES_AS_OF`): Deutschlandticket, BahnCards, KlimaTicket Ö/regional, Vorteilscard.

## Licences and credits (`GetMeta.attribution`, deduplicated)

| Source | Licence | Credit |
|---|---|---|
| DELFI GTFS, zHV | CC BY 4.0 | "Timetable: DELFI e.V.", "Stops and platforms: zHV, DELFI e.V." |
| DELFI GTFS-RT (MOTIS) | CC BY-SA 4.0 | "Real-time data: DELFI e.V." |
| Träwelling / Wiener Linien colours | CC0 / CC BY 4.0 | "Line colours: Träwelling" / "Line colours of Vienna: Wiener Linien" |
| DB OpenStation, Wikidata (IBNR) | CC0 | none asked |
| Mobilitätsverbünde Österreich | Datenlizenz MVO | "Data source: Mobilitätsverbünde Österreich OG – data.mobilitaetsverbuende.at" |
| ÖBB-Infrastruktur NeTEx | CC BY 3.0 AT | "Data source: ÖBB-Infrastruktur AG" (link to infrastruktur.oebb.at) |
| German house coords (15 states) | dl-de/by-2-0, CC BY 4.0, dl-de/zero-2-0 | surveying offices in one line, incl. "LGLN (2026)" and "© GDI-Th" |
| BEV address register / Mapterhorn / OSM | CC BY 4.0 / source / ODbL | "© BEV" / "Mapterhorn, from the states' terrain models" / "© OpenStreetMap contributors" |
| OpenHolidays on OSM boundaries | ODbL | "Holidays: OpenHolidays, on © OpenStreetMap contributors' boundaries (ODbL)" |
| MVV bus occupancy (2025) | CC BY 4.0 | "Occupancy of regional buses: Münchner Verkehrs- und Tarifverbund GmbH (MVV), CC BY 4.0 (<file>, as of <date>, retrieved <date>)" from `SOURCE` |
| MVV fare zones | CC BY | "Fare zones: Münchner Verkehrs- und Tarifverbund GmbH (MVV), CC BY (<file>, as of <date>, retrieved <date>)" from `SOURCE` |

Outside base map credit (OpenFreeMap): [map-terrain.md](map-terrain.md). Hosts: [external-services.md](external-services.md).

## Sources not used / not yet read

- **Rejected**: `gtfs.de` (stripped DHIDs/platforms/transfers/colours), ÖBB GTFS (no 2027), DB RIS::Stations (paid),
  BEV 5 m DEM / Copernicus GLO-30 (Mapterhorn unifies DE+AT), `basemap.de`/`basemap.at` (non-OMT), Eurostat GISCO NUTS.
- **Open, not yet read**: DB InfraGO SIRI-FM (`bahnhof.de/daten/siri-lite/fm.xml`, CC0), ÖBB Relationspreise PDFs, DELFI
  `pathways.txt` & `wheelchair_boarding`.
- **Restricted / unofficial**: `live.oebb.at`, bahn.de, VAO, DB OpenBoards/GTFS/RIS::Transports, VBB/HVV fare APIs,
  Bavaria LoD2 addresses, Styrian bus GTFS-RT.
