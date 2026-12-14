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

### The German states' house coordinates (stream F2, checked at each source on 14 Dec 2026)

Every state was checked at its own portal, not from a list. Thirteen publish their house coordinates (Hauskoordinaten)
openly; the engine reads all thirteen (`kante_link::register_de`, fetched by `kante/scripts/fetch/de.sh` into
`raw/de/register/<state>.zip`). Coordinates are ETRS89 / UTM in every file.

| State | Open | Where (how `de.sh` gets it) | Licence | Format, zone | Size | Addresses read | Postcodes | Read |
|---|---|---|---|---|---:|---:|---|---:|
| Baden-Württemberg | yes | `https://opengeodata.lgl-bw.de/data/hk/hk_bw.zip` | DL-DE BY 2.0 | HK-DE text `;`, header, 32 | 73.2 MB | 3,385,223 | none | 8.6 s |
| Bayern | **no** | open-data catalogue (`geodaten.bayern.de/opengeodata`) lists building outlines only; Germany-wide HK-DE from the ZSHH is sold | — | — | — | — | — | — |
| Berlin | yes | `https://gdi.berlin.de/data/adressen_berlin/atom/HKO_EPSG25833.zip` | DL-DE Zero 2.0 | HK-DE text `;`, 33 | 10.0 MB | 395,153 | all but 3 | 0.7 s |
| Brandenburg | yes, as a service | OGC API Features `ogc-api.geobasis-bb.de/datasets/gaz/collections/Hauskoordinaten` (with Berlin's; `landschluessel=12`, EPSG:25833 asked), paged by `scripts/fetch/f_ogc_hk.py` (88 pages of 10,000, 13 min) | DL-DE BY 2.0 | written as HK-DE text, 33 | 16.4 MB | 868,807 (869,978 served) | all | 1.6 s |
| Bremen | yes | `https://gdi2.geo.bremen.de/inspire/download/ALKIS_Gebaeudeadressen/data/GEBAEUDEADRESSEN_SHP_FHB.zip` | CC BY 4.0 | shapefile in a zip in the zip, 32 | 11.0 MB | 176,374 | all | 0.7 s |
| Hamburg | yes | newest `ALKIS_Adressen_HH_<date>.zip` of dataset `alkis-adressen-hamburg*` in the city's CKAN catalogue (now `…_2026-10-02.zip`, `daten-hamburg.de/opendata/ALKIS_Adressen/`) | DL-DE BY 2.0 | GML (`fme:adressen`), EPSG:25832 | 12.2 MB | 285,001 | all | 11.3 s |
| Hessen | yes | the download centre's current file of "Hauskoordinaten ohne Postalische Angaben (txt)" (REST `gds.hessen.de/INTERSHOP/rest/WFS/HLBG-Geodaten-Site/-/downloadcenter?path=…`; its path carries the day) | "kosten- und lizenzfrei", private and commercial (portal text) | HK-DE text `,` with quotes, 32 | 28.7 MB | 1,630,801 | none | 3.8 s |
| Mecklenburg-Vorpommern | yes ("HK light") | `https://www.geodaten-mv.de/dienste/alkis_hklight_download?index=0&dataset=b0828575-fe32-49bb-a703-d74e415a979c&file=HKlight.zip` | CC BY 4.0 (LAiV open data) | HK-DE text, no header, 33 | 9.1 MB | 519,370 | none | 1.5 s |
| Niedersachsen | **no** | LGLN's open-data portal and hub list no house coordinates (ALKIS by county as GeoPackage is open: a possible later source) | — | — | — | — | — | — |
| Nordrhein-Westfalen | yes | `https://www.opengeodata.nrw.de/produkte/geobasis/lk/akt/gebref_txt/gebref_EPSG25832_ASCII.zip` | DL-DE Zero 2.0 | HK-DE text `;`, 32 | 90.3 MB | 4,513,544 | none | 8.2 s |
| Rheinland-Pfalz | yes | `https://geobasis-rlp.de/data/hk/current/zip/HAUSKOORDINATEN_RP.zip` | DL-DE BY 2.0 | HK-DE text `;`, header, 32 | 26.6 MB | 1,406,086 | none | 3.5 s |
| Saarland | yes, as a service | OGC API Features `geoportal.saarland.de/spatial-objects/416/collections/GDI_ALKIS_Gebaeude:Hauskoordinaten`, paged by `f_ogc_hk.py` (135 pages of 2,500, 10 min) | DL-DE BY 2.0 (ISO metadata) | written as HK-DE text, 32 | 7.2 MB | 335,622 (335,623 served) | all but 4 | 0.6 s |
| Sachsen | yes | `https://geocloud.landesvermessung.sachsen.de/public.php/dav/files/B3HnXbDDgAkw69a/hk_sn_ascii.zip` (GET; HEAD gives 401) | DL-DE BY 2.0 | HK-DE text `;`, header, 33 | 22.2 MB | 991,191 | all | 3.3 s |
| Sachsen-Anhalt | yes | `https://www.lvermgeo.sachsen-anhalt.de/datei/anzeigen/id/258997,501/gebaeudereferenzen.zip` | DL-DE BY 2.0 | HK-DE text, no header, 32 | 17.5 MB | 664,766 | none | 2.1 s |
| Schleswig-Holstein | yes | newest `*_HK_*` set in UTM 32 of the download service `geodaten.schleswig-holstein.de/gaialight-sh/_apps/dladownload` (a job: start, ask, fetch; now `202611_HK_aus_ALKIS_ohne_PLZ_Abgleich_UTMo32`) | CC BY 4.0 | HK-DE text `;`, 32 | 16.3 MB | 955,109 | all but 2 | 2.0 s |
| Thüringen | **not read** | the portal (`geoportal.thueringen.de`) answers with a bot challenge; OpenAddresses' `https://geoportal.geoportal-th.de/hausko_umr/HK-TH.zip` (dl-de/by-2-0) is a 970-byte "Dienst nicht verfügbar" page from 2016. Not worked around | — | — | — | — | — | — |

**18.6 million** addresses with Austria's 2.51 million; **16.1 million** in Germany. Read: `register_check` (release, Windows),
the whole file streamed, peak heap 1 MB (Bremen 31 MB: its inner zip and `.shp` are read into memory). A row without a
street or a number, or outside Germany, is dropped.

**Where a state has no open house coordinates (Bayern, Niedersachsen, Thüringen)** the engine has OpenStreetMap's
addresses there: in the search through stream F's places (`addr:*` of the map), and as doors only OpenStreetMap's mapped
entrances. Coverage is per state; nothing is claimed for these three.

**Landmark check**: two well-known addresses a state, their register position against OpenStreetMap's building at
that address (`kante/engine/crates/link/examples/landmark_osm.rs` on `germany-latest.osm.pbf`, buildings as ways and
multipolygons; "in" = the point lies inside the outline):

| State | Address, register position | OpenStreetMap |
|---|---|---|
| BW | Stuttgart, Schillerplatz 4 (48.777354, 9.178051); Karlsruhe, Karl-Friedrich-Straße 10 (49.008580, 8.403515) | in Prinzenbau [Schillerplatz 4]; in Rathaus [same] |
| BE | Rathausstraße 15 (52.518527, 13.408217); Platz der Republik 1 (52.518594, 13.375518) | in Rotes Rathaus; in Reichstagsgebäude [both same] |
| BB | Potsdam, Alter Markt 1 (52.394826, 13.060431); Cottbus, Neumarkt 5 (51.760607, 14.332133) | in Stadtschloss; in Rathaus [both same] |
| HB | Bremen, Am Markt 21 (53.075848, 8.808242); Bremerhaven, Hinrich-Schmalfeldt-Straße 42 | in Rathaus; in Stadthaus 1 [both same] |
| HH | Rathausmarkt 1; Platz der Deutschen Einheit 1 | in Rathaus; 1.4 m from the Elbphilharmonie [both same] |
| HE | Darmstadt, Luisenplatz 5 (49.872231, 8.651431); Wiesbaden, Schlossplatz 6 (50.081925, 8.241903) | in Luisencenter [same]; in Neues Rathaus [Schloßplatz 6] |
| MV | Rostock, Neuer Markt 1; Schwerin, Am Markt 14 (53.628925, 11.415404) | in Rathaus; in Rathaus Schwerin [both same] |
| NW | Düsseldorf, Marktplatz 2 (51.225989, 6.771526); Münster, Prinzipalmarkt 10 (51.961631, 7.628013) | in Rathaus; in Historisches Rathaus [both same] |
| RP | Koblenz, Willi-Hörter-Platz 1 (50.359908, 7.597840); Trier, Am Augustinerhof 1 (49.751970, 6.634664) | in the building [same]; in Theater Trier [same] |
| SL | Saarbrücken, Rathausplatz 1 (49.234898, 6.996485); Saarlouis, Großer Markt 1 (49.316348, 6.750357) | in Rathaus St. Johann; in Rathaus Saarlouis [both same] |
| SN | Leipzig, Markt 1 (51.340472, 12.375182); Leipzig, Martin-Luther-Ring 4 (51.335795, 12.372073) | 0.1 m from Altes Rathaus [same]; in Neues Rathaus [Martin-Luther-Ring 4/6] |
| ST | Halle, Marktplatz 1; Magdeburg, Alter Markt 6 | in Ratshof; in Altes Rathaus [both same] |
| SH | Kiel, Fleethörn 9; Lübeck, Breite Straße 62 | in Rathaus Kiel; in the building [both same] |

Every point lies inside (or within 1.4 m of) the building OpenStreetMap gives that address. Points that are in the right
building where OpenStreetMap has another or no address: Heidelberg Marktplatz 10 (Rathaus, unaddressed), Dresden
Dr.-Külz-Ring 19 (Neues Rathaus, mapped as Rathausplatz 1), Mainz Jockel-Fuchs-Platz 1 (Rathaus, mapped as Am Rathaus 1,
which the register also has 1.2 m away), Kassel Obere Königsstraße 8 (1.3 m from the unaddressed Rathaus). Frankfurt
Römerberg 23 lies in the Römer's neighbouring house (Römerberg 25 in OpenStreetMap).

OSM `addr:*` remains the uniform fallback.

**Read as addresses: quality A and B only** (`kante_link::register_de`). HK-DE's quality C is the cadastre's own
numbering ("katasterinterne Hausnummern", farmsteads and sheds without an address; HK-DE's description), not an
address: Baden-Württemberg's are eight digits made of the UTM easting's and northing's last four (the file's row
`…;C;08;…;Kirchzarten;0000;;22928;Keltenring;39753003;;32;423975.…;5313003.…`). Left out in the files of 14 Dec 2026:
BW 291,936 (291,919 of them five digits or more), NW 49,570, RP 2,079, SL 713 (number "0"), MV 127; none in the other
states (Bremen's shapefile has A and B; Hamburg's GML and Brandenburg's gazetteer are official addresses only). An
addition is kept apart from the number where gluing would make another one: a sub-number after a slash
(Baden-Württemberg's "13/1", 267,583 rows), a fraction or a bracket after a space ("32 1/2", "13 (134)": HE 508,
SH 237, RP 169, SN 71, NW 10, SL 2); letters stay joined ("16a").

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

**The kept heights for Germany and Austria: 2.41 GB of disk (measured on the DACH walk graph, stream F2, 14 Dec
2026; first estimated from four regions at about 1.8 GB, below).** The build keeps
exactly the pixels the walks read, beside each region's URL (`raw/de/dem/terrain.bin`, `raw/at/dem/terrain.bin`;
`kante_elevation::mercator::MercStore`): 4 bytes a pixel and 20 a block of 8 × 8 with any pixel kept. Which pixels
those are follows from the walk graph alone, not from the heights, so no tile has to be read to count them:
`kante/engine/crates/elevation/examples/kept_estimate.rs` runs the step's own collecting pass (`mercator::Collect`,
as `step::terrarium` does) over a `walkgraph.bin` at Mapterhorn's grid (zoom 12, 512 px: 11.8 m a pixel at 52° N,
13.0 m at 47° N). The graphs were built with this branch (`kante build --regions de|at --only osm`, WSL) from the
Geofabrik extracts in `dach-data\raw\osm`; Switzerland's is the reference build's (its own model answers there, so
its row only shows the same measure in the Alps).

| Graph | Walk nodes | Km of walk edge | Pixels (in blocks) | Store | B per node | B per km of edge | B per km² |
|---|---:|---:|---:|---:|---:|---:|---:|
| Bremen (flat, city state, 419 km²) | 105,348 | 6,196 | 908,162 (33,974) | 4.3 MB | 41 | 696 | 10,291 |
| Berlin (flat, city, 891 km²) | 733,724 | 28,373 | 3,069,287 (99,575) | 14.3 MB | 19 | 503 | 16,014 |
| Oberbayern (Munich to the Alps, 17,530 km²) | 1,379,298 | 135,282 | 20,367,037 (1,060,693) | 102.7 MB | 74 | 759 | 5,858 |
| Austria (83,879 km²) | 3,644,618 | 503,989 | 80,071,522 (4,361,693) | **407.5 MB** | 112 | 809 | 4,858 |
| Switzerland, for comparison | 5,210,556 | 473,634 | 68,736,179 (3,341,859) | 341.8 MB | 66 | 722 | 8,247 |

Bytes per km of walk edge is the steady measure (503 in Berlin, where close ways share pixels, to 809 in the Alps,
whose long trails do not); per node it varies sixfold and per km² threefold. Germany's walk edges, from its candidate
way references (stream D's counts in map-build.md: 117.59 M; Oberbayern's 7.50 M and Austria's 28.20 M make 18.0 and
17.9 m of edge a reference), come to about 2.1 million km; at 503–759 B/km (flat Berlin to Oberbayern) that is
**1.1–1.6 GB, about 1.4 GB for Germany**, and with Austria's measured 0.41 GB **about 1.8 GB (1.5–2.0 GB) for both**.

**Measured** once stream D's DACH walk graph was built (`~/dach/d/dach-built/built/walkgraph.bin`: 29,193,414 nodes,
3,313,323 km of walk edge; `kept_estimate … 0 /mnt/c/Users/samue/dach-data/ch/raw/dem/terrain.bin`, the Swiss model's
kept heights answering first as in the step): **476,247,270 pixels in 25,202,217 blocks, 2,409.0 MB** (727 B per km of
edge, 82.5 per node); without the Swiss model 2,679.7 MB. Less Austria's 407.5 MB that leaves about 2.0 GB for
Germany and the border cuts: the four-region estimate was low because Germany's walk edges are longer (some 2.3 million
km once Switzerland's and Austria's are taken off) and cost more a km (about 860 B) than the flat-north-to-Oberbayern
range assumed. The collecting pass of the time peaked at 11.9 GB resident (`/usr/bin/time -v`, with the 3.5 GB graph
mapped), as the elevation step did (13.9-14.1 GB, 9 GB of it anonymous, 1:50-2:15 warm).

**The step in bands** (`kante/engine/crates/elevation/src/bands.rs`, 23d3d425): each model's grid is cut into bands of
block rows about 5 km high; walk nodes and ground edges are bucketed by band, and band after band the pixels are
collected, filled from the store kept or the tiles, and appended to part files copied into the store at the end (the
same bytes as the store made whole); the mapped graph's and stores' pages are let go as they are read (`MADV_DONTNEED`).
On D's DACH graph (`flock heavy.lock`, `MemoryMax=12G`, warm): 1:29-1:57 and 3.8 GB resident, 1.2 GB anonymous (the
first version; the last fixes measured 1.6 GB with a trial store format, not re-measured with this one). `slopes.bin`
and the Swiss store the same bytes on DACH, and `slopes.bin`/`terrain.bin` on the Swiss map (7.0 s and 0.6 GB there
against 7.8 s and 2.7 GB).

**What a serving engine touches** (stream J's file-backed check): the kept heights are build input only (0 pages).
`slopes.bin` (16 B an edge, 627 MB for DACH) is not read by walk routing (the slope costs are in `walkindex.bin`'s
arcs); it is read for the edges of the path chosen (a few pages a query) and once whole at the first `GetMeta`
(`sloped_edges` in `server/src/api.rs`).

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
| 5 Addresses | The house coordinates of 13 states (§5); OSM in Bayern, Niedersachsen, Thüringen | BEV Adressregister |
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
- **House coordinates of Bayern, Niedersachsen, Thüringen:** not open (Thüringen's portal not reachable without a
  browser); OpenStreetMap's addresses there (§5).
- **Geocoders:** BKG needs a key; no BEV endpoint found.

## Verification caveats

- **Deep links** were not confirmed in a browser.
- **MVO file contents** are uninspected, since I have no account. Transitous's repository contains a shared login for this portal; I did not use it.
- **Per-country OSM tag counts:** `taginfo.geofabrik.de` returned 429 after about 45 HEAD requests to Geofabrik. Downloads were unaffected, but keep the server script's request rate low.
- **HEAD vs GET:** MOTIS, the Sachsen address file and OpenAddresses reject HEAD but serve GET.
