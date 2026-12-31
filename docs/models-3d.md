# Vehicles and landmarks for the browser

`data/vehicles3d/` and `data/landmarks3d/` hold the iPhone app's 326 vehicles and 86 landmarks (37 buildings and 49 bridges) in files a browser reads. They are made, never edited:

```
uv run tools/convert-ios-models.py            # from origin/native-ios-dev (--ref), about 20 seconds; the same input gives the same bytes
node apps/web/tests/test_models.mts                    # reads every file: hashes, counts, bounds
node tools/models-look/look.mts jobs.json out/    # draws some of them, lit as in the app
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

What KTX2 would save is memory on the graphics chip: a page takes 5.6 MB there with its smaller levels, against 1.4 MB. `pagePicture(file, 512)` gets to 1.4 MB, too, at half the sharpness: for weak phones, or for vehicles further away.

## Reading them

`apps/web/src/app/model-format.ts` has no part of the page in it and is meant for a worker (`tools/models-look/worker.mts` is an example): `openVehicle` and `openLandmark` read a head, `vehicleShape` and `landmarkShape` unpack one level, `pagePicture` a page, `shapeBuffers` says what to hand over.
All types of a train unpack in about 5 ms, the Bundeshaus in 12 ms, off the main thread. `VEHICLE_CORNER` and `LANDMARK_CORNER` say where what lies, for `vertexAttribPointer`; every level has fewer than 65,536 corners, so its numbers have 16 bits.

- **Alpha is not opacity.** In the app's pages alpha is 1 for glass and 0 for paint. A browser may multiply colours by alpha as it unpacks a picture, and all paint would be black. So here paint has 1 and glass 0.5: glass is `2 · (1 − alpha)`. Upload with `UNPACK_PREMULTIPLY_ALPHA_WEBGL` off.
- **`uv` or a colour.** The last four bytes of a vehicle's corner are its place in the page (material 0), or red, green, blue and gloss (material 1). Both are among the attributes.
- **Landmarks are in true metres**, the map's are Mercator's: `LandmarkFile.stretch` in the app has the two factors (2 ‰ and 1 ‰).
- The joints between cars, the shade under a vehicle and the view from above for the flat map are not in these files. The app makes the first two in its shaders; the third is in the `.svm` files (0.7 MB for all).

## The file

Four letters (`SWV1` a vehicle, `SWL1` a landmark), the length of the head (4 bytes, little endian), the head (JSON, filled up with blanks to 4 bytes), then the levels. Each level is a deflate stream of its own (`at`, `packed`: its place after the head, its bytes), so that who draws the far one unpacks no more.
Unpacked it lies in the columns of the app's file, which makes it half as large; the reader puts it together. The types in `model-format.ts` say what is in the heads.

## On the map (the new look)

`apps/web/src/app/model-layer.ts` has two of MapLibre's own layers, `landmarks` before the bridges and houses and `vehicles` after them and after the names that lie on the ground, in the map's own depth. It is only loaded with the new look. While it is still loading [the map's engine](map-engine.md#vehicles) draws the bodies, and always the badges.

| File | What it does |
| --- | --- |
| `fleet.ts` | Which vehicle runs on which line: the app's table (`data/vehicles3d/fleet.json`), the same trip always the same one |
| `models-worker.ts` | Fetches and unpacks; for bridges also how high their way is (`deckOf`) |
| `traffic.ts` | Each car's colour and strength this moment, on [the shared coaches](shared-logic.md#coaches-in-space); soft into tunnels (`Tunnels`), room for badges (`Rooms`) |
| `vehicle-track.ts` | Which stretches of two ways are close to each other (`VehicleTrack.swift`). Who waits for whom is [the shared fleet's](shared-logic.md#the-vehicles-of-a-map) |
| `model-levels.ts`, `model-shaders.ts` | Which of a car's three shapes, how it is lit |

- **Shapes by size.** Under 4.5 pixels a metre a car is a box with its pictures on it, from there the simpler shape, from 17 the whole one; each goes over into the next. At most 100,000 triangles and 120 draws; with more the finer shapes begin nearer. `map13-pace.ts` takes that down to 70, 45 and 25 % where the pictures come too slowly.
- **Memory.** 48 MB on a phone (pages of 512), 140 MB else (1024). Only what is in the picture is fetched, and what nobody has seen for 6 seconds goes when its room is wanted.
- **Behind and under things** a vehicle is a pale box, half seen through, with a fifth of its line's colour. So are trains in tunnels, and under a station's hall where the map has only the hall's outline (`halls.ts`; Bern's). Not under the platforms' roofs.
- **Landmarks** take the place of the surveyed houses and of our own bridge in the same picture (`replaceHouses`, `bridgesGiveWay`); vehicles drive as high as the landmark's way.
- **Smooth edges** (`map.ts`) on all screens, but not on dense ones with 4 GB or fewer than 4 cores.
- `models3d` in the console says what is drawn, from how many triangles, and how long that took.

Not there: the ground three landmarks lower in the app; funiculars that pass each other in their loop; buses on the ways of our own bridges are not pulled to the middle.
