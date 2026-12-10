# Santiago de Claude

A Swiss community event map and public transport journey planner. Team project for the Powercoders Hackathon.

[Open the live app](https://justmycode37.github.io/Santiago-de-Claude/) · [Watch the demo](https://justmycode37.github.io/Santiago-de-Claude/demo/)

## Features

- **Journey planner & live tracking**: Plans Swiss public transport and walking trips via the team's [Kante engine](kante/README.md) ([details](docs/journeys.md)) with route alternatives, a route from the tram or bus you are already on ([details](docs/journeys.md#already-on-board-srcapponboardts)), exact train platforms (Gleis) and bus/tram stop edges (Kante), live vehicle tracking, delay/platform updates, GPS route following with the map turned the way you face ([details](docs/journeys.md#which-way-you-face-and-the-map-following-you)), and SBB ticket links.
- **Less outside**: a switch for cold or wet days that picks the journey with the least time waiting and walking outside, for little more time, and says how many minutes each journey keeps you outside ([details](docs/less-outside.md)).
- **3D station navigation** (add-on): Interactive 3D models for Bern, Europaplatz, Wankdorf, Brünnen Westside, Bümpliz Nord, Zürich HB, Basel SBB, Luzern, Lausanne, Genève, Winterthur, Zürich Oerlikon, Olten, Aarau, Chur, Zollikofen, Zürich Stadelhofen, Zürich Hardbrücke, Zürich Enge, Zürich Wiedikon, Zürich Wipkingen, Zürich Tiefenbrunnen, Stettbach, Zürich Altstetten, Zürich Wollishofen, Zürich Selnau, Zürich Affoltern, Zürich Seebach, Zürich Leimbach, Zürich Saalsporthalle, Zürich Brunau, Wetzikon, Uster, Dietikon, Wädenswil, Thalwil, Effretikon, Bülach, Wallisellen, Rüti ZH, Schwerzenbach ZH, Horgen, Oberglatt ZH, Affoltern am Albis, Bassersdorf, Pfäffikon ZH, Dietlikon, Dübendorf, Meilen, Stäfa, Kloten, Richterswil and Männedorf, Nänikon-Greifensee, Rümlang, Uetikon, Birmensdorf ZH, Kilchberg ZH, Herrliberg-Feldmeilen, Erlenbach ZH, Oberwinterthur, Bonstetten-Wettswil, Dielsdorf, Fehraltorf, Rüschlikon, Andelfingen, Buchs-Dällikon, Winterthur Seen, Horgen Oberdorf shown as one building at true heights, with the indoor transfer route step by step, a play-through of the walk and the step following your position ([details](docs/station3d-solid.md)), and the trains, trams and buses you board or leave as holograms at the platform: the coach chosen for the shortest walk at both ends, its classes, and how full it will be ([details](docs/train-formation.md)).
- **Tilted map**: Double-tap to tilt: the land in 3D (hills, valleys, mountains), every building with its real roof, train stations as glass volumes with their halls, roofs and floors, the ground over their underground parts see-through, live vehicles in 3D on the land and trains and rides under it in tunnels, and an icon at each end of road tunnels ([details](docs/map-terrain.md)).
- **Indoor position**: in the 3D station view, which floor you are on and where, from the phone's sensors, GPS and signs read by Scan ([details](docs/indoor-positioning.md)).
- **Walking routes**: Walks to the stop, between platforms and to the door are the Kante engine's, on a pedestrian network from OpenStreetMap and swisstopo's address register: right door, arcades and passages, floors, hills, step-free settings ([details](docs/walking-routes.md)).
- **Place & address search**: Search by category (e.g. "restaurant", "Apotheke", "toilet"), what a place serves ("pizza", "vegan"), place name, or Swiss address/stop (Kante engine; Photon and swisstopo for an engine without place search), with each place's icon and, where known, its photo, with draggable start/destination map pins. Home, Work and starred places are kept on the device and offered first, one tap to plan a trip ([details](docs/search-history.md#saved-places)). Results open as a list with pins (photo, open now, distance), and each place has a card with hours, phone, website and Directions. An empty search offers categories (Restaurants, Hotels, Supermarkets, …; language courses and migration offices with *New to Switzerland* on). Free OpenStreetMap data ([details](docs/places-data.md#place-search)).
- **Add-ons**: 3D stations, the AR camera, community events, places on the map and the fare optimizer are add-ons: get them in Settings › Add-ons, switch them on or off, remove them ([details](docs/extensions.md)).
- **Events & amenities** (add-ons): Shows community events alongside public toilets, amenities and local places (restaurants, shops, benches, …) across Switzerland ([details](docs/places-data.md#on-the-map)).
- **AR camera** (add-on): one **AR** button per journey that travels with you: it finds the stop and vehicle of your next ride, says where to get off, and points the last walk to the door, using sign OCR, vehicle display reading, GPS and compass (requires HTTPS on phones). Details: [docs/ar.md](docs/ar.md), [docs/scan.md](docs/scan.md).
- **First-visit introduction**: A welcome page, a short demo journey on the map and two questions (walking speed, access needs) before the map; details and status in [docs/onboarding.md](docs/onboarding.md).
- **Multilingual UI**: Settings › **Language** translates the interface into any of Google Translate's 249 languages.

## Getting started

Needs [Node.js](https://nodejs.org) 22.18 or newer.

```bash
git clone https://github.com/justmycode37/Santiago-de-Claude.git
cd Santiago-de-Claude
npm install
npm run dev
```

Open `http://localhost:8000`. `npm run dev` builds the site into `dist/`, serves it and rebuilds when you save a file. The code is TypeScript in `src/`; see [docs/development.md](docs/development.md) for the layout, the build and the checks.

For testing on a phone, run `python3 tools/serve.py` next to it (serves `dist/` gzipped and cached) behind HTTPS (e.g. `tailscale serve`) so GPS, camera, and compass work.

### Optional configuration

Copy `config.example.js` to `config.js` (gitignored) to point `kanteUrl` at a local Kante engine instead of `https://kante.omniroute.app` (or pass `?kante=http://127.0.0.1:8080` / `?kante=off` in the URL).

## Rebuilding data

- **Platforms & stop edges (`platforms.js`)** from opentransportdata.swiss ATLAS + OSM floor levels, stop poles and road directions (`tools/extract_osm_stops.py` first; see [docs/stop-positions.md](docs/stop-positions.md)):
  ```bash
  python3 tools/build_platforms.py
  ```
- **Line colours (`src/line-color-data.ts`)** from OpenStreetMap, ATLAS and the timetable (see [docs/line-colours.md](docs/line-colours.md)):
  ```bash
  node tools/build-line-colors.mts
  ```
- **Station exteriors (`stations3d/exterior/`)** from swisstopo swissBUILDINGS3D, for the tilted map (see [docs/map-terrain.md](docs/map-terrain.md)):
  ```bash
  python3 tools/build_station_exteriors.py --detailed --layouts 0
  ```
- **Places & amenities (`map-places/`)** from `data/` (see [docs/places-data.md](docs/places-data.md)):
  ```bash
  node tools/build-map-places.mts
  ```
- **3D station models (`stations3d/`)** from OSM + ATLAS, and the cantons' cadastral survey for the first-person walls (requires `pip install shapely pyproj`):
  ```bash
  python3 tools/build_station3d.py
  python3 tools/station3d_av.py all
  python3 tools/station3d_clear.py zurich   # per station: keeps the walking graph out of wells, lift shafts and walls
  ```
- **Stop scan database (`stop-images/`)** from GTFS + open photo sources (requires `pip install onnxruntime pillow numpy osmium shapely`; optional `MAPILLARY_TOKEN`):
  ```bash
  python3 tools/build_stop_images.py --area bern     # or --all --fast --resume
  python3 tools/build_stop_images.py --gtfs GTFS.zip # lines & destinations per stop edge
  ```
- **Walking network** — part of the Kante engine's data, built from OpenStreetMap and swisstopo's building address register by `kante build` (see [kante/README.md](kante/README.md) and [docs/walking-routes.md](docs/walking-routes.md)).

## Other components

- [`kante/`](kante/README.md) & [`deploy/`](deploy/README.md) — Rust journey planner and live-tracking engine ([live API docs](kante/docs/LIVE-API.md)) and server deployment setup.
- [`docs/`](docs/places-data.md) — Detailed documentation for place and amenity datasets.
- [`archive/`](archive/README.md) — Earlier versions, experiments (among them the frozen native iOS app), benchmarks, research notes and the pitch footage, kept for reference; not part of the build.
- [`.github/workflows/pages.yml`](.github/workflows/pages.yml) — Builds the site, runs the type checks and tests on every pull request and push, and publishes it to GitHub Pages from `main`.
