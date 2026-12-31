# Vehicles and landmarks for the browser

`data/vehicles3d/` and `data/landmarks3d/` hold the iPhone app's 326 vehicles and 86 landmarks (37 buildings and 49 bridges) in files a browser reads. They are made, never edited:

```
uv run tools/convert-ios-models.py            # from origin/native-ios-dev (--ref), about 20 seconds; the same input gives the same bytes
node apps/web/tests/test_models.mts               # reads every landmark: hashes, counts, bounds
cd engine/rust && cargo test -p kante-map model   # reads the vehicles
node tools/models-look/look.mts jobs.json out/    # draws landmarks, lit as in the app
```

How the models are drawn by hand, and what every number means, is in the app's own `apps/ios/docs/vehicles.md` and `apps/ios/docs/landmarks.md`. Of the shapes nothing changes on the way here.

| File | What it is |
| --- | --- |
| `data/vehicles3d/<id>.bin` | All cars of one type, each in two levels (near, middle) |
| `data/vehicles3d/<id>-<n>.webp` | Its painted pages, 1024 × 1024, most types have one |
| `data/vehicles3d/index.json` | Per type: bytes and hash of the shapes and of each page |
| `data/vehicles3d/vehicles.json`, `fleet.json` | The app's lists as they are: cars, formations, and which run where |
| `data/landmarks3d/<id>.bin` | One landmark in three levels |
| `data/landmarks3d/index.json` | The app's list (place, height, which surveyed buildings each stands for, materials), with bytes and hashes |

A hash is the first 16 digits of the sha256: put it behind the address (`?<hash>`), and a file can be kept for ever.

## Sizes

19.1 MB in all: shapes of the vehicles 7.9, their pages 7.1, landmarks 3.8, lists 0.3. A page only loads what it shows.

| | Median | Largest |
| --- | --- | --- |
| A vehicle, shapes and pages | 39 kB | 135 kB (`bus-winterthur`) |
| A landmark | 33 kB | 170 kB (`bundeshaus`) |

The middle of Bern: the lines that left the station, Bahnhof and Zytglogge within about an hour on 26 December 2026 run with 14 to 18 types, 0.7 to 0.9 MB; the 14 landmarks within 1.5 km are 0.75 MB.

Pages as WebP without loss are smaller than any other way that was measured (all 338, reckoned from a sample; the files themselves are 7.1 MB):

| | MB | |
| --- | --- | --- |
| WebP without loss | 7.7 | exact |
| WebP, quality 75 / 92 | 4.9 / 7.7 | thin stripes lose their colour |
| KTX2, ETC1S | 10.3 | and 0.5 MB of decoder |
| KTX2, UASTC | 22.4 | and 0.5 MB of decoder |

What KTX2 would save is memory on the graphics chip: a page takes 5.6 MB there with its smaller levels, against 1.4 MB. At half the sharpness, 512 pixels, it is 1.4 MB, too: so the engine has them, but for those close by.

## Reading them

The engine reads the vehicles ([`model.rs`](../engine/rust/crates/map/src/vehicles/model.rs)) for all apps. The landmarks are read by `apps/web/src/app/model-format.ts`, which is meant for a worker: `openLandmark` reads a head, `landmarkShape` unpacks one level, `shapeBuffers` says what to hand over.
Neither happens on the thread that draws. All types of a train unpack in about 5 ms, the Bundeshaus in 12 ms. Every level has fewer than 65,536 corners, so its numbers have 16 bits.

- **Alpha is not opacity.** In the app's pages alpha is 1 for glass and 0 for paint. A browser may multiply colours by alpha as it unpacks a picture, and all paint would be black. So here paint has 1 and glass 0.5: glass is `2 · (1 − alpha)`. Nothing may multiply it in on the way to the graphics chip.
- **`uv` or a colour.** The last four bytes of a vehicle's corner are its place in the page (material 0), or red, green, blue and gloss (material 1). Both are among the attributes.
- **Landmarks are in true metres**, the map's are Mercator's: `LandmarkFile.stretch` in the app has the two factors (2 ‰ and 1 ‰).
- The joints between cars and the shade under a vehicle are not in these files. The engine makes them.

## The file

Four letters (`SWV1` a vehicle, `SWL1` a landmark), the length of the head (4 bytes, little endian), the head (JSON, filled up with blanks to 4 bytes), then the levels. Each level is a deflate stream of its own (`at`, `packed`: its place after the head, its bytes), so that who draws the far one unpacks no more.
Unpacked it lies in the columns of the app's file, which makes it half as large; the reader puts it together. The types in `model-format.ts` say what is in the heads.

## On the map

The [map's engine](map-engine.md#vehicles) draws the vehicles on every platform, by the bytes above. A host only answers `app:vehicles3d/<file>`: from its site, or from what it ships.

Which vehicle runs on which line the shared rules say (`formation`, by `fleet.json`), the same trip always the same one. On the web `fleet.ts` hands them the lists.

The landmarks are one of MapLibre's own layers on the web, `apps/web/src/app/model-layer.ts`, before the bridges and houses. `models-worker.ts` fetches and unpacks them, and says how high the way over a bridge is (`deckOf`).

- **Landmarks** take the place of the surveyed houses and of our own bridge in the same picture (`replaceHouses`, `bridgesGiveWay`); vehicles drive as high as the landmark's way (`landmarkDeck`).
- **Smooth edges** (`map.ts`) on all screens, but not on dense ones with 4 GB or fewer than 4 cores.
- `models3d` in the console says which landmarks are drawn and how long that took.

Not there: the ground three landmarks lower in the app; funiculars that pass each other in their loop; buses on the ways of our own bridges are not pulled to the middle.
