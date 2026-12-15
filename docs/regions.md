# Regions: Switzerland, Germany and Austria

The planner covers Switzerland (+ Liechtenstein), Germany, and Austria. Each region is declared in `kante_core::region` (`region/{ch,de,at}.rs`) and built via `kante build --regions ch,de,at` ([kante/docs/BUILD.md](../kante/docs/BUILD.md)). Switzerland alone remains a standalone build with unchanged answers.

`GetMeta` advertises loaded regions and their active features ([engine-contract.md](engine-contract.md)); the app hides features a region lacks.

## Feature matrix

| Feature | Switzerland | Germany | Austria |
|---|---|---|---|
| Timetable | opentransportdata.swiss GTFS + ATLAS | DELFI GTFS + zHV | Mobilitätsverbünde Österreich (9 feeds + stop register, free account) |
| Live data | SIRI-ET, GTFS-RT (key) | DELFI GTFS-RT via MOTIS (`germany.motis-project.org/gtfsrt`, no key) | none open |
| Platforms | ATLAS (`platforms.bin` + tiles) | zHV quays, feed platform codes (tiles) | national register quays (tiles) |
| Coach order | yes | no | no |
| Occupancy | SBB/BLS/SOB/Thurbo/zb forecast | MVV regional buses (annual counts) | no |
| Fare | transport.opendata.ch | MVV zone tariff (`GetFare`) | no |
| Walks / addresses | OSM + swisstopo register | OSM + 15 state house-coord registers (no Bavaria) | OSM + BEV register (MGI GK) |
| Hills | swissALTIRegio | Mapterhorn (zoom 12) | Mapterhorn (zoom 12) |
| Holidays | OpenHolidays by canton + LI | OpenHolidays by state | OpenHolidays by state |

## Data sources and rules

- **Germany**: DELFI GTFS (`raw/de/gtfs/delfi.zip`, CC BY 4.0; grouped by 3-field DHID, many stops station-level without platforms), zHV stop register (`raw/de/registry/zhv.zip`, CC BY), DB InfraGO OpenStation NeTEx (`raw/de/registry/openstation.xml.gz`, CC0) + Wikidata IBNR (`raw/de/registry/ibnr.tsv`) for EVA numbers, Träwelling `line-colors.csv` (CC0), Geofabrik `germany-latest.osm.pbf`, 15 state Hauskoordinaten (quality A/B; Bavaria uses OSM only; Lower Saxony WFS tiled, Thuringia INSPIRE file), Mapterhorn DEM. `KANTE_RT_DELFI=0` disables live polling (`KANTE_RT_DELFI_URL`/`_FILE` override).
- **Austria**: MVO 9 GTFS feeds (`mvo-rail`, `-vor`, `-stmk`, `-sbg`, `-ktn`, `-ooe`, `-tirol`, `-vbg`, `-linz`) + `mvo-stops` (IFOPT ids, free portal account; ÖBB's own GTFS lacks 2027), Wiener Linien GTFS (`raw/at/colours/wienerlinien.zip`, CC BY 4.0) for Vienna line colours only, MVO `extids_obb` + Wikidata IBNR for EVA numbers, Geofabrik `austria-latest.osm.pbf`, BEV address register (CC BY 4.0), Mapterhorn DEM.
- **Station numbers**: Ticket links require EVA/IBNR (not UIC: e.g. Frankfurt Hbf EVA 8000105 vs UIC 8011068, Wien Hbf 8103000 vs 8101003; Wikidata P954). Swiss numbers come from SLOID; DE/AT numbers come from region registries then Wikidata (`kante/scripts/wikidata.py ibnr`, 300 m name match) and are sent as `Quay.station_number`.
- **Holidays**: OpenHolidays calendars (`raw[/<region>]/calendar/openholidays`, ODbL) mapped onto 0.01° cells from OSM ISO 3166-2/-1 boundaries (`holidays.bin`, `GetHolidays`). `src/holidays.ts` returns `'all'` (every area in cell), `'some'` (partial/border/unloaded/outside), or `''` for `PH`/`SH` opening hours.
- **MVV bus occupancy**: `raw/de/occupancy/mvv-regionalbus` (CC BY 4.0, 2025 counts; reloaded by `server/src/occupancy.rs`), matched by station DHID, line, day type (`MFS`/`MFF`/`Sa`/`So` via `holidays.bin`) within 2 min (next-stop match preferred). Levels 1–4 map to API 1/2/3/3 in 2nd class (1st class 0).
- **Ticket shops** (`src/ticket-links.ts`): Selected by start station's country — CH/LI/other → `sbb.ch` (exact when both ends have 7-digit numbers), DE → `bahn.de` (exact with both EVA numbers, else empty search), AT → `shop.oebbtickets.at` (EVA numbers or station names).
- **Fares & passes**: Regions declare `fare_networks` (`kante_core::region::FareNetwork`). CH uses transport.opendata.ch; DE has MVV zones (`Haltestellen_Tarifzonen_s26.csv`, CC BY, `fares.bin`; rings M + 1–12, DHID district `09162` fallback `ZoneArea`, Kurzstrecke ≤4 stops / ≤2 rail/ExpressBus within 1 h or single non-ExpressBus within one `Gemeindegebiet`, prices hand-kept in `region/de.rs` for 2026/2027). Mixed/uncovered journeys show no fare. `src/passes.ts` holds DE/AT pass prices (`PASS_PRICES_AS_OF`), coverage rules (Deutschlandticket, BahnCard 100, KlimaTicket Ö), and 30-day euro spend advice.

## Licences and credits

`GetMeta.attribution` deduplicates credits of loaded regions/sources:

| Source | Licence | Credit |
|---|---|---|
| DELFI GTFS, zHV, GTFS-RT (MOTIS) | CC BY 4.0 / CC BY-SA 4.0 | Timetable/Stops/Real-time: DELFI e.V. |
| Träwelling / Wiener Linien colours | CC0 / CC BY 4.0 | Line colours: Träwelling / Wiener Linien |
| DB OpenStation, Wikidata | CC0 | none required |
| Mobilitätsverbünde Österreich | Datenlizenz MVO | Mobilitätsverbünde Österreich OG – data.mobilitaetsverbuende.at |
| DE house coordinates / BEV | dl-de/by-2-0, CC BY 4.0, dl-de/zero-2-0 | State surveying offices (`LGLN (2026)`, `© GDI-Th`) / `© BEV` |
| Mapterhorn / OSM / OpenHolidays | source licences / ODbL | Mapterhorn; © OpenStreetMap contributors; OpenHolidays (ODbL) |
| MVV bus occupancy / fare zones | CC BY 4.0 / CC BY | MVV GmbH with filename & dates from `SOURCE` |

Outside base map (OpenFreeMap) is credited by the app ([map-terrain.md](map-terrain.md)). See [external-services.md](external-services.md) for all hosts.

## Excluded / future sources

Not used: `gtfs.de` (stripped DHIDs/platforms/transfers), ÖBB open GTFS (no 2027), DB RIS::Stations/Transports (paid/restricted), basemap.de/at (non-OMT schemas), Eurostat GISCO NUTS (non-commercial), `live.oebb.at` (unofficial). Open but unread: DB SIRI-FM lifts/escalators (CC0), ÖBB Relationspreise PDFs (CC BY 4.0), DELFI `pathways.txt`/`wheelchair_boarding`.
