# Regions: Switzerland, Germany and Austria

Declared in `kante_core::region` (`kante/engine/crates/core/src/region.rs`), built via `kante build --regions ch,de,at` ([kante/docs/BUILD.md](../kante/docs/BUILD.md)). Switzerland alone stays a standalone build. `GetMeta` advertises active regions and features ([engine-contract.md](engine-contract.md)); the app hides features a region lacks.

| Feature | Switzerland (+ LI) | Germany | Austria |
|---|---|---|---|
| Timetable | opentransportdata.swiss GTFS + ATLAS | DELFI GTFS + zHV | Mobilitätsverbünde Österreich (9 feeds + stop register) |
| Live / Platforms | SIRI-ET, GTFS-RT / ATLAS (`platforms.bin` + tiles) | DELFI GTFS-RT via MOTIS (`KANTE_RT_DELFI=0` off) / zHV tiles | none open / national register tiles |
| Formation / Occupancy | yes / SBB·BLS·SOB·Thurbo·zb forecast | no / MVV regional buses (annual counts) | no / no |
| Fare / Ticket shop | transport.opendata.ch / `sbb.ch` | MVV zone tariff (`GetFare`) / `bahn.de` | none / `shop.oebbtickets.at` |
| Walks & Addresses / Hills | OSM + swisstopo / swissALTIRegio | OSM + 15 state registers (no Bavaria) / Mapterhorn z12 | OSM + BEV (MGI GK) / Mapterhorn z12 |
| Holidays | OpenHolidays by canton + LI | OpenHolidays by state | OpenHolidays by state |

## Data notes & licences

- **Germany**: DELFI GTFS (CC BY 4.0, grouped by 3-field DHID), zHV (CC BY), DB OpenStation NeTEx + Wikidata IBNR (CC0) for EVA numbers (`Quay.station_number`), Träwelling `line-colors.csv` (CC0), Geofabrik OSM, 15 state house registers (dl-de/by-2-0 / CC BY 4.0 / dl-de/zero-2-0; LGLN, GDI-Th), MVV bus occupancy (CC BY 4.0) & MVV zone tariff (CC BY; rings M + 1–12, Kurzstrecke ≤4 stops / ≤2 rail·ExpressBus in 1 h or 1 local bus in 1 Gemeindegebiet, 2026/2027 prices in `kante/engine/crates/core/src/region.rs`).
- **Austria**: MVO 9 feeds + `mvo-stops` (Datenlizenz MVO; IFOPT ids, `extids_obb` + Wikidata IBNR for EVA numbers), Wiener Linien GTFS (CC BY 4.0, line colours only), Geofabrik OSM, BEV address register (CC BY 4.0).
- **Holidays & passes**: OpenHolidays (ODbL) + OSM ISO 3166-2/-1 boundaries → 0.01° RLE grid (`holidays.bin`, `GetHolidays`, `src/holidays.ts`). `src/ticket-links.ts` picks shop by start country (EVA numbers, not UIC, e.g. Frankfurt Hbf 8000105, Wien Hbf 8103000; ÖBB also accepts names). `src/passes.ts` holds DE/AT pass prices (`PASS_PRICES_AS_OF`), coverage rules (Deutschlandticket, BahnCard 100, KlimaTicket Ö), and 30-day euro advice.
- **Credits & excluded**: `GetMeta.attribution` deduplicates source credits; outside base map (OpenFreeMap) is credited by the app ([map-terrain.md](map-terrain.md), [external-services.md](external-services.md)). Not used: `gtfs.de`, ÖBB open GTFS, DB RIS, basemap.de/at, GISCO NUTS, `live.oebb.at`.
