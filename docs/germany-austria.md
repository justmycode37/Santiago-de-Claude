# Germany and Austria: what each data source would be (research, 2026-12-09)

What it would take for the app and the Kante engine to work for all of Germany and all of Austria as they do for
Switzerland: the equivalent of every source in [external-services.md](external-services.md), what cannot be had, and
what in the code assumes Switzerland. Research only; nothing is built yet. **[m]** = measured on 2026-12-09,
**[inf]** = inferred, not verified.

## Summary

- **Static data is there.** Timetables, stops, OpenStreetMap, terrain, orthophotos, names and (Austria, 10–12 German
  states) addresses are open. Austria's static data is about as good as Switzerland's.
- **Live data is the weak part.** Germany has open real-time feeds, but patchy by region and split between providers.
  Austria has **no open real-time for ÖBB or most regional networks** (Vienna's Wiener Linien and Graz only, per stop).
- **Lost outright (no open source):** train formation and sectors, occupancy forecasts, fares (bar ÖBB's point-to-point
  rail price PDFs and Germany's flat Deutschlandticket).
- **The engine does not fit.** Germany is 5.6× Switzerland's stop events a day and 8.9× its OSM extract [m]. The engine
  decodes everything into RAM: CH + DE + AT is about 20–26 GB to serve and 25–40 GB to build [inf], against about 10 GB
  free on the host.

## Size

| | Switzerland | Germany | Austria |
|---|---|---|---|
| Timetable | 290 MB zip (engine's two-year join) [m] | DELFI GTFS 636 MB zip, 5.28 GB unpacked, to 31 Mar 2027 [m] | 8 MVO feeds, about 552 MB zipped [m] |
| Stop events on 9 Dec 2026 | 3.03 M [m] | 17.07 M [m] | about 2–4× CH rows [inf] (Wiener Linien alone 8.9 M stop_times) |
| Trips that day | 192,616 [m] | 861,627 [m] | – |
| Geofabrik extract | 553 MB | 4.90 GB [m] | 818 MB [m] |
| Engine today | serve 4.2 GB working set / 5.4 GB private; build 4.9 GB peak (`kante/docs/CROSS-BORDER.md`) | | |

## Germany

| Swiss source | German equivalent | Compared with CH | Lost or degraded | Effort |
|---|---|---|---|---|
| OTD GTFS | **DELFI national GTFS** ([opendata-oepnv.de](https://www.opendata-oepnv.de/ht/de/organisation/delfi/startseite)), CC BY 4.0, free registration, weekly; mirror without login `files.mobilitydatabase.org/mdb-3215/latest.zip` [m]. Alternative gtfs.de free (CC BY 4.0, 30 days, short ids, no shapes) | Richer: national stop ids (DHID), shapes, pathways, levels, wheelchair [m] | About 4 months ahead, not a year | L |
| OTD SIRI-ET + GTFS-RT | realtime.gtfs.de free (CC **BY-SA**, 10 s, beta, ~25 sources, gtfs.de ids) [m]; DELFI GTFS-RT on Mobilithek (client certificate; licence and coverage not verified); VBB GTFS-RT (CC BY 4.0); DB OpenBoards (free, 10 req/s, heavy rail boards) | Uneven by region; Hamburg pending; DB long-distance only partly | No single complete feed; ids differ between feeds | L |
| OTD Train Formation | DB RIS::Transports: railway companies only, paid. Unofficial bahn.de endpoint only | – | **Lost** | – |
| OTD Occupancy | none open | – | **Lost** | – |
| transport.opendata.ch fares | none; Deutschlandticket flat €63 (€66.80 from 2027) | – | **Fares lost** (DB long-distance is dynamic) | S (show Deutschlandticket) |
| ATLAS | zHV / DHID in DELFI `stops.txt` (coordinates per platform); DB InfraGO OpenStation NeTEx (CC0, 5,674 stations, 22,531 platform tracks with length and height, lifts, toilets; no platform coordinates, no sectors) [m] | Platform positions yes | **Sectors** (RIS::Stations is paid) | M |
| OTD Ist-Daten | no open archive | – | Learned travel times, until we archive GTFS-RT ourselves | M |
| Geofabrik CH + border | germany-latest.osm.pbf 4.90 GB, daily [m] | Dense, like CH | Size | M |
| Building address register | no open national register; state sets open in BB, BW, HH, RP, SN, BE, HE, NW, SH, TH (2024 list, not re-checked); NRW gebref 90 MB [m]. Bavaria, Lower Saxony not open | 10–12 of 16 states; some without postcodes | BY and NI on OSM house numbers; 16 formats | L |
| Localities and postcodes | BKG VG25/VG250 (open); **no open postcode set** | – | Postcodes from OSM | S–M |
| swissNAMES3D | BKG GN-DE (dl-de/by, 1:250k, 2021) | Much coarser | Small places from OSM | S |
| swissALTIRegio | all 16 states' DGM1 open (16 downloads); Copernicus GLO-30 | Finer | Build volume | M |
| Mapterhorn | same host, covers DE [m] | Same | – | S |
| swisstopo vector tiles | basemap.de Web Vektor (CC BY 4.0, monthly, DE only) or OSM-based OpenFreeMap / VersaTiles (self-hostable) [m] | basemap.de official like swisstopo | Style work; live-vehicle line layers remapped | M |
| SWISSIMAGE | state DOPs open; VersaTiles satellite merges them (z19) [m] | Comparable | Another host or self-hosting | M |
| swissBUILDINGS3D | LoD2 open by state (BY, BW, NI, BE, NW, HB, HE, MV; SH, SL not found) | Similar | 16 downloads | M |
| geodienste.ch cadastral | ALKIS buildings open in most states (high-value datasets); DELFI pathways and OpenStation for interiors | Interiors better | Per-state formats | M |
| Cantonal amenity lists | Berlin toilets, fountains, pharmacies; OpenStation's 895 station toilets; no national AED or pharmacy register | City by city | OSM elsewhere | M per city |
| Line colours | DELFI `route_color` on 802 of 30,329 routes [m]; OSM `colour` + operators by hand | OSM good for city rail [inf] | Limit to rail, tram, U-Bahn | M |
| Scan photos (Mapillary, Panoramax, Commons, Wikidata) | same hosts; Panoramax dense in Berlin, Hamburg [m] | Good in cities [inf] | ~5× stops to process | M |
| Events | none national | – | Curated per city | L |

## Austria

| Swiss source | Austrian equivalent | Compared with CH | Lost or degraded | Effort |
|---|---|---|---|---|
| OTD GTFS | **Mobilitätsverbünde Österreich** ([data.mobilitaetsverbuende.at](https://data.mobilitaetsverbuende.at/de/data-sets)): 8 feeds (rail EVU incl. ÖBB, VOR, Tirol, Steiermark, OÖ, Salzburg, Kärnten, Vorarlberg) + Linz AG, ~552 MB, every few days, "Datenlizenz MVO" (commercial use and redistribution allowed). **Needs a registered account and a licence accepted by hand**; then a Keycloak password grant works for scripts | All 9 states; platform-level ids (`at:43:…`) | Feeds must be merged and stops de-duplicated | L |
| OTD SIRI-ET + GTFS-RT | **none national.** Wiener Linien `ogd_realtime/monitor` (CC BY 4.0, per stop, fair use: personal requests only, ≥15 s, IP block); Steiermark TRIAS (credentials by email); ÖBB and other networks: VAO contract only (free tier 100 queries/day), national SIRI being built (SIRI4AT, to Nov 2027) | Vienna and Graz only, per stop | **No live data for ÖBB trains and most regional buses** | L (VAO), M (Vienna) |
| OTD Ist-Daten | ÖBB-Infra "Zugfahrten" weekly CSV (CC BY 3.0 AT), first to last station only; Wiener Linien incident history | Rail only, end to end | Bus and tram learned times | M |
| Train Formation | none open; ÖBB vehicle types list only | – | **Lost** (fixed formations per train type as a stopgap: S) | – |
| Occupancy | none | – | **Lost** | – |
| Fares | ÖBB Relationspreise (37 PDFs, CC BY 4.0, valid from 14.12.2025); regional zone fares web tools only | Rail point-to-point only | Regional and city fares | M (parse PDFs) |
| ATLAS | ÖBB-Infra NeTEx (1,021 stations, 1,557 platforms, facilities; **no coordinates**); GTFS stop points; Wiener Linien Steige CSV | Platform points from GTFS | Sectors, edge geometry | M |
| Building address register | **BEV Adressregister** (CC BY 4.0, 118.5 MB zip, every six months, PLZ, locality, building points; three Gauss-Krüger zones) | Comparable | Address points, not entrances | M |
| Localities, postcodes, swissNAMES3D | BEV register (PLZ, ORTSCHAFT) + BEV DLM-Namen (220k names, CC BY 4.0, 58.5 MB GPKG) | Similar | – | M |
| swissALTIRegio, Mapterhorn | geoland DGM Österreich 10 m (CC BY 4.0, 1.94 GB); Mapterhorn already covers AT | Equal | – | S |
| swisstopo vector tiles | **swisstopo's tiles end at 13.66°E, 48.88°N** (Vienna, Graz, Linz outside) [m]. basemap.at vector + orthophoto (CC BY 4.0, AT only) or OSM-based for all of DACH | basemap.at like swisstopo | One style across borders; more hosts | M |
| Amenity lists | Wien (273 toilets, 2,324 fountains, 733 AEDs, 358 pharmacies), Linz, Graz, Innsbruck, Salzburg Land; station facilities in ÖBB NeTEx | Cities only | OSM elsewhere; no post office list | M |
| Line colours | Wiener Linien GTFS `route_color`; OSM; operators by hand | Similar | Manual work | M |
| swissBUILDINGS3D | BEV DLM-Bauten LoD1 national; LoD2 Wien, Linz only | Weaker | Station roofs outside Vienna and Linz | M–L |
| geodienste.ch cadastral | BEV DKM (CC BY 4.0; national GPKG 35 GB) | Comparable [inf] | Download size | M |
| Geofabrik | austria-latest 818 MB; also GIP routing graph | Equal | – | S |
| Events | Vienna's event database stopped Dec 2025 | – | Curated | M |

## What in the code assumes Switzerland

From a sweep of the repo (file references as of 4499da87); effort S/M/L.

- **Engine core:** time zone `Europe::Zurich` (same rules as DE/AT, S); flat projection centred on 46.8°N 8.2°E
  (`core/src/geo.rs`, 12–19 % east–west error in north Germany, S–M); LV95 readers (`core/src/swiss.rs`, M); SLOID
  and ATLAS (`gtfs/src/atlas.rs`, `gtfs/src/import.rs`, M–L); UIC 85xxxxx station ids (`server/src/liveapi.rs`,
  `profiles.rs`, `rt/src/matcher.rs`, M); Swiss timetable-year join (`fetch-data.sh`, `merge-gtfs.py`, M); shapes laid
  on OSM because the Swiss GTFS has none (`shapes/src/lib.rs`: use DELFI's `shapes.txt`, M).
- **Engine live and services:** one OTD base URL and Swiss SIRI ids (`rt/src/fetch.rs`, `siri.rs`, `matcher.rs`, L);
  formation, occupancy, learned hop times all Swiss sources (L each, or Swiss-only).
- **Walking, doors, heights:** extract list hard-coded (`server/src/manifest.rs`, `build.rs`, M); border regions
  replaced by whole countries (M); doors from the swisstopo register (2.75 M of 2.9 M doors; L); DEM reader LV95-only
  (`elevation/src/dem.rs`, M).
- **Search:** countries CH and LI only (`search/src/country.rs`, S–M); official data LV95 and cantons
  (`official.rs`, `build.rs`, L).
- **Pipeline:** `fetch-data.sh` and `refresh-data.sh` are all Swiss sources and Swiss publishing days (L).
- **App:** Swiss map bounds (`map-start.ts`, `map.ts`, S); swisstopo base map and its tile schema used for live
  vehicles (`map-style.ts`, `live-vehicles.ts`, `vector-lines.ts`, L); `uicOf`/`stationIdOf` 85xxxxx only
  (`engine.ts`, M); `inSwitzerland` gates for pins and location (`location.ts`, `pins.ts`, M); SBB fares and ticket
  links (`journey-actions.ts`, `extensions/fares`, L or hide); formation operator regexes (`train-formation.ts`, L);
  Photon filter CH/LI (`places.ts`, S); platforms (`platforms.js` 2.6 MB, ~8× → must be tiled), 3D stations, line
  colours, events, official places (`build-official.mts`), map-places (22 MB → ~240 MB [inf]) all Swiss-built.

## Memory: what about 10 GB forces

The engine reads every `.bin` fully into RAM (`core/src/io.rs`), caches up to 10 service days, keeps three footpath
sets, and builds on the serving host with a second engine loaded before a switch. Estimate for CH + DE + AT with the
same design: walking 6–8 GB, timetable and router 4–7 GB, doors 2–2.5 GB, search 1.5–2 GB, shapes 0.5–1 GB, plus
Switzerland: **about 20–26 GB to serve, 25–40 GB to build** [inf]. On 10 GB that means: build elsewhere and ship the
files; memory-mapped, zero-copy data files; fewer cached days; or one engine per country behind a router (weaker for
journeys across borders). A bigger host (64 GB) avoids the redesign.
