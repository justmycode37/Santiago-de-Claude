# Regions: Switzerland, Germany and Austria

`kante/engine/crates/core/src/region.rs` defines each region's feeds, registries, live sources, maps, registers, terrain, credits, and features (`kante build --regions ch,de,at`; [BUILD.md](../kante/docs/BUILD.md)). `GetMeta` advertises active regions/features ([engine-contract.md](engine-contract.md)); CH-only stays standalone.

| Feature | Switzerland | Germany | Austria |
|---|---|---|---|
| Timetable / Live | opentransportdata.swiss + ATLAS / SIRI-ET, GTFS-RT (key) | DELFI GTFS + zHV / MOTIS GTFS-RT (no key) | Mobilitätsverbünde Österreich (account) / none open |
| Platforms / Formation & Occupancy | ATLAS quays / yes & SBB, BLS, SOB, Thurbo, zb | zHV quays, feed codes / no & MVV regional buses | MVO quays, ÖBB-Infra tracks / no & no |
| Fare / Hills / Holidays | transport.opendata.ch / swissALTIRegio / OpenHolidays (canton+LI) | MVV (Munich) / Mapterhorn / OpenHolidays (state) | no / Mapterhorn / OpenHolidays (state) |
| Walks, doors & search | OSM + swisstopo register + swissNAMES3D | OSM + 15 states' house coords (Bavaria OSM-only) | OSM + BEV register (MGI GK via `kante_core::proj`) |

## Regional data, fares & ticket links

- **DE**: DELFI GTFS + zHV (3-field DHID, type-1 guarantees), DB OpenStation NeTEx + Wikidata EVA, MOTIS GTFS-RT (`germany.motis-project.org/gtfsrt` <= 60 s; `KANTE_RT_DELFI=0`, `KANTE_RT_DELFI_URL`, `KANTE_RT_DELFI_FILE`), Träwelling colours ([line-colours.md](line-colours.md)), 15 states' house coords (`register_de` A/B; missing postcodes from OSM <= 50 m), Mapterhorn Terrarium PMTiles (z12).
- **AT**: 9 MVO GTFS sets (`mvo-rail`, `vor`, `stmk`, `sbg`, `ktn`, `ooe`, `tirol`, `vbg`, `linz`) + `mvo-stops` (IFOPT, type-1 guarantees, `extids_obb` 81-prefix EVA), Wiener Linien colours, ÖBB-Infra NeTEx (`kante_gtfs::infra`, post-join tracks & longest type-2 min changes, expired skipped), BEV addresses, Mapterhorn terrain.
- **Station numbers (`kante_gtfs::numbers`)**: ticket links need **EVA/IBNR** (not UIC: Frankfurt Hbf `8000105`, Wien Hbf `8103000`). Unique country-matched (80/81) numbers from registries then `kante/scripts/wikidata.py ibnr` (normalised name <= 300 m) -> `Quay.station_number` when absent from `station_id`.
- **Holidays (`holidays.bin`)**: OpenHolidays (`fetch/lib.sh`) on OSM `ISO3166-2`/`ISO3166-1` boundaries rasterised at 0.01° (border cells hold both). `src/holidays.ts` / `src/opening-hours.ts` return `'all'`, `'some'` (partial/off-grid/unloaded/conflicting PH+SH), or `''`.
- **MVV occupancy (`occupancy.rs`)**: `raw/de/occupancy/mvv-regionalbus` + `SOURCE` (live-reloaded); counts 1–4 -> 2nd-class `1,2,3,3` (1st `0`) by line, `Global ID`, `MFS`/`MFF`/`Sa`/`So` (via `holidays.bin`), dep <= 2 min (prefer same next stop).
- **Tickets, fares & passes**: `src/ticket-links.ts` by start `countryOf()`: CH/LI/other -> `sbb.ch/en/offer` (7-digit UIC), DE -> `bahn.de` (`soid`/`zoid` EVA), AT -> `shop.oebbtickets.at/de/ticket` (EVA/names); label `"Get ticket"` / `"Ticket(s) · <shop>"`. `GetFare`: CH uses `transport.opendata.ch/v1/fare`; DE MVV (`fares.bin`, 3-field DHID + Munich `09162` `ZoneArea`) prices contiguous rings (M+1 = 2 zones; 2026/2027 adult singles in `region.rs`; excludes 101–105 & 200–209; *Kurzstrecke* €2.10 <= 4 stops / <= 2 rail/X-bus in 1 h or 1 non-X bus in 1 non-Munich municipality); mixed journeys return no price. Passes: `src/passes.ts` (`PASS_PRICES_AS_OF`: Deutschlandticket, BahnCards, KlimaTicket Ö/regional, Vorteilscard).

## Licences and credits (`GetMeta.attribution`, deduplicated)

| Source | Licence | Credit |
|---|---|---|
| DELFI GTFS, zHV / GTFS-RT (MOTIS) | CC BY 4.0 / CC BY-SA 4.0 | "Timetable: DELFI e.V.", "Stops and platforms: zHV, DELFI e.V." / "Real-time data: DELFI e.V." |
| Träwelling / Wiener Linien colours | CC0 / CC BY 4.0 | "Line colours: Träwelling" / "Line colours of Vienna: Wiener Linien" |
| DB OpenStation, Wikidata (IBNR) | CC0 | none asked |
| Mobilitätsverbünde Österreich / ÖBB-Infra NeTEx | Datenlizenz MVO / CC BY 3.0 AT | "Data source: Mobilitätsverbünde Österreich OG – data.mobilitaetsverbuende.at" / "Data source: ÖBB-Infrastruktur AG" (infrastruktur.oebb.at) |
| German house coords (15 states) | dl-de/by-2-0, CC BY 4.0, dl-de/zero-2-0 | surveying offices in one line, incl. "LGLN (2026)" and "© GDI-Th" |
| BEV / Mapterhorn / OSM / OpenHolidays | CC BY 4.0 / source / ODbL / ODbL | "© BEV" / "Mapterhorn, from the states' terrain models" / "© OpenStreetMap contributors" / "Holidays: OpenHolidays, on © OpenStreetMap contributors' boundaries (ODbL)" |
| MVV bus occupancy / MVV fare zones | CC BY 4.0 / CC BY | "Occupancy of regional buses: Münchner Verkehrs- und Tarifverbund GmbH (MVV), CC BY 4.0 (<file>, as of <date>, retrieved <date>)" / "Fare zones: Münchner Verkehrs- und Tarifverbund GmbH (MVV), CC BY (<file>, as of <date>, retrieved <date>)" (from `SOURCE`) |

Outside base map credit (OpenFreeMap): [map-terrain.md](map-terrain.md). Hosts: [external-services.md](external-services.md).
- **Not used**: rejected `gtfs.de`, ÖBB GTFS, DB RIS::Stations, BEV DEM / GLO-30, `basemap.{de,at}`, GISCO NUTS; unread open: DB SIRI-FM (`bahnhof.de/daten/siri-lite/fm.xml`), ÖBB Relationspreise, DELFI `pathways.txt`/`wheelchair_boarding`; restricted/unofficial: `live.oebb.at`, bahn.de, VAO, DB OpenBoards/GTFS/RIS::Transports, VBB/HVV APIs, Bavaria LoD2, Styrian GTFS-RT.
