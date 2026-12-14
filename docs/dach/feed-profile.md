# Feed profile: DELFI, zHV, Swiss, ÖBB, Wiener Linien (measured 2026-12-14)

**Inputs:** DELFI GTFS (valid 2026-11-28 to 2027-03-31), zHV of 2026-12-14, Swiss GTFS **2027** (2026-12-13 to 2027-12-11), ÖBB GTFS 2026 (ended 2026-12-12), Wiener Linien (WL).

**Definitions:**
- *Called*: appears in `stop_times`.
- *k3 station*: the first three parts `de:AGS:station` of a `de:` id, with a trailing `_G` removed.
- *Engine station*: `parent_station`, or the stop itself, as in `build_stops`.
- *Pattern*: `route_id` plus the ordered `stop_id|pickup|drop_off`, the key of `patterns::build_patterns`.
- *Normal Wednesday*: service day 2027-01-20.

**Reproduce:** the scripts are in `C:\Users\samue\dach-data\profile\scripts`. Run `load.py` and `build_summaries.py`, then `q.py <work> NN_*.sql`, `match.py <work> ch de 2027-01-20 2026-12-13 2027-03-31`, `match.py <work> oebb de 2026-12-09 2026-11-28 2026-12-12` and `stream_checks.py <zip>`. Their output is in `..\out_*.txt`.

## 1. DELFI stops and ids (`01_delfi_stops.sql`, `05a_ids.sql`, `11_g_suffix.sql`)

| location_type | stops | with parent | with platform_code |
|---|---|---|---|
| 0 | 505,999 | 9,773 | 103,268 |
| 1 | 4,045 | – | 0 |
| 2 | 28,996 | 28,996 | 9,374 |
| 3 | 9,930 | 9,930 | 6 |

- **Few parents:** of 498,308 called stops, only 8,618 have a `parent_station`. Engine grouping gives 474,403 stations; k3 grouping gives 241,435. Where both exist, k3 equals the parent for 21,578 of 48,699 children. The rest have a parent ending in `_G` (1,827) or a non-`de:` id (25,646).
- **`de:` id lengths:** 5 parts 471,486, of which 123,821 have an empty area (`de:x:y::q`); 4 parts 15,209; 3 parts 17,134.
- **Numeric ids** (`000000000012`): 41,510, of which 16,128 are called quays. Hamburg Hochbahn buses alone account for 805 k rows at them.
- **`_G` twins:** 36,376 ids end in `_G` (4,199 in `_G_G`). 36,271 have a twin without the suffix, and in 33,556 pairs both are called. Median distance 0 m, same name 93 %, same platform 91 %. The p95 distance is 31 km, so some coordinates are wrong.
- **Foreign ids:** `pl` 1,307, `cz` 1,165, `at` 391, `NL`/`nl` 259, `ch` 251, `be` 143, `fr` 78, `lu` 26, `it` 5, and the typos `p:` and `cz_55206:`.
  - The 251 `ch:` ids are 171 station-level `ch:1:sloid:N` (`ch:1:sloid:10` is Basel SBB) and 80 BVB-style ids (`ch:23005:27:3:11`).
- **Coordinates:** none empty or zero.
- **Rail and platforms:** of 2.58 M rail rows, 1.36 M are at 5-part quays, and 91 % of those have a platform code. 0.98 M are at 3-part station ids, which never have one; Frankfurt (Main) Hbf (`de:06412:10_G`) is one station-level stop for every train.
  - Share of rows with a platform code, by route type: 101 38 %, 102 36 %, 106 44 %, 109 52 %, 2 90 %, 1 93 %, 0 55 %, 3 42 %, 700 11 %, 1000 0 %.

## 2. zHV join (`02_zhv_platforms.sql`)

zHV has 289,331 S, 136,730 A and 546,413 Q rows, all with coordinates.

- **Exact DHID match** for the 498,308 called DELFI stops: Q 428,538 (86 %), S 11,859, A 825, none 57,082.
- **The 57,082 without a match:** `_G` 34,734, numeric 14,412, `::` 2,321, other 5-part 2,306, foreign 3,206, short 103.
- **Empty-area ids:** for 117,982 of 121,746 called `de:x:y::q` ids, zHV has a quay with the same station and quay number in a named area.

| DELFI vs zHV coordinate, same id | n | median | p95 | p99 | > 50 m |
|---|---|---|---|---|---|
| Q | 428,540 | 0.0 m | 0.5 m | 29 m | 2,527 |
| S | 11,859 | 0.0 m | 71 m | 201 m | 915 |
| A | 827 | 0.0 m | 64 m | 187 m | 61 |

**Single-stop stations:**
- 68,358 called k3 stations have one called DELFI stop. For 19,680 of them zHV has two or more quays, and 2,710 of those use a station-level id.
- Overall, zHV has 59,957 more quays than DELFI calls.
- Rail: 7,810 stations; 3,502 have one stop, and 1,779 of those have two or more zHV quays (`de:04011:13927` Bremen Hbf).

## 3. Size and shape for the engine (`03_engine_shape.sql`, `04_calendar_misc.sql`)

| | DELFI | Swiss 2027 | ÖBB | WL |
|---|---|---|---|---|
| trips | 3,637,513 | 1,135,461 | 15,165 | 141,490 |
| stop_times rows | 76,340,463 | 18,281,536 | 174,124 | 2,695,861 |
| patterns | 315,204 | 45,775 | 5,240 | 1,714 |
| (pattern, time vector) | 436,234 | 83,194 | 6,130 | 8,008 |
| max stops per trip | 254 | 79 | 51 | 49 |
| trips / rows on Wed 2027-01-20 | 788,976 / 16.0 M | 205,047 / 3.08 M | – | 34,614 / 0.63 M |

**Patterns:**
- Trips per pattern: median 2, p99 192, max 2,358. 136,637 patterns have a single trip.
- Time vectors per pattern: median 1, p99 7, max 169.

**(pattern, position) entries per stop:** maximum 2,351, so none exceeds 4,096. The top 20:

| Stop | Entries | Stop | Entries |
|---|---|---|---|
| Köln Hbf | 2,351 | Frankfurt Hbf | 2,249 |
| Hamburg Hbf | 1,624 | Hannover Hbf | 1,616 |
| Nürnberg Hbf | 1,502 | Augsburg Hbf | 1,420 |
| Frankfurt Flughafen Fernbf | 1,368 | Erfurt Hbf | 1,127 |
| Mainz Hbf | 956 | Würzburg Hbf | 947 |
| Hamburg-Altona | 910 | Hamburg-Harburg | 899 |
| Kassel-Wilhelmshöhe | 893 | Hamburg Dammtor | 891 |
| Köln Messe/Deutz | 879 | Halle Hbf | 848 |
| Leipzig Hbf | 827 | Basel Bad Bf (`ch:1:sloid:90`) | 816 |
| Mannheim Hbf | 803 | Bremen Hbf | 781 |

- **Per k3 station:** Mannheim 3,004, Düsseldorf 2,782, München Hbf 2,616. The Swiss parent of Zürich HB already has 5,669.
- **Calendars:**
  - 22,874 services, all in `calendar.txt`, all over one date range.
  - `calendar_dates` has 174,301 additions and 194,358 removals.
  - Active days per service: p10 4, median 26, p90 95, max 124.
  - 574 k trips run on a single day.
- **frequencies.txt:** 30 rows with 60–65 s headways.
- **Route types (trips):** 3 2.42 M; 0 361 k; 700 223 k; 715 (on-demand) 208 k; 1 150 k; 106 84 k; 109 67 k; 900 49 k; 101 15 k; 4 14 k; 400 9.7 k; 100 7.9 k; 1300 7.4 k; 102 6.9 k; 704 6.4 k; 405 5.6 k; 1000, 201, 2, 5, 701, 103 under 2.2 k each.
- **Train numbers:** every rail trip has a numeric `trip_short_name`, zero-padded to 6 digits (`002587`).
- **Trip fields:** `trip_headsign` is filled on 99.9 % of trips. `block_id` is on 466 k bus trips and some rail.
- **Agencies:** 1,211 agencies with numeric ids, all `Europe/Berlin`. The Swiss agencies also say `Europe/Berlin`; ÖBB and WL say `Europe/Vienna`.
- **transfers.txt:** 1.09 M rows.
  - Type 2: 1,072,446 — stop-only 1,053,701, route-restricted 18,742, trip-restricted 3.
  - Type 1: 21,424. No type 4.
  - All endpoints are quays.
- **Accessibility and extras:**
  - `pathways.txt` has 294,697 rows at 3,994 stations; `levels.txt` has 12.
  - Shapes cover all but 241 trips.
  - `wheelchair_accessible` is 0 everywhere; `bikes_allowed=1` on 72,940 trips.
  - 806 routes have colours.

## 4. DELFI and the Swiss feed (`match.py`, `06`–`08_*.sql`)

**Stations:**
- DELFI calls 183 `ch:1:sloid:` ids. 170 equal a Swiss parent `Parentch:1:sloid:N` (median 0.3 m apart); the other 68 `ch:` ids are within 300 m of a Swiss parent.
- The Swiss feed has 240 German `80…` UIC parents (`Parent8001093`) and 351 ids like `8014228_gen:missingSLOID_pf:10`.
  - 232 of the 240 have a DELFI station within 300 m, but only one DHID contains the UIC number.
- The Swiss feed also gives SLOIDs to German stops: 3,463 of its stations are within 300 m of a DELFI `de:` station.

**Trains on 2027-01-20:**
- **Strict match:** two or more paired stations, the same mode class, and every common station within ±2 min. This gives 17,052 pairs (9,758 Swiss and 10,139 DELFI trips).
  - 15,237 pairs are buses, mostly German regional lines (SBG Waldshut, Konstanz, Singen, Lindau).
  - **7,778 Swiss-feed trips call only at stations paired with `de:` stations.**
- **Rail:** 1,815 pairs.
  - The train-number rule (digits, leading zeros stripped) finds 1,385 pairs, of which 1,377 also pass the time rule.
  - The time-only pairs are mainly NE-Zug VVS, whose DELFI `trip_short_name` (`1100077`) is not the train number, plus a few false hits.
- **Extent of the rail pairs:** same stops 1,091; DELFI longer 354; Swiss longer 107; each has stops the other lacks 263.
- **Splitting:** the Swiss feed splits S6 and S62 into a "Grenzverkehr" leg and a domestic leg. DELFI splits international trains at operator changes: 1,208 chain links among 708 numbers.
  - DELFI also contains 556 duplicate rail pairs: same number, two or more stations at the same minute (ÖBB EC 95 under routes `88` and `EC`; ODEG under two agency names).
- **Calendars, 13 Dec to 31 Mar:** of the 1,377 pairs, 618 have identical calendars, and 24.4 % of trip-days disagree, mostly days on which only DELFI runs the trip. Counted per train number and day instead, 115,922 number-days are only 1,257 Swiss-only and 338 DELFI-only.

| Swiss feed | DELFI |
|---|---|
| EC 95 Zürich HB→Bregenz (6 stops) | SBB Zürich→St. Margrethen (5) + ÖBB St. Margrethen→Lindau-Reutin twice |
| EC 150 Como→Basel Bad Bf (9) | Trenitalia Milano→Chiasso + SBB Chiasso→Basel SBB (7) + DB Basel SBB→Basel Bad (2) + DB →Frankfurt (6) |
| EC 4 Basel SBB→Basel Bad Bf (2) | DB Basel SBB→Hamburg (11) |
| ICE 76 Basel SBB→Basel Bad Bf (2) | DB Basel SBB→Hamburg (13) |
| EC 458 Basel Bad Bf→Zürich (3) | DB Děčín→Basel SBB (18) + SBB Basel SBB→Zürich (2) |
| IC 1181 Singen→Zürich (3) | DB Singen→Schaffhausen (2) + SBB Schaffhausen→Zürich (2) |
| IC 1184 Schaffhausen→Singen (2) | DB Schaffhausen→Böblingen (15) |
| S6 87800 Basel SBB→Zell, two trips (2 + 17) | one trip (18) |
| S62 19774 Singen→Schaffhausen, two trips (5 + 2) | one trip (6) |
| S14 23802 Weinfelden→Konstanz (9) | identical, number `023802` |
| IR75 2107 Zürich→Konstanz (7) | identical |
| S9 18919 Schaffhausen→Uster (23), Swiss domestic | identical, agency SBB |
| RE7 17008 Basel Bad Bf→Karlsruhe (29) | identical |
| RE55 3200 Ulm→Donaueschingen (19), all in Germany | identical |
| RB46 8044 Böblingen→Dettenhausen (12) | identical stops, number `1100077` |

Zürich–Wien appears in the Swiss feed as EC 163/164 to Feldkirch (4 stops) and is not in DELFI. DELFI has 2,745 trips of agencies named "SBB".

## 5. DELFI, ÖBB and Wiener Linien (`09_at_ids.sql`, `10_oebb_pairs.sql`)

- **ÖBB ids:** quays are IFOPT (`at:41:3087:0:1`); parents carry a `P` prefix (`Pat:41:3087`, `Pde:02000:80953`).
  - Of ÖBB's 70 called German quays, 39 match DELFI exactly, all 70 share a k3 station with DELFI, and 64 are in zHV.
- **DELFI's 391 `at:` ids:** 175 are station-level, and 167 of them map to an ÖBB `Pat:` parent once the `P` is dropped. The 216 quay ids (Salzburg and Tyrol buses) match no ÖBB id.
- **Wiener Linien:** 4,198 quays `at:49:…:0:n`, with no `location_type`, parent or platform columns, and basic route types 0, 1 and 3.
  - None equals an ÖBB id. 49 of its 1,767 stations share the station part with ÖBB, but the quay numbers differ (Meidling: WL `:0:7`, ÖBB `:0:1`…`:0:18`).
- **Trains on 2026-12-09 (strict rule):** 524 pairs, all rail (425 ÖBB, 389 DELFI trips).
  - Numbers are equal in 402. ÖBB writes `RJX 1150`, and some variants have 5-digit numbers (`RJX 19962` against `262`).
  - Extent: same 258, DELFI longer 81, ÖBB longer 23, each lacks some 162.
  - ÖBB cuts at Freilassing; DELFI splits at Salzburg. EC 212 is ÖBB Klagenfurt→Freilassing (15) against DELFI ÖBB Klagenfurt→Salzburg (14) + DB Salzburg→München (5).
  - Calendars over 28 Nov–12 Dec: 280 of 524 identical; 13 % of trip-days disagree.
- DELFI has 3,061 ÖBB trips, and 1,124 of them never call at a `de:` stop.

## 6. What would break or mislead `import.rs`

- **Stations:** `build_stops` groups by `parent_station`, so it would make 474 k stations, Hauptbahnhöfe split into 2–35 each.
- **No ATLAS points:** there is no `original_stop_id` or `didok`. `is_edge` then hangs on `platform_code`, so 399,438 of 498,308 called stops get `Precision::Station`.
- **Duplicate stops:** the 36 k `_G` twins and 41.5 k numeric ids are separate stops for the same quays.
- **Transfers:** the 18,742 route-restricted transfers lose their restriction (they become `specific` with no trip), and type 1 is only counted. `block_id` is never read.
- **Frequencies:** 60–65 s headways are raised to the 300 s `min_headway`.
- **Times:** 18.9 M rows have one-digit hours (`6:15:00`); `parse_time`'s slow path accepts them. 2.3 M rows are at or beyond 24 h, 57 beyond 48 h (maximum 90:55), and 89 k trips start after 24:00.
- **Clean:** no BOM (the other feeds have one), CRLF, no field-count errors, no U+FFFD. Trips are contiguous and sequences increase. No duplicate trip ids or dangling references, and no empty times. Every route type maps in `mode_of`, though basic and extended types are mixed. `trips.txt` is 312 MB, under the 2 GiB guard.

## What this means for the join

- Group German stops by DHID k3 with `_G` stripped. `parent_station` covers 1.7 % of called stops.
- zHV is the platform source:
  - It joins 86 % of called stops exactly, median 0 m apart.
  - It could add quays at about 19.7 k single-stop stations, 1.8 k of them rail.
- Station ids barely overlap between feeds. The only id links are 170 Swiss SLOIDs in DELFI, ÖBB's DHIDs and the `Pat:`→`at:` rule. Everything else needs a spatial and name match; within 300 m, that found 232 of the 240 German stations in the Swiss feed.
- The Swiss feed carries about 7.8 k purely German trips a day, and DELFI carries Swiss and Austrian runs. Dedup covers whole regions, not only border trains.
- Train key: number (digits, leading zeros stripped) + service day + two or more shared stations at matching times. For rail it agrees with the time rule on 1,377 of 1,385 pairs. Buses need the time rule.
- Every feed splits trains at different points (Swiss: border legs; DELFI: operator changes; ÖBB: first German station). Dedup has to cut and stitch segments, not only drop trips.
- Compare calendars per number and day, not per trip: 1.4 % disagreement per number against 24 % per trip.
- Calls at station-level ids (3-part DHIDs, Frankfurt Hbf) need platforms from zHV, OSM or the other feed.
- Austria has no current open national feed. The ÖBB file is a structural guide only.
- Engine limits hold: at most 2,351 per stop and 3,004 per k3 station, against the 4,096 fast path. DELFI's 124-day validity sets the rebuild cadence.
