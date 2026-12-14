# Draft plan (to be challenged)

Read [problem.md](problem.md) first and form your own view before this.

## Shape

1. **One engine, one data set, described by a list of regions.** A config (`kante/regions/*.toml`, or a table in
   code) names for each country its timetable feeds, registry, live feeds, map extracts, address registers, terrain
   model and search inputs. "Switzerland alone" is one such config and must give the answers `main` gives.
2. **The timetable is one graph.** The importer reads N feeds and joins them: stations by a global id where feeds
   share one (DELFI names Swiss stations by SLOID and Austrian ones by `at:` ids), else by number (UIC/EVA), else by
   name and distance for rail stations. A train in two feeds is kept once: same train number, same service days, the
   same times at two or more shared stations; the feed of the operator's country wins (Swiss feed for Swiss operators,
   DELFI for German ones, Austria's for Austrian ones), and where one feed cuts the run at the border the longer run
   is kept.
3. **Nothing in memory sized by the network.** Every table read in place; ids and indexes built by `kante build` as
   sorted arrays; RAPTOR's labels in pages by touched stop (as the walk search's `Pages`); day tables as mapped columns
   with service bits per date, or per pattern when first used; vehicles found by a spatial index of hops per time
   bucket; live snapshots changed in place and sparse; the passes over everything at start moved into the build.
   Stops, patterns and walk nodes laid out along a space-filling curve, so that a request touches few pages.
4. **The build works a region at a time.** The map is read per extract (the German Länder, Austria, Switzerland, the
   cuts), each within a few GB, and the pieces joined by OSM id where they overlap (the reader keeps each object once
   already). Buildings and doors a region at a time. The timetable import streams stop times. What is derived from
   map and timetable together (links, shapes) is redone only for the stops and patterns that changed.
5. **The frame**: metres from a point near the place (`LocalFrame`), grids in cells of fixed size keyed by latitude
   row and scaled per row; the Swiss config must keep its answers.
6. **Terrain**: Switzerland as now; elsewhere Mapterhorn's tiles (13 m, from the German states' and Austria's
   models) read in ranges, the heights the walks read kept as now.
7. **Search**: per-country inputs (BEV's register, the German states' address points, OSM addresses elsewhere),
   five-digit postcodes, country words, grids that are not dense over the box.
8. **Live**: N feeds; Germany from DELFI's GTFS-RT; Austria has none.
9. **Data that grows with the area is served by the engine**, made by `kante build` into tile stores read in place:
   platform and stop-edge tiles (from the timetable the engine already holds, with zHV's quays and OSM), place tiles
   (from the search index), line colours in the answers. The static site keeps code and what it has for Switzerland.
10. **The app**: a list of covered regions in place of `CH_BOUNDS`; station ids as strings through the app (the
    Swiss number only where a Swiss service wants it); swisstopo's base map where it reaches, OpenFreeMap (the same
    layer names, OpenMapTiles') beyond it, in one style; tickets by the operator's country (sbb.ch, bahn.de, ÖBB);
    passes for Germany and Austria in the fare add-on (Deutschlandticket, BahnCard, KlimaTicket, Vorteilscard) without
    prices per journey; hiking, ski and mountain biking from OSM where swisstopo does not reach; 3D stations from OSM's
    indoor mapping for the largest German and Austrian stations; wording per country (de-CH, de-DE, de-AT).

## Order

- **Step 0, side by side, each tested on small regions** (Switzerland; Switzerland + Vorarlberg + the Freiburg
  district; Berlin or Bremen alone):
  - timetable: several feeds, identity, duplicates (crates `gtfs`, the timetable model in `core`);
  - geometry and map reading at scale (crates `osm`, `walk`, `link`, the build);
  - serving memory and latency (crates `raptor`, `rt`, `server` state, `core` flat files) — the Neon agents;
  - search (crate `search`); terrain and address registers (crates `elevation`, `link/register`);
  - app: regions and base map; station identity and platform tiles; tickets, fares, formation, colours, wording;
    add-ons; 3D stations.
- **Gate 1**: the Swiss config answers as `main` does, with the same memory and speed.
- **Step 1**: all of DACH built on `samuelserver` within its 16 GB, served under a 2 GB limit, measured: the Swiss
  request set, and one of the same make-up for Germany and Austria.
- **Gate 2**: memory and latency tables; what is over is fixed before the app is pointed at it.
- **Step 2**: the app against that engine, checked in a browser in Berlin, Munich, Hamburg, Vienna, Innsbruck and
  across each border; app data built for both countries.
- **Step 3**: reviewers (three models, read-only), fixes, documentation, the pull request.
