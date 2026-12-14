# Search measurements

## Method

The Swiss comparison uses the Search and Reverse rows of `kante/tools/compare/same-requests.jsonl` with
`same.py`. Both release binaries use the same Swiss timetable, map, address and name files and picture
cache. Only the timetable and search steps are needed for these two calls. The four site suites use
`npm run search-eval -- --suite NAME --kante URL --fresh --check`. The checked-in kinds baseline predates
tag search, so compare that suite's recorded engine responses with the run against main as well.

For Germany and Austria the cases come from the source files before indexing. From the repository root,
using a separate empty output directory per country, run

```sh
uv run --no-project --python 3.12 --with osmium python -I tools/search-eval/dach.py de "$DE" \
  "$OSM/berlin-latest.osm.pbf" "$OSM/bremen-latest.osm.pbf" "$OSM/freiburg-regbez-latest.osm.pbf" \
  --gtfs "$GTFS_DE/delfi.zip" --swiss "$SWISS/gtfs/gtfs.zip"
uv run --no-project --python 3.12 --with osmium python -I tools/search-eval/dach.py at "$AT" "$OSM/austria-latest.osm.pbf" \
  --gtfs "$GTFS_AT/oebb-2026.zip" --gtfs "$GTFS_AT/wienerlinien.zip"
cd kante/engine
cargo run --locked --release -p kante-search --example dach-eval -- "$DE" \
  "$OSM/berlin-latest.osm.pbf" "$OSM/bremen-latest.osm.pbf" "$OSM/freiburg-regbez-latest.osm.pbf"
cargo run --locked --release -p kante-search --example dach-eval -- "$AT" "$OSM/austria-latest.osm.pbf"
```

Omit the map arguments on the Rust command to use the `search-places.bin` in the case directory, for
example one made by the server build with registers. The example writes only its own `eval-stations.bin`
in that mode. Keep the generated TSVs outside the repository.

- Reservoir samples of OpenStreetMap nodes, seed 20261214. Exact and rewritten street plus number and
  postcode, without a position hint. A hit needs the exact number suffix and a point within 60 m. Reverse uses the same
  criterion 3 m north of a sampled house, so a nearer business can count as a miss.
- Kind queries ask for the node's amenity tag within 1.5 km from a point offset by 0.001° each way. Scored
  by OSM id, including unnamed, private and unindexed nodes in the denominator.
- Station names are grouped by the first three fields of DELFI and Austrian stop ids and four fields of Swiss SLOIDs. Without GTFS, OSM railway
  stations and halts stand in. The fixture treats all stations as rail with equal weight. Names and a
  transposition in a long word are queried with the same offset, scored by id. Ambiguous town stems are
  sampled from actual station names and count within 5 km.
- One warm-up, then three passes over the same cases. Times are in-process with the indexes mapped,
  excluding input parsing and scoring the answer. Size includes both files and counts stations, named
  places, streets and houses in the denominator. Tag-only points add bytes but do not count as entries.


## Measurements on Windows, 14 December 2026

Release profile, LTO off, eight codegen units, three Rayon threads. These are source-sampled checks of
search on the maps above. They do not measure timetable import, routing or real-world address coverage.
The 2026 ÖBB feed is used for names only. The German test includes Swiss stops, including a query for
Freiburg near Fribourg. The three German map extracts cover Berlin, Bremen and the Freiburg district.

| Top-three hits (reverse has one answer) | Germany, OSM | Austria, OSM |
|---|---:|---:|
| Address with postcode | 80/80 | 80/80 |
| Rewritten street | 79/80 | 80/80 |
| Kind nearby | 66/80 | 61/80 |
| Reverse | 69/80 | 58/80 |
| Station | 60/60 | 60/60 |
| Typo | 60/60 | 58/60 |
| Ambiguous town | 10/10 | — |

| Map-only build | Germany | Austria |
|---|---:|---:|
| Stations | 276,500 | 2,764 |
| Bytes on disk | 125,755,511 | 189,644,973 |
| MB per million entries | 75.9 | 64.8 |
| Search p50 / p95, µs | 130 / 1,503 | 90 / 586 |
| Kind p50 / p95, µs | 18 / 45 | 11 / 22 |
| Reverse p50 / p95, µs | 10 / 50 | 9 / 36 |

The map-only test builds one places index per country. The server additionally partitions Germany
by state. For a server build, copy the generated cases.tsv and stations.tsv into its built directory,
pass that directory to dach-eval without maps and keep the raw maps and registers in the layout of
[contracts.md](contracts.md). The station fixture counts every station as rail, so its absolute station
rankings can change when a timetable importer supplies weights and modes.

### Registers and combined coverage

The German build adds Berlin's 395,153 official coordinates. The Austrian build adds 2,511,669 BEV
addresses. The combined build uses these maps and registers plus the Swiss and Liechtenstein maps,
Swiss register, locality directory, names and pictures. Each replay uses the same stations as its
single-region run. The two mixed runs therefore have different station file sizes. The place-building
module was exercised with the shared register readers before integration. A separate server release run
with `KANTE_MEM=1 kante build --regions de,at --only search-places` on the same inputs took 96.4 s,
peaked at 1,984 MB of heap and wrote 295,726,846 bytes. The manifest contained no Swiss inputs.

| Top-three hits | Germany | Austria |
|---|---:|---:|
| Address, exact number spelling | 77/80 | 76/80 |
| Address, ignoring case and spaces in the number | 80/80 | 79/80 |
| Rewritten street, exact number spelling | 76/80 | 79/80 |
| Rewritten street, ignoring case and spaces in the number | 80/80 | 80/80 |
| Kind nearby | 66/80 | 61/80 |
| Reverse, exact number spelling | 66/80 | 50/80 |
| Reverse, ignoring case and spaces in the number | 67/80 | 51/80 |
| Station | 60/60 | 60/60 |
| Typo | 60/60 | 58/60 |
| Ambiguous town | 10/10 | — |

These counts were the same with one and three regions. Counting each original case once and requiring
exact house-number spelling, Germany had 415/450 hits (92.2%) and Austria 384/440 (87.3%). Allowing only
case and space differences in the numbers gives 423/450 (94.0%) and 389/440 (88.4%).
Some exact suffixes differ because the register
uses “7A” where the map uses “7a”, or “4 - 8” where the map uses “4-8”. The second metric keeps the
number boundary and all punctuation. Reverse is measured from OSM positions, so replacing the map point
with a nearby register point can change the nearest result. Set `KANTE_EVAL_MISSES=1` to inspect misses
locally. The experiment does not establish which source has the more accurate entrance.

| Measurement | DE | Combined, DE cases | AT | Combined, AT cases |
|---|---:|---:|---:|---:|
| MB per million entries | 77.8 | 63.7 | 64.3 | 61.3 |
| Search p50 / p95, µs | 93 / 595 | 251 / 1,866 | 120 / 755 | 260 / 1,851 |
| Bounded address p50 / p95, µs | 67 / 305 | 91 / 499 | 162 / 1,016 | 194 / 1,299 |
| Kind p50 / p95, µs | 16 / 32 | 20 / 73 | 15 / 26 | 18 / 45 |
| Reverse p50 / p95, µs | 9 / 29 | 11 / 41 | 10 / 40 | 13 / 67 |

Bounded address uses the same request with a 1.5 km box around the offset point. Each part has a
record of its occupied bounds so only intersecting parts need a vocabulary lookup. The test
`a_swiss_street_survives_five_thousand_german_namesakes` checks that a nearby Bahnhofstrasse or
Bahnhofstraße stays in the top three from both Zürich and Bremen with and without the box. A request without
a box still searches the other regions. The timing samples were taken under varying load on a shared
machine. The German maps are a subset, so these are not national scale measurements.

Separate NRW register-only check, without OSM or stations, used 4,513,544 points and produced
4,513,510 house entries and 195,518 streets in 117,405,849 bytes. This register has no postcode column.
A matching map entry supplies the missing postcode before deduplication when both are present.

### Swiss-only gate

Against the shared Linux reference at `31b4cd9f`, all 373 Search and 300 Reverse calls were identical.
For comparable timings on Windows, a local build of main at `3088114d` and the regional build on the
same machine also matched on all 673. One pass of `same.py` over localhost measured Search p50/p95 of
0.49/1.58 ms on main and 0.52/1.54 ms here, Reverse 0.25/0.29 ms and 0.27/0.34 ms. Other builds shared
the machine. These numbers exclude other methods.

| Site suite | Cases | Result |
|---|---:|---|
| main | 2,077 | Page top three 91.1%, engine 80.2%, no losses against the recorded baseline |
| li | 140 | Both 100%, no losses |
| kinds | 300 | Recall at 40 of 97.7%, same responses as local main |
| reverse | 500 | 85.0% same place, 67.0% exact label, same responses as local main |

The saved suite responses also contain GetMeta, which now reports regions. Excluding it, the only changed
lists were nine Search responses in main. Splitting station and map candidates gives each part its own
budget when the engine drops words to find alternatives. The first result stayed the same. For three
requests for Chemin de Bethléem 7 the next suggestions were other addresses instead of the street.
For the two spellings with Fribourg and the Jestetten, Baden and Blankenburg queries, changes started
at rank 8 or lower. No evaluated target fell out of the top three.

The Swiss map file was 219,523,535 bytes and stations 4,664,713 bytes. The places build took 31.2 s
and 1,635 MB peak heap with 3,260,608 houses and 234,475 streets. A refresh of the 35,547 stations took
0.1–0.4 s and 57 MB peak heap (`KANTE_MEM=1`). The round-trip test compares the places file byte for
byte before and after two station builds.

### The thirteen German states' registers: what the search meets (from stream F2)

`kante_link::register_de` now reads every state that publishes house coordinates (docs/dach/data-sources.md §5:
16.1 million addresses; Bayern, Niedersachsen and Thüringen publish none, so the search has OpenStreetMap's addresses
there only). It hands on the files as they are; what differs between them, counted in the files on 14 December 2026:

| Quirk | States | Count |
|---|---|---|
| No postcode at all (the `Row` has an empty `postcode`; a map entry has to supply it) | BW, HE, MV, NW, RP, ST | 3.4 M, 1.6 M, 0.5 M, 4.5 M, 1.4 M, 0.7 M rows (all) |
| Postcodes (column 20, or the service's) | BB, BE, HB, HH, SL, SN, SH | all but 3 (BE), 4 (SL), 2 (SH) |
| Street abbreviated `…str.` | MV, NW (and a few in BW, SL, BE) | MV 142,168 of 241,935 street-type names (59 %), NW 436,217 of 2,474,863 (18 %); BW 780, SL 130, BE 4 |
| Municipality with a title after a comma: "Kiel, Landeshauptstadt", "Rostock, Hanse- und Universitätsstadt", "Halle (Saale), Stadt" (the `municipality`; the reader uses it as `locality` where the file has no postal locality) | MV, SH, ST | MV 283,524 rows, SH 136,831, ST 528,500 |
| House-number addition in its own column (the reader joins it: "12" + "a" = "12a") | all text files | e.g. NW 538,155, BW 394,622, SH 176,742 rows |
| Postal locality (`postonm`, column 21) as `locality`, the municipality besides | SN, SL, BB (from the service), BE (the city) | |
| Municipality is the postal name; no separate municipality | HB (`onm`) | |
| Municipality "Hamburg", locality from the file | HH (GML) | |
| District (`ott`, the Ortsteil) in `district` where the file has it | BE, BB, SN, HB, … | |

So for an address query: normalise `str.` ↔ `straße` (MV, NW), drop a `, <title>` tail from municipality names (MV, SH,
ST), and take the postcode from a map entry where the register has none (six states).

## Second pass, 14 December 2026

### Audit of the 91 sampled misses

The same OSM cases, register snapshots (Berlin and BEV), spelling requirement and distance cutoffs
as above give **422/450 in DE (93.8%)** and **396/440 in AT (90.0%)** after the changes. The old
and new scores use the same small station fixtures. The larger joined timetable is tested separately.
Run `dach-eval` with `KANTE_EVAL_MISSES=1` to print the original query, target and reason for each miss.

| Original failure | DE | AT | What the replay showed |
|---|---:|---:|---|
| Address or variant, suffix case or spacing | 7 | 4 | Kept the map spelling for a matched register number equal after case and space folding. One German variant still returns 80A for 80a at 2 m. |
| Address, distance | 0 | 1 | Am Rainhof 5a, 8670 is first at 60.19 m from the map point. The cutoff is 60 m. |
| Reverse, nearer named business or other POI | 8 | 20 | Reverse intentionally names the place under the pin first. |
| Reverse, different nearest house | 5 | 9 | Map and register points differ. Reduced the twin radius from 100 m to 50 m for DE/AT. |
| Reverse, suffix typography | 1 | 1 | Same spelling change as for addresses. |
| Category, ranks 4–10 / 11–40 | 11 | 10 | Ten and nine ranked 4–10 respectively, one each at 11–40. Nearby alternatives precede the sampled POI. |
| Category, indexed but absent at 40 | 1 | 1 | Duplicate restaurant within 1 m in Germany, underground parking in Austria. |
| Category, excluded by access or type | 2 | 5 | Two customers-only toilets, four private amenities and one street-side parking area. |
| Category, unnamed public amenity | 0 | 3 | The unnamed café, restaurant and bank now have category entries. |
| Transposition | 0 | 2 | Swapping letters across ß split the ss expansion. In Prtaerbrücke the transposition created a spurious ae. Both now match. |
| **Total** | **35** | **56** | Post-change top-three hits in DE/AT are 80/79 addresses, 79/80 variants, 67/53 reverse, 66/64 categories and 60/60 typos, plus every station and ambiguous case. |

None of these misses establishes an absent house in Bavaria, Lower Saxony or Thuringia. The sampled
German address maps cover Berlin, Bremen and the Freiburg district. The national build uses only OSM
addresses in those three states without open house coordinates. For the six postcode-free registers,
a matching map point supplies the postcode before deduplication. The index carries the state over to
the new postcode and town pair, normalises Str. and removes municipal titles. There is no guaranteed
postcode for a register point without local map evidence.

### Joined stations

Freeze the cases once on the v5 timetable (291,680 stations), then replay the same ids and spellings on
the v6 timetable (291,678 stations) with the same sources. The sample counts one departure per trip
at each non-terminal stop permitting pickup, without calendar weighting. Break ties by station index
within the country. The top 300 German and 100 Austrian stations give 2,103 distinct station/query
pairs including alternate word orders, abbreviations, umlauts, English names and 41 bare Hauptbahnhof
queries from an offset point. Every other query has no location. The busiest Austrian 100 are all
in Vienna. This measures the imported feeds, including the expired 2026 ÖBB data, not current service.

From `kante/engine`, compile `cargo build --locked --release -p kante-search --example station-eval`
at `98d751d0` for the baseline and again on the new revision. Keep the two binaries as `old` and `new`.
The expected hit is the exact original timetable GTFS station id, even where the displayed name changed.

```sh
old sample "$V5" > busy.tsv
python3 ../../tools/search-eval/stations.py busy.tsv "$ZHV" > station.tsv
old isolated "$V5" station.tsv
new isolated "$V6" station.tsv
# Each directory contains its version of search-places.bin for the same sampled maps.
old stations "$V5" "$OLD/search.bin"
new stations "$V6" "$NEW/search.bin"
old measure "$OLD/search.bin" station.tsv
new measure "$NEW/search.bin" station.tsv
```

| Search corpus | Cases | First before → after | Top three before → after |
|---|---:|---:|---:|
| DE stations alone | 1,504 | 1,330 → 1,471 | 1,382 → 1,504 |
| AT stations alone | 599 | 577 → 599 | 583 → 599 |
| DE with sampled places | 1,504 | 1,406 → 1,468 | 1,485 → 1,504 |
| AT with sampled places | 599 | 229 → 599 | 245 → 599 |

The map comparison includes Berlin, Bremen, Freiburg district and Austria, plus Berlin and BEV
registers. Before the change, a place containing Wien could answer a query including the town before
the engine tried dropping Wien to find a station. This explains why Austria did worse with maps.
Some German queries describe several separate timetable ids, for example Erfurt Hbf and Erfurt,
Hauptbahnhof, or Oldenburg Hbf and its south entrance. Only one can be first.

The monthly places file stays at v5. Search v11 kept the two station vocabularies (Swiss feed and
the others) and the regional word directory in the timetable-dependent file. For another feed’s full
name, the index records a bit per matching token in that station’s forward row. It can award a complete
match without emitting a second station. The owner’s unqualified stop name is already part of its
displayed name. Extra municipality words are searchable as location terms in either order.

### National Austrian timetable and stop register

Resample with the twelve feeds (Swiss 2027, DELFI, MVO rail, Wiener Linien and the eight other MVO
feeds) and Austria’s stop register. This import has 320,553 stations and 597,252 boarding points.
The Austrian 100 now include 82 in Wien, nine in Graz, five in Salzburg and four elsewhere. Every
sampled Austrian station has a town. The suite includes the displayed name and other feeds’ names
as well as the earlier spelling variants. Only bare Hbf and Hauptbahnhof need the offset position.

```sh
new sample "$TT" > busy-new.tsv
python3 ../../tools/search-eval/stations.py busy-new.tsv "$ZHV" > station-new.tsv
new owners "$TT" station-new.tsv
new isolated "$TT" station-new.tsv
```

The comparison keeps every station id, location and weight constant. `owners` reconstructs the
old station-only input from the owner’s original text, without the town, other names or feed-specific
alias table. Checked against v5’s 2,103 cases, it reproduces the four baseline counts exactly.
On the new sample the LF-terminated query file has SHA-256
`e8aa03b8d6fdaa8a738e312fc1cc683f673b996ea4f9df3344fe2204b7310031`.

| Country | Queries | First, owner only → indexed | Top three, owner only → indexed |
|---|---:|---:|---:|
| Germany | 1,585 | 1,407 → 1,552 (97.9%) | 1,459 → 1,585 (100%) |
| Austria | 458 | 440 → 458 (100%) | 444 → 458 (100%) |

All 400 original owner names rank first. The other-feed cases distinct from the displayed and owner
names improved from 9/22 to 22/22 first in Germany and 1/5 to 5/5 first in Austria. The 40 German
nearby main-station queries improved from 18 first and 20 top three to 34 first and 40 top three.

## Historical mixed-index audit through search-v13, 14 December 2026

The two addresses were present in the full map. With a v12 station index, their postcodes
found them but their town names did not reliably do so. A street token can itself be a town
(Linden), and several regions know Salzburg. The Swiss default or the limit on regional
lookups could exclude the correct street before scoring. A numbered street with a named
town now checks the matching regions. An exact number, street and locality beat a partial
match even when the latter is closer. This applies only to the house-number reading.

On the shared 320,553-station timetable and places file, with a separately built v13
`search.bin`, both addresses rank first with and without the local map centre, and also
when centred on a competing country. The results are Unter den Linden 1, 10117 Berlin and
Getreidegasse 9, 5020 Salzburg. The ten main-station queries for Wien, Berlin, München,
Stuttgart, Freiburg (Breisgau), Salzburg, Innsbruck, Hamburg, Köln and Zürich all rank the
intended station first. Rebuild only `search` with the existing regions and restart the
server. The timetable and `search-places-v5` are unchanged.

### Swiss replay on v13

Ran the Search and Reverse subset of `same-requests.jsonl` through `same.py` against
the reference on 8101. Swiss-only matches 358/373 Search and 300/300 Reverse.
The 15 accepted differences from `main` are Search/0106, 0108, 0110, 0113, 0114,
0118, 0120–0122 and 0125–0130. All are explicit platform queries. The station
replaces a street, unrelated name or empty result at rank one in 14. For 0121
the station was already first and the address suggestions disappear. All 15
responses are identical between the Swiss-only and mixed indexes.
The platform shortcut still applies only without a bounding box. A plain
number after a station type can also be a house number, so that reading
still competes with addresses. The query changes work with existing v13
station indexes and require only the updated binary.

The like-for-like mixed replay uses Swiss 2026, DELFI, ÖBB and Wiener Linien (292,334
stations), as in the original comparison. The live national server has a different Swiss
year and additional Austrian feeds.

The original v11 comparison had 59 changed Search responses. The classifier flagged 29
and allowed 30, including 0046, 0047 and 0049. All three of those now match. The 29
flagged cases break down as follows.

| Search IDs | What changed |
|---|---|
| 0052, 0069, 0080, 0087, 0096, 0100, 0231, 0259, 0262, 0268 | Same hits in a different order. All restored. |
| 0062, 0078, 0094, 0109, 0163, 0211, 0217, 0313, 0336, 0353 | The prominence change moved hits across the result limit. All restored. |
| 0161, 0248 | Foreign vocabulary suppressed local prefix or typo results for Sion and Rupperswil. Both restored. |
| 0160 | The other feed calls Schaffhausen, Bahnhof Nord simply Schaffhausen. This exact alternative moves it to third. Schaffhausen remains first. |
| 0172 | The old lookup missed the German station vocabulary. Jestetten Bahnhof now comes first for `jestet`, the same station as the former Jestetten with its German owner name. |
| 0291, 0292, 0329, 0369 | Wyhlen Schulzentrum and other school stops, Überl. La Piazza and Rheinfelden (Baden) Minseln Cafe now belong to the German feed. Local completions replace those distant fallback hits. The first results are unchanged. |
| 0322 | Additional cafés in the requested box around the Konstanz border. The first five are unchanged. |

Most apparent tie changes came from rescaling every station by the busiest one. Even
restricting that maximum to Swiss stations moved the scale when joined services changed
Zürich HB from 16,134 to 17,223 mode-weighted departures per day. Prominence now uses the
fixed Swiss 2026 calibration of 16,134. Equal scores use document prominence, kind,
configured part order and local id. Street selection breaks equal scores by id too.

Overall, 344/373 mixed Search responses are identical. Of the original 59 changes, 45
are restored. Besides the seven above, these seven remain from the previously allowed group.

- 0061 and 0256 have no location hint. German libraries named Bibliothek qualify for
  `biblitohek` and rank above longer Swiss names. Rieneck joins the typo suggestions
  for `riehn` behind two Riehen stations.
- 0071, 0156 and 0271 lose distant German fallback stops such as Frankfurt (Main)
  for Lausanne main train station. The top two remain unchanged.
- 0274 and 0308 show Schaan-Vaduz further up the list. Its own weight rose from 99
  to 155 and the joined timetable adds the alternative name Schaan Bahnhof.

The remaining 15 are the accepted platform queries above. In total 357/373 first
results are unchanged. The 11 mixed Reverse differences are exactly the same as before.

## One locality rule across borders (search-v14)

Each region searches its own station and map vocabulary, including corrections and shorter readings.
The merge considers the country, town and postcode the user named and the location of the matches.
With no location evidence, the same scoring and tie rules apply to all regions.

- Feeds sharing a region share one station vocabulary, in any order. A station's feed determines its
  candidate pool only. Country metadata and the Liechtenstein boundary resolve explicit country words.
  Station abbreviations apply to stations everywhere. Unknown ownership has no default country.
- A complete numbered address or platform reading, or retaining a named destination, can justify
  widening past nearby maps. Complete matches beat dropped words within that scope. Postcode evidence
  requires an exact postcode document. Multiword locality names count as a unit when finding the
  words that identify a place. A generic suffix such as `main train station` can be dropped as a unit.
- For a centre, compare the nearest mapped points in neighbouring grid cells. Maps within 100 m of
  the closest can supply wider completions. Other regions can contribute actual matches within 25 km,
  or station matches within 750 m of the leading local stop, even for a prefix typed from farther away.
  A box filters each reading before it can block the next. No centre or no nearby map gives all regions
  equal standing. There is no cap on the number of regions checked.
- For a town name, prefer its rail hub to its bus platforms or a nearby attraction. A distant namesake
  cannot borrow a local stop's score. Equal scores compare prominence, kind, local document order and
  position. A category typed without a centre favours a member of that category over an attraction
  whose name contains the word. Place inputs and the fixed departure calibration are unchanged.

### Direct checks

The old border test put the bus stop first. The release tests now check both feed and map orders,
an explicitly named country and postcode, a box, an unlocated prefix, a town followed by generic
station words, distant namesakes and category matches. All 63 tests passed across all search targets.
Clippy passed with warnings denied.

Rebuilt only the station file alongside the shared v5 places map and 320,553-station timetable.
Queried the town alone in `search-cli repl`, once from town and once across the border.
The railway station ranked first in 28/28. Konstanz returned `st:de:08335:6554` from both sides.

| Town | Centre | Across the border | First |
|---|---|---|---|
| Konstanz | 47.659,9.177 | 47.651,9.174 | Konstanz Bahnhof |
| Kreuzlingen | 47.652,9.171 | 47.660,9.177 | Kreuzlingen |
| Basel | 47.551,7.589 | 47.592,7.610 | Basel SBB |
| Weil am Rhein | 47.594,7.613 | 47.570,7.595 | Weil am Rhein Bahnhof |
| Lörrach | 47.612,7.665 | 47.583,7.650 | Lörrach Hauptbahnhof |
| Schaffhausen | 47.697,8.635 | 47.696,8.690 | Schaffhausen |
| Singen | 47.761,8.838 | 47.706,8.810 | Singen (Htw) Bahnhof |
| St. Margrethen | 47.452,9.638 | 47.464,9.645 | St. Margrethen SG |
| Bregenz | 47.503,9.739 | 47.549,9.688 | Bregenz Bahnhof |
| Lindau | 47.548,9.686 | 47.526,9.753 | Lindau Inselbahnhof |
| Buchs | 47.165,9.470 | 47.243,9.599 | Buchs SG |
| Feldkirch | 47.243,9.599 | 47.165,9.470 | Feldkirch Bahnhof |
| Salzburg | 47.800,13.040 | 47.840,12.979 | Salzburg Hauptbahnhof |
| Freilassing | 47.839,12.980 | 47.810,13.030 | Freilassing |

Büsingen has no rail stop in the timetable. From 47.697,8.690 the first result is Büsingen
Bürgerhaus, from 47.696,8.650 it is Büsingen Stemmer. The nearest rail stop to the first point
is Schlatt TG, 1,953 m away.

The ten main stations listed above passed both with and without their local centre (20/20).
So did Marktstätte 1, 78462 Konstanz, Unter den Linden 1, 10117 Berlin and Getreidegasse 9,
5020 Salzburg (6/6). Replaying the same `dach-eval` samples gave unchanged strict top-three
counts in every group, 422/450 in Germany (93.8%) and 396/440 in Austria (90.0%). The ten
ambiguous German cases improved from five to ten first hits.

### API replay against main on port 8101

Both comparisons use Swiss 2026. The mixed build adds DELFI and the national Austrian feeds
(321,350 stations). Ran the 373 Search and 300 Reverse requests of `same-requests.jsonl` through
`same.py`. The station checks above use the live timetable year separately.

| Configuration | Identical Search responses | Same first ID | Identical Reverse responses |
|---|---:|---:|---:|
| Swiss only | 346/373 | 356/373 | 300/300 |
| Mixed | 311/373 | 350/373 | 288/300 |

The 27 changes on Swiss-only also occur on mixed. The 15 accepted platform IDs are listed once in
the earlier Swiss replay. The other 12 follow.

| Search IDs | Reason |
|---|---|
| 0046 | Dropping the request down to the article `der` used to find Derendingen. The fountain name now survives. |
| 0056 | A pharmacy replaces a building called pharmacy. |
| 0146, 0152, 0156, 0157, 0166, 0206, 0234, 0238 | Dropping the transport description together keeps the destination. First hits unchanged, including Lausanne. |
| 0163 | St. Gallen Güterbahnhof enters at seven as a rail stop with a compound Bahnhof suffix. |
| 0176 | Handegg replaces Le Châble when the words cable car station are dropped. The hotel leads, then Handegg, Gelmerbahn. |

The builds differ on 37 Search responses. Two (0046 and 0056) overlap the 27 above, leaving 35
additional changes from main. The following tables classify every difference between the builds.

| Without a centre | What the mixed index adds or changes |
|---|---|
| 0046, 0051, 0056, 0061, 0066 | German matches lead for the fountain, postal prefix, pharmacy, library typo and post-office typo. The first is a former fountain in Wiesbaden. A name match does not establish that water is available. |
| 0186, 0261 | Canal Grande in Germany and Schatzdorfer Haus in Austria qualify as spelling variants. Grange-Canal and Schattdorf remain first. |
| 0071, 0271, 0291 | The added feeds take over stops such as Reichenau (Baden), Laiz Landesbank and Feldkirch Schulzentrum. They no longer supply the same lower fallback suggestions. |
| 0256 | Riehen stays first. German service raises Riehen Niederholz from 704 to 1,315 weighted departures, above Bettingerstrasse (801). |

| With a centre or box | What the mixed index adds or changes |
|---|---|
| 0172 | Jestetten Bahnhof is the same rail station under its German owner name and ID. |
| 0317 | `atm` matches ATMACA 10.8 km away instead of Gunsbach Restaurant Atmosphère about 156 km away. Both are prefix matches. Text search still misses actual cash machines here, which are indexed for category search. |
| 0348 | Samandar car park in Feldkirch is 1 km away. The previous stop named parking was over 200 km away. |
| 0112, 0259, 0292, 0329, 0369 | Stops in Hörbranz, Lech, Überlingen and Minseln change owner or spelling. Their lower suggestions change. |
| 0160 | The German feed also calls Schaffhausen, Bahnhof simply Schaffhausen. It moves to second. |
| 0209, 0273, 0289, 0318, 0321, 0322 | Nearby completions from the adjoining extracts include Biberweg, Neu-Schellenberg, Saminatal, Feldkirch dentists, Zimbapark and Konstanz cafés. |
| 0274, 0282, 0283, 0284, 0287, 0295, 0297, 0300, 0303, 0308, 0313 | Austrian services in Liechtenstein add names, modes or departures. Schaan-Vaduz rises from 99 to 578 and Nendeln from 99 to 356. Nendeln stays first with the same ID and gains bus mode. |

The first ID differs between builds only on 0046, 0051, 0056, 0061, 0066, 0172, 0317 and 0348.
Even with identical ranking, a joined timetable can change Swiss station order without adding a
foreign location. Ignoring the additional departures or aliases would give the original feed priority.
The same 12 mixed Reverse requests differed before this change. They use the extra map coverage.
Rebuild `search` with the new binary and the existing region selection, then restart the server.
