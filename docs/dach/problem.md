# The problem: Santiago for Germany and Austria as well

Working notes of the branch `t3/germany-austria-support`. Read with [engine-audit.md](engine-audit.md),
[app-inventory.md](app-inventory.md) and [data-sources.md](data-sources.md).

## What is asked

Everything Santiago does in Switzerland should work in Germany and Austria too: journeys door to door with exact
platforms and stop edges, live data, walking routes, search, the map (flat and tilted), 3D stations, the add-ons
(places, events, hiking, ski, mountain biking, AR/Scan, fares), tickets, wording. And the two countries must cost
almost nothing in hardware or latency: the engine's memory, the machine it needs and the time a request takes should
stay about where they are for Switzerland alone, and so should the app's memory and start time on a phone.

## Where things stand

- The engine (`kante/`, Rust) serves Switzerland with Liechtenstein and cuts of the countries around: 2.5 M departures
  a day, 69.5 k boarding points, a walk graph of 5.2 M nodes; `data/built` 2.8 GB read in place (mmap), 0.5–0.8 GB of
  private memory, runs under a 1–1.5 GB limit, builds itself on its host with a 4.2 GB heap peak in a few minutes, twice
  a week when the timetable changes; Plan 36 ms median (`kante/docs/FOOTPRINT.md`).
- Germany and Austria are 10–15 times that: DELFI's GTFS has 549 k stops and 3.6 M trips (674 MB zipped), the DACH
  map is 6.3 GB of PBF against 0.55 GB.
- The engine host is a small Linux machine that builds what is on `main` (`deploy/`). `main` deploys by itself: this
  work stays on its branch until it is measured.
- The app is a static site on GitHub Pages (1 GB limit for a site) with its data files in git: platforms (one file for
  the country), places tiles (24 MB), 3D stations (26 MB), Scan's stop images (30 MB), ski, mtb.
- Sources for Germany and Austria: [data-sources.md](data-sources.md). No login: DELFI GTFS, zHV (546 k quays with
  coordinates), DELFI GTFS-RT (a community mirror), OSM, BEV's address register and terrain model, eight German
  states' address points, Mapterhorn, basemap.de, basemap.at, OpenFreeMap. Behind a free account: Austria's national
  timetable (Mobilitätsverbünde). Not open at all: Austrian live data, DB's coach order and occupancy, fares.

## What must hold

1. Switzerland does not get worse: the same answers (`kante/tools/compare/same.py`, 2 170 requests), the same look,
   links and saved journeys that still open.
2. Memory and latency of the engine with all three countries loaded: private memory, start time and the latency of
   the Swiss request set about as now; German and Austrian requests of the same kind about as fast as Swiss ones.
   Disk grows (the inputs alone are ten times larger); what the host needs to build must stay within a small machine
   (the test machine has 16 GB of memory and 16 cores).
3. The app's first load, memory and frame rate do not grow with the area: nothing loaded whole that lists a country.
4. One code path: Switzerland alone stays a valid configuration (development machines, tests, comparisons).

## The machines for this work

- This PC: 16 threads, 61 GB of memory (43 free), **57 GB of disk free**. Other agents run here.
- `samuelserver` (linked, Linux): 16 cores, 16 GB of memory, 428 GB of disk free, idle. The place for the big
  builds, and a fair stand-in for a small host.

## Questions a plan has to answer

1. One engine and one data set for all three countries, or parts (per country, per region) joined some way? What is
   the unit of building and of loading?
2. Several timetables in one: how are stations that appear in more than one feed made one, and trains that appear in
   more than one feed (Zürich–München is in the Swiss feed, in DELFI and in Austria's) kept once? Which feed wins?
3. What keeps the engine's private memory and per-request work independent of the size of the network (the audit's
   risks 1–3, 5, 6, 9)? What keeps a build of Germany within some 8–12 GB, and a timetable change (twice a week) from
   rebuilding everything derived from the map?
4. The coordinate frame (the audit's risk 4) without changing Swiss answers.
5. Where do platforms and stop edges for Germany and Austria come from, and how does the app get them without one
   file per country?
6. Where does data that grows with the area live: in git and on GitHub Pages as now, or served by the engine from
   its own build?
7. One base map for all three countries or the national ones, given that the app reads the tiles' layers
   (`transportation`, `building`, `poi.station_id`)?
8. What comes first, what can run side by side without stepping on each other (about ten agents, each with its own
   checkout), and what are the gates between the steps?
9. What is honestly out of reach with open data, and what does the app do there?
