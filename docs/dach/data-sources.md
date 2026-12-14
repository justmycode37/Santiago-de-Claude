# Open data sources for Germany and Austria (verified 2026-12-14)

Germany is fully coverable without login; Austria is not, because every nationwide Austrian timetable feed sits behind a free account. All requests ran today ~11:45–12:10 UTC with `User-Agent: curl/8`. **V** = I made the request and saw the result; **R** = read only, not confirmed by request. No repository files were touched.

## 1. Static timetable GTFS

| Source | URL | Verified | Licence | Login | Format notes |
|---|---|---|---|---|---|
| **DELFI national GTFS** (DE) | `https://www.opendata-oepnv.de/ht/de/datensaetze/sharing?tx_vrrkit_view%5Bsharing%5D=eyJkYXRhc2V0IjoiZGV1dHNjaGxhbmR3ZWl0ZS1zb2xsZmFocnBsYW5kYXRlbi1ndGZzIn0` | V: 303 → `/fileadmin/datasets/delfi/20261214_fahrplaene_gesamtdeutschland_gtfs.zip`, 200, 674,342,349 B, Last-Modified 12 Dec 2026 | CC BY 4.0 (R) | None via this sharing link (the one Transitous uses). The token is base64 of `{"dataset":"<name>"}` | See measurements below |
| gtfs.de free (DE) | `https://download.gtfs.de/germany/free/latest.zip` | V: 200, 304,579,872 B, 14 Dec 2026 11:49 | CC BY 4.0 (R) | None | DELFI-derived and stripped; see below |
| gtfs.de free + shapes | `https://download.gtfs.de/germany/free/latest-shapes.zip` | V: 200, 1,752,187,527 B, 14 Dec | CC BY 4.0 (R) | None | Shapes derived from OSM |
| gtfs.de fv / rv / nv | `.../germany/{fv_free,rv_free,nv_free}/latest.zip` | V: 200; 513,322 / 17,080,427 / 294,907,053 B | CC BY 4.0 (R) | None | Same schema as free |
| **Mobilitätsverbünde Österreich** (AT) | `https://data.mobilitaetsverbuende.at/api/public/v1/data-sets/{id}/{year}/file` | V: **401** without token. The catalogue `.../data-sets?tagFilterModeInclusive=false` is public (200, 123 KB) | Own "Datenlizenz MVO": commercial use, redistribution and modification allowed; attribution "Data source: Mobilitätsverbünde Österreich OG" (R) | **Free account required.** Keycloak password grant at `https://user.mobilitaetsverbuende.at/auth/realms/dbp-public/protocol/openid-connect/token` (client `dbp-public-ui`), then a Bearer header. Endpoint exists (405 on HEAD); flow not tested, I have no account | Contents not inspected |
| ÖBB open data (AT) | `https://static.web.oebb.at/open-data/soll-fahrplan-gtfs/GTFS_Fahrplan_2026.zip` | V: 200, 173,582,700 B, 12 Dec 2025. **`..._2027.zip` → 404** | CC BY 4.0 (R) | None (terms checkbox on the page only) | Annual; validity ended 12 Dec 2026, so stale today |
| Wiener Linien (AT) | `https://www.wienerlinien.at/ogd_realtime/doku/ogd/gtfs/gtfs.zip` | V: 200, 36,124,737 B, 14 Dec 2026 05:03 | CC BY 4.0 (R) | None | Vienna only |

**Measured contents** (zip directories read by range request, tables extracted):

| | DELFI | gtfs.de free | ÖBB 2026 | Wiener Linien |
|---|---|---|---|---|
| Stops | 548,970 | 698,463 | 7,698 | 4,198 |
| Trips | 3,637,513 | 2,199,859 | 15,165 | 141,490 |
| Routes / agencies | 30,857 / 1,211 | 24,469 / 523 | 273 / 3 | 296 / 2 |
| `stop_id` form | DHID `de:06412:10:20:1` | synthetic (`9zma`) | IFOPT `at:49:1349:0:1`, parent `Pat:49:1349` | IFOPT `at:49:657:0:10` |
| `platform_code` | 112,648 stops | no column | 2,253 stops | none |
| `parent_station` | 48,699 stops | 449,229 stops | 6,525 stops | none |
| `shapes.txt` | yes (329 MB) | only in `-shapes` zip | yes (666 MB) | yes |
| `transfers.txt` | 1,093,870 rows | absent | absent | absent |
| `pathways.txt` / levels | 294,697 / 12 | absent | 10,934 / 7 | absent |
| Wheelchair | `wheelchair_boarding=1` on 2,947 stops; trips all 0 | none | none | none |
| Route colours | 806 routes | none | none | 276 routes |

- **Germany pick:** gtfs.de free drops DHIDs, platforms, transfers, pathways and colours, so DELFI is the only feed that supports platform-level routing.
- **DELFI validity:** `feed_info` covers 2026-11-28 to 2027-03-31; it includes DB Fernverkehr, FlixTrain, WESTbahn and SBB.
- **Cross-border to Switzerland in DELFI:** Swiss rail stations use SLOIDs (`ch:1:sloid:10` Basel SBB, `ch:1:sloid:3000` Zürich HB), which join directly to ATLAS; they carry no platforms. Austrian stops appear as `at:47:1187`.
- **Cross-border in the ÖBB feed:** Zürich HB is `ch:23026:688:91:3`, a different scheme.
- **Duplicates:** the same trains will appear in the Swiss, DELFI and Austrian feeds, so you will need to dedupe by train number and service day.
- **MVO datasets** (from the public catalogue): rail "Current Reference Data" GTFS id 66 (102 MB, 12 Dec 2026) plus regional "Flex" GTFS ids 73–80 (5–128 MB each, refreshed every few days). This is the set Transitous uses, with a `2027` path segment.

## 2. Realtime

| Source | URL | Verified | Licence | Login | Notes |
|---|---|---|---|---|---|
| **DELFI GTFS-RT via MOTIS** (DE) | `https://germany.motis-project.org/gtfsrt` | V: GET 200, 31.7 MB, CORS `*` (HEAD gives 404). 178,812 trip updates; **176,547 of 177,172 trip_ids match DELFI static**; stop_ids are DHIDs; header timestamp moved 22 s between two fetches | CC BY-SA 4.0 (`/LICENSE.txt`, V) | None | Community-run mirror of the official feed below |
| DELFI GTFS-RT, official | Mobilithek offer `858688352316981248` | V: metadata only — "every 1 minute", access PUBLIC, CC BY-SA | CC BY-SA | Data URL not exposed anonymously; needs a Mobilithek account/subscription (not tested) | SIRI-ET rail offer is `832259263033151488` |
| gtfs.de realtime (DE) | `https://realtime.gtfs.de/realtime-free.pb` | V: 200, 18.7–19.0 MB. 106,229 trip updates + 346 alerts; **100 % of trip_ids match gtfs.de static, 0 match DELFI**. Last-Modified moved 18 s once, then held ≥24 s; site claims 10 s | CC BY-SA 4.0 (R) | None | Only usable with gtfs.de static |
| DELFI service alerts | `https://stc.traines.eu/mirror/german-delfi-gtfs-rt/latest.original.gtfs-sa.pbf` | V: 200, 122 KB, 151 alerts | CC BY-SA 4.0 | None | Offer metadata says Bremen/Niedersachsen only so far |
| VBB GTFS-RT | `https://production.gtfsrt.vbb.de/data` | V: 403 with curl UA | CC BY 4.0 (R) | Wants an identifying User-Agent | Not needed if DELFI RT is used |
| Wiener Linien monitor (AT) | `https://www.wienerlinien.at/ogd_realtime/monitor?stopId=4609` | V: 200 JSON, no key | CC BY 4.0 (R) | None | Per-stop departures, not GTFS-RT |
| Styria GTFS-RT (AT) | `https://efa.verbundlinie.at:7790/trips` (also ports 7792–7798) | V: 200, 5.8 KB protobuf | Unstated | None | Regional buses only |

Austria has no open nationwide realtime feed, and none for ÖBB trains.

## 3. Stop and platform registries

| Source | URL | Verified | Licence | Login | Notes |
|---|---|---|---|---|---|
| **zHV** (DE) | `https://www.opendata-oepnv.de/ht/de/datensaetze/sharing?tx_vrrkit_view%5Bsharing%5D=eyJkYXRhc2V0IjoiZGV1dHNjaGxhbmR3ZWl0ZS1oYWx0ZXN0ZWxsZW5kYXRlbiJ9` | V: 303 → `20261214_zHV_gesamt.zip`, 200, 23,882,764 B, 14 Dec 2026 | CC BY (R) | None via sharing link. `zhv.wvigmbh.de` itself redirects to a login page (V) | One 158 MB `;`-separated CSV, decimal commas. 289,331 stops (S), 136,730 areas (A), **546,413 quays (Q) with their own coordinates**; daily |
| DB StaDa / RIS::Stations | `https://apis.deutschebahn.com/db-api-marketplace/apis/station-data/v2/stations` | V: 401 "Invalid client id or secret" | CC BY 4.0 (R) | Free DB API Marketplace account (client id + key) | Legacy platform CSV on `download-data.deutschebahn.com` no longer connects |
| MVO "Stops (CSV/JSON)" (AT) | data-set ids 46 / 47 | V: catalogue only (13 / 18 MB, 14 Dec 2026) | MVO licence | Free account | Contents not inspected |
| ÖBB station list (AT) | `https://data.oebb.at/de/datensaetze~verzeichnis-der-verkehrsstationen~` | Page 200; the xlsx HEAD returned length 0 | CC BY 4.0 (R) | None | Station level only |
| OSM `ref:IFOPT` | in the extracts | V: 333,585 objects worldwide (taginfo.openstreetmap.org) | ODbL | None | Per-country counts not obtained (see caveats) |

Austrian platform coordinates are available loginless only inside the stale ÖBB GTFS and the Wiener Linien GTFS.

## 4. OpenStreetMap extracts (Geofabrik, all V, dated 14 Dec 2026)

| File | Size |
|---|---|
| `europe/germany-latest.osm.pbf` | 4,902,536,754 B |
| `europe/austria-latest.osm.pbf` | 818,013,130 B |
| `europe/dach-latest.osm.pbf` (DE+AT+CH) | 6,302,996,137 B |
| `europe/switzerland-latest.osm.pbf` | 553,469,254 B |

German states, in MB:

| State | MB | State | MB |
|---|---|---|---|
| Nordrhein-Westfalen | 920 | Sachsen | 271 |
| Bayern | 861 | Sachsen-Anhalt | 179 |
| Baden-Württemberg | 656 | Thüringen | 161 |
| Niedersachsen | 512 | Schleswig-Holstein | 160 |
| Hessen | 349 | Mecklenburg-Vorpommern | 129 |
| Brandenburg | 299 | Berlin | 100 |
| Rheinland-Pfalz | 279 | Saarland | 55 |
| | | Hamburg | 54 |
| | | Bremen | 21 |

Regierungsbezirk extracts exist for three states: Baden-Württemberg 130–213 MB, Bayern 86–262 MB, NRW 138–226 MB. Licence ODbL, daily, no login. The `-latest` URLs redirect (301/307) to dated files or a mirror.

## 5. Building addresses

| Source | URL | Verified | Licence | Login | Notes |
|---|---|---|---|---|---|
| **BEV Adressregister** (AT) | `https://data.bev.gv.at/download/Adressregister/Adresse_Relationale_Tabellen_Stichtagsdaten.zip` | V: 206, 118,545,233 B, 12 Oct 2026 | CC BY 4.0 (V on the BEV page) | None | `ADRESSE.csv`: 2,529,222 rows, `;`-separated, columns `RW;HW;EPSG`. **CRS varies per row** (MGI Gauss-Krüger 31254/31255/31256). Also `GEBAEUDE.csv`, `STRASSE.csv`. Updated April and October |
| NRW | `https://www.opengeodata.nrw.de/produkte/geobasis/lk/akt/gebref_txt/gebref_EPSG25832_ASCII.zip` | V: 200, 90.3 MB | DL-DE Zero 2.0 | None | CSV, EPSG:25832 |
| Baden-Württemberg | `https://opengeodata.lgl-bw.de/data/hk/hk_bw.zip` | V: 200, 73.2 MB | DL-DE BY 2.0 | None | |
| Rheinland-Pfalz | `https://geobasis-rlp.de/data/hk/current/zip/HAUSKOORDINATEN_RP.zip` | V: 200, 26.6 MB | DL-DE BY 2.0 | None | |
| Sachsen | `https://geocloud.landesvermessung.sachsen.de/public.php/dav/files/B3HnXbDDgAkw69a/hk_sn_ascii.zip` | V: GET 206, 22.2 MB (HEAD gives 401) | DL-DE BY 2.0 | None | EPSG:25833 |
| Sachsen-Anhalt | `https://www.lvermgeo.sachsen-anhalt.de/datei/anzeigen/id/258997,501/gebaeudereferenzen.zip` | V: 200, 17.5 MB | DL-DE BY 2.0 | None | |
| Berlin | `https://gdi.berlin.de/data/adressen_berlin/atom/HKO_EPSG25833.zip` | V: 200, 10.0 MB | DL-DE Zero 2.0 | None | |
| Hamburg | `https://daten-hamburg.de/opendata/ALKIS_Adressen/ALKIS_Adressen_HH_2026-10-02.zip` | V: 200, 12.2 MB | DL-DE BY 2.0 | None | Dated filename |
| Bremen | `https://gdi2.geo.bremen.de/inspire/download/ALKIS_Gebaeudeadressen/data/GEBAEUDEADRESSEN_SHP_FHB.zip` | V: 200, 11.0 MB | CC BY 4.0 | None | Shapefile |
| Other states | OpenAddresses definitions under `sources/de/` | Hessen URL → 404 (date-stamped path); Thüringen URL returns a 970-byte file from 2016 | — | — | BB, MV, NI, SH, SL exist only as OpenAddresses cached uploads |
| Bayern | — | OpenAddresses carries only building footprints | — | — | **Open address points not confirmed; treat as a gap** |

OSM `addr:*` remains the uniform fallback; I could not get per-country counts.

## 6. Elevation

| Source | URL | Verified | Licence | Notes |
|---|---|---|---|---|
| **BEV DGM 5 m** (AT) | `https://data.bev.gv.at/download/DGM/Hoehenraster/DGM_R5.tif` | V: 206, 18,670,850,105 B, 9 Apr 2025. Header parsed: BigTIFF COG, 120001×70001, 256-px tiles, LZW, float32, **EPSG:31287**, nodata 0 | CC BY 4.0 (R) | One file for all Austria, same pattern as swisstopo. `DGM_R25.tif` is 786 MB |
| **Mapterhorn** | `https://download.mapterhorn.com/planet.pmtiles` | V: 206 on range, 355,579,263,191 B, 11 Sep 2026 | Source licences only, all CC BY-like (V in FAQ) | PMTiles z0–12, Terrarium WebP 512 px (about 13 m at 48°N). Built from all 16 German state DGM1s and Austria 10 m (V in `attribution.json`) |
| Copernicus GLO-30 | `https://copernicus-dem-30m.s3.amazonaws.com/Copernicus_DSM_COG_10_N47_00_E011_00_DEM/Copernicus_DSM_COG_10_N47_00_E011_00_DEM.tif` | V: 200, 41.5 MB. COG, EPSG:4326, 1°×1°, 1024-px tiles, DEFLATE + float predictor; 3600 px wide below 50°N, 2400 px at 53°N | Copernicus free and open | **Surface model** (includes buildings and trees). Index at `/tileList.txt` (V) |
| BKG DGM200 (DE) | `https://daten.gdz.bkg.bund.de/produkte/dgm/dgm200/aktuell/dgm200.utm32s.tiff.zip` | V: 200, 35.4 MB, 5 Nov 2026 | DL-DE BY 2.0 (R) | 200 m, too coarse |
| Austria 10 m | `https://gis.ktn.gv.at/OGD/Geographie_Planung/ogd-10m-at.zip` | V: 200, 1.94 GB, 2019 | CC BY 4.0 | Zipped, not range-readable |

**Chosen: Mapterhorn for both countries** (stream F2, 2026-12-14, `kante/engine/crates/elevation/examples/terrain_compare.rs`:
64 points on an 8×8 grid, heights and 20 m grades, Mapterhorn read as areas, against the state models):

| Town, reference | Height RMSE (bias) | Grade error median / p90 (under 15 % steep) | Read |
|---|---|---|---|
| Wuppertal, NRW DGM1 1 m | 0.39 m (+0.03); 0.25 m under 15 % | 1.03 % / 3.2 % | 9 tiles, 104 kB a tile, about 3 kB/km² |
| Innsbruck, BEV DGM 5 m | 2.63 m (Nordkette's cliffs); 1.61 m under 15 %; 1.19 m in the city | 1.54 % / 4.3 % | 6 tiles, 144 kB a tile |
| Salzburg, BEV DGM 5 m | 1.47 m; 1.13 m under 15 % | 1.24 % / 4.0 % | 98 kB a tile, about 2 kB/km² |

Reading the tiles as points instead of areas puts Wuppertal's RMSE at 1.53 m (pixel-is-area, confirmed). All of Germany
and Austria would be about 1.2 GB of tiles read once; the build keeps only the heights the walks read.

## 7. Web map tiles (all keyless; CORS checked with an `Origin` header)

| Source | URL | Verified | Licence / terms | Notes |
|---|---|---|---|---|
| **basemap.de Web Vektor** | Style `https://sgx.geodatenzentrum.de/gdz_basemapde_vektor/styles/bm_web_col.json`; tiles `.../tiles/v2/bm_web_de_3857/{z}/{x}/{y}.pbf` | V: 200, CORS echoes origin; `v1` → 404 | CC BY 4.0 (V in terms PDF). Attribution "© GeoBasis-DE / BKG (year) CC BY 4.0" with links | z0–15, monthly. `Gebaeudeflaeche.hoehe` allows extruded buildings |
| **basemap.at vector** | Style `https://mapsneu.wien.gv.at/basemapvectorneu/root.json`; tiles `https://mapsneu.wien.gv.at/basemapv/bmapv/3857/tile/{z}/{y}/{x}.pbf` | V: 200, CORS `*`; one z10 tile was 794 KB | CC BY 4.0 (R) | Esri service: rewrite the style source to an explicit `tiles` array (note z/y/x order). No extrusion layers |
| OpenFreeMap | `https://tiles.openfreemap.org/styles/liberty` | V: 200, CORS `*` | No key or limits stated (R); OSM attribution | OpenMapTiles schema |
| VersaTiles | `https://tiles.versatiles.org/tiles/osm/{z}/{x}/{y}` | V: 200, CORS `*` | Usage policy not read | Download 66.6 GB |
| Protomaps build | `https://build.protomaps.com/20261213.pmtiles` | V: 200, 140.4 GB | ODbL data | Self-host only |
| Mapterhorn terrain | `https://tiles.mapterhorn.com/{z}/{x}/{y}.webp` | V: 200, CORS `*` | No rate limit, commercial use allowed (V in FAQ) | Terrarium, 512 px |
| AWS Terrarium | `https://s3.amazonaws.com/elevation-tiles-prod/terrarium/{z}/{x}/{y}.png` | V: GET 200, CORS `*`; data from 2017 | Open | |
| basemap.de terrain (DE) | `https://sgx.geodatenzentrum.de/gdz_basemapde_3d_gelaende/dgm5_3857_rgb.json` | V: 200; tiles to z15, z16 → 404 | Free service (V); licence not stated in the 3D doc | 5 m source; encoding not declared |
| basemap.de 3D buildings (DE) | `.../gdz_basemapde_3d_gebaeude/lod2_3857_null.json` (MapLibre), `lod2_4326_null.json`, `lod2_4326_dgm5.json` (Cesium) | V: all 200, 30 Jul 2026 | Free service (V) | LoD2 3D Tiles, annual. The 3857 variant sits at height zero |

There is no Austrian nationwide 3D-building tile service.

## 8. Train formation and occupancy

| Source | URL | Verified | Login | Notes |
|---|---|---|---|---|
| **ÖBB live** | `https://live.oebb.at/backend/info?trainNr=162&station=8100002&date=2026-12-14` | V: 200 JSON, 9 KB, no key | None | Unofficial web backend. 16 wagons with class capacities, bicycle and wheelchair places, length, platform sectors, and `numPassengerIcons` (a per-coach load indicator) |
| bahn.de `vehicle-sequence` | `https://www.bahn.de/web/api/reisebegleitung/wagenreihung/vehicle-sequence?...` | V: **403 `OPS_BLOCKED`** on www and int hosts, with curl and browser UAs | — | Bot-blocked from this machine; no published terms |
| DB legacy `ist-wr.noncd.db.de` | — | V: no connection | — | Dead |
| DB API Marketplace | `apis.deutschebahn.com/...` | V: 401 without credentials | Account | Whether a free plan covers vehicle sequences is unconfirmed |

No open DB occupancy feed was found.

## 9. Ticket deep links (not confirmed in a browser)

| Target | Format | Verified |
|---|---|---|
| bahn.de | `https://www.bahn.de/buchung/fahrplan/suche#sts=true&so=<name>&zo=<name>&soid=A=1@L=<EVA>@&zoid=A=1@L=<EVA>@&hd=2026-12-20T10:00:00&hza=D&kl=2` (`hza=A` for arrival) | Page 200. Parameters are in the URL fragment, so curl cannot test them. Shape matches a public KDE bug report; the minimal `soid` form is from memory |
| ÖBB | `https://shop.oebbtickets.at/de/ticket?stationOrigEva=<EVA>&stationDestEva=<EVA>&outwardDateTime=2026-12-20T10:00` | `tickets.oebb.at` 302-redirects there keeping the query (V); the shop returns 403 to curl. Parameter names are from memory; ÖBB's page documents only `cref` |

Regional deep links were not researched.

## 10. Fares and passes (all R, from press and operator pages)

| Product | Price |
|---|---|
| Deutschlandticket | €63/month in Dec 2026; **€66.80 from 1 Jan 2027** (Jobticket €63.46) |
| BahnCard 25 / 50 / 100, 2nd class | €62.90 / €244 / €4,899 |
| KlimaTicket Ö | €1,400; €1,428 planned from 1 Jan 2027 (bill pending) |
| Regional KlimaTickets 2027 | VOR Region €570, Oberösterreich €717, Salzburg €399, Steiermark €532 |
| Vorteilscard | Classic €73 (press also quotes €71), Comfort €89, Jugend / Family €21, Senior €31 |

No machine-readable open fare data exists for either country. ÖBB publishes "Relationspreise" as HTML/PDF (`https://www.oebb.at/static/tarife/de/relationspreise/index.html`, linked from data.oebb.at; not fetched).

## 11. Hiking, MTB, ski

| Source | URL | Verified | Licence |
|---|---|---|---|
| OSM route relations and `piste:*` | in the extracts | — | ODbL |
| Waymarked Trails API | `https://hiking.waymarkedtrails.org/api/v1/list/search?query=E5` | V: 200 JSON | OSM data |
| GIP Austria | `https://open.gip.gv.at/ogd/A_routingexport_ogd.zip` | V: 200, 5.51 GB, 8 Jul 2026 | CC BY 4.0 (R) |

I found no official German nationwide trail dataset.

## 12. Line colours

| Source | URL | Verified | Licence | Format |
|---|---|---|---|---|
| **Traewelling line-colors** | `https://raw.githubusercontent.com/Traewelling/line-colors/main/line-colors.csv` | V: 200, 645 KB, 8,111 rows, pushed 13 Dec 2026 | CC0-1.0 (V) | `shortOperatorName, lineName, hafasOperatorCode, hafasLineId, backgroundColor, textColor, borderColor, shape, wikidataQid, delfiAgencyID, delfiAgencyName` — the last two join to DELFI `agency_id` |
| GTFS `route_color` | DELFI 806 routes, Wiener Linien 276 | V | — | |
| OSM `colour` on route relations | extracts | — | ODbL | |

## 13. Geocoding fallback

| Source | URL | Verified | Key |
|---|---|---|---|
| Photon (komoot) | `https://photon.komoot.io/api/?q=...` | V: 200, CORS `*` | None. Policy (second-hand): fair use, heavy use throttled, no guarantee; self-host for production |
| BKG geocoder / Ortssuche | `sg.geodatenzentrum.de/gdz_geokodierung`, `gdz_ortssuche` | V: 403 `NOACCESS_SERVICE` | Key required |
| BEV geocoder | — | Not found | — |

## Recommended stack

| Kind | Germany | Austria |
|---|---|---|
| 1 Timetable | DELFI GTFS via sharing link; fallback gtfs.de free | MVO rail (id 66) + regional Flex GTFS with a free account; fallback Wiener Linien, plus ÖBB open GTFS once a 2027 file appears |
| 2 Realtime | MOTIS DELFI GTFS-RT; fallback a Mobilithek subscription | Wiener Linien monitor for Vienna; otherwise none |
| 3 Stops | zHV quays joined on DHID; fallback OSM `ref:IFOPT` | Platform stops from the GTFS itself; fallback OSM `ref:IFOPT` |
| 4 OSM | `dach-latest.osm.pbf`, or germany + austria separately | same |
| 5 Addresses | State Hauskoordinaten where the URL is stable; OSM elsewhere and for Bayern | BEV Adressregister |
| 6 Elevation | Mapterhorn `planet.pmtiles` z12; fallback Copernicus GLO-30 | BEV `DGM_R5.tif`; fallback Mapterhorn |
| 7 Tiles | basemap.de Web Vektor + Mapterhorn terrain + basemap.de LoD2; fallback OpenFreeMap | basemap.at vector + Mapterhorn; fallback OpenFreeMap |
| 8 Formation | none reliable | live.oebb.at (unofficial) |
| 9 Deep links | bahn.de fragment URL | shop.oebbtickets.at |
| 10 Fares | hand-maintained table | hand-maintained table |
| 11 Trails | OSM | OSM; GIP optional |
| 12 Colours | Traewelling CSV, then GTFS `route_color` | Traewelling CSV, then GTFS `route_color` |
| 13 Geocoding | own index from addresses + OSM; Photon as light fallback | same |

For elevation, Copernicus is the lower-effort fallback if you want to reuse the existing COG reader, but it is a surface model.

## Blockers

- **Austria nationwide timetable:** no loginless source today; the ÖBB open file is last year's.
- **Austria realtime:** nothing open beyond Vienna departures and Styrian buses.
- **DB coach order and occupancy:** no open or reliably reachable source; bahn.de blocked this machine.
- **Open fare data:** none in either country.
- **Bavarian address points:** not confirmed open.
- **Geocoders:** BKG needs a key; no BEV endpoint found.

## Verification caveats

- **Deep links** were not confirmed in a browser.
- **MVO file contents** are uninspected, since I have no account. Transitous's repository contains a shared login for this portal; I did not use it.
- **Per-country OSM tag counts:** `taginfo.geofabrik.de` returned 429 after about 45 HEAD requests to Geofabrik. Downloads were unaffected, but keep the server script's request rate low.
- **HEAD vs GET:** MOTIS, the Sachsen address file and OpenAddresses reject HEAD but serve GET.
