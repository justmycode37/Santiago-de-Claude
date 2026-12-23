# AR camera and Scan (iOS)

The native form of the web app's AR camera ([docs/ar.md](../../docs/ar.md)) and Scan ([docs/scan.md](../../docs/scan.md)), with the same
rules, numbers and words. Code: `Santiago/AR/`. With the AR add-on on: a journey's **AR** button (guidance), or the camera button on the
map (Scan).

| File | What it does |
|---|---|
| `ARScreen`, `ScanCard` | The screens: the picture, the marks on it, glass at the top and bottom, the page when the camera is not allowed |
| `ARGuidanceStore` | The state: phases, who reads which picture, what is shown |
| `Camera/` | `ARCameraView` (ARKit), `PlainCameraView` (where ARKit does not run), `ModelEyes` (the three readers, each an actor) |
| `Model/VehicleTracker`, `VehicleDecision`, `DisplayMatcher`, `DisplayText` | `src/artrack.ts`, `src/arcore.ts` |
| `Model/ScanSession`, `ScanSheet`, `SignText`, `StopImages`, `QuayEdges` | `src/stopvision.ts`, `src/signloc.ts`, `src/engine-departures.ts` |
| `Model/ARGuidanceContext`, `JourneyContext`, `TripPhase` | The journey as the camera needs it, and where on it the traveller is |

## Two modes

- **A journey** (`AppModel.arContext`, made with `ARGuidanceContext(journey:destinationName:)`). `TrackedTrip` takes the traveller's place
  from the live tracking when it follows this journey; otherwise `ARPhase.of` works it out from GPS (good to 50 m, not older than 45 s) and
  the timetable. A new phase of the latter must hold for 3 s. Before a ride: the stop, its vehicle and the arrow. On board: where to
  get off, how many stops, when (live). After the last ride: the arrow to the door.
- **Scan** (no context): which stop, which edge, which side of the road, its departures. While a journey is being followed it also says
  where the next ride leaves from.

## What reads the picture

| | iOS | Web |
|---|---|---|
| Vehicles | YOLOX-tiny in Core ML, 3× a second | YOLOX-tiny in WebAssembly, with nano for slow phones (not needed here) |
| Signs, displays | Vision (`VNRecognizeTextRequest`); whole pictures every 1.5 s, one vehicle's display band in between, one at a time | PP-OCRv5 |
| Photos of stops (Scan) | DINOv2 small in Core ML, every 1.2 s until the sign is read | the same in WebAssembly |
| Turning | ARKit's pose; marks move with the picture between two readings | the gyroscope |
| The way | chevrons on the ground, ARKit aligned with gravity and north; GPS ≤ 30 m and a heading | a flat arrow (also here without ARKit) |

Nothing of this runs on the main actor. A hot phone (thermal state serious: 2.5×, critical: 5×) or Low Power Mode (2×) reads less often. The
models are let go two minutes after the camera closes.

What leaves the phone: no picture, no text read and no position. The engine is asked for the departures of the stop Scan shows, what is due at
the stop to board at, and the trip ridden, by their ids; the site for the reference photos' files of the area (tiles of about 2 km).

### The models

`scripts/convert-ar-models.py` makes both packages from the originals the web app uses and compares them. In `Resources/Models/`:

| Package | Size | From | Licence |
|---|---|---|---|
| `VehicleDetector` | 5.0 MB, 8-bit palettes | YOLOX-tiny (COCO), release 0.1.1rc0, © Megvii | Apache 2.0 |
| `StopPhotos` | 16 MB, 6-bit palettes | DINOv2 ViT-S/14, © Meta; with the PCA of `stop-images/index.js` | Apache 2.0 |

Both are in the app, so Scan works without a download the site would first have to publish. Checked on a Mac:

- **Vehicles**, 201 street photos: the package finds all 19 of the original's, one more, boxes overlap 0.99.
- **Stop photos**, 168 street photos against the 58,067 fingerprints: the right stop from its other photos 130 times (the web's model:
  128), by Scan's own rule 105 right and 4 wrong (web: 103 and 5). 4-bit weights (12 MB) drifted too far from the stored fingerprints.
- **Signs**, the web's 162 photos (`tools/scan-ocr-bench`): Vision gives Scan the right stop from 119, never a wrong one; PP-OCR 106. The
  settings were chosen on the same photos: German, French and Italian together, no minimum height, no language correction. Names of the
  stops around as custom words need that correction and made it worse (62 of 92 against 68).
- **Displays**: Vision reads both pictures of `tools/fixtures/ppocr-display-*` without a mistake. The videos of `tools/display-bench` are not
  kept, so Vision could not be compared on them; the matcher gives the web's numbers there (70/111 and 24/35, none wrong).

A model made again on new `stop-images/` needs the script to run again (the PCA is part of it).

## Look and access

Glass for the buttons, the status line and the card; vehicles outlined navy with a tick (yours) or rose with a cross (not yours), as the
palette has it, where the web uses green and red. The page forces the dark look, so text is white on dark glass over any picture. Your vehicle
found and a stop recognised are felt (haptics) and said by VoiceOver, as are a change of phase and every short message. The torch is in the top bar.

Developer mode adds a line with sizes and times and **Save last 10 s**: the web's `ar-capture/1` file
([field test](../../docs/ar-field-test.md)), to put into `tools/ar-replays/`. It holds no pictures.

## Tests and pictures

- `scripts/test-logic.sh` runs the rules on the Mac. `VehicleReplayTests` goes through every scenario of `tools/test_ar.mts` and compares each
  label with the web's (`scripts/ar-replay-fixture.mjs` records them); `ScanSessionTests` does so for the 162 signs
  (`scripts/scan-fixture.mjs`). `scripts/test-ar-bench.sh` replays the display bench and all 162 signs with the
  optimiser on (a debug build skips the first and reads every fifth of the second); `SignBenchTests` reads the photos with Vision.
- Scenes: `ar-scan`, `ar-conflict`, `ar-find-vehicle`, `ar-not-yours`, `ar-onboard`, `ar-last-walk`, `ar-denied`. A still picture plays the
  camera and goes through the same readers: those of the sign bench, once fetched, or `ar-scan:/path/to/a.jpg`.

## Not ported, and why

- The photo thumbnails of Commons and the pack files need the network; without it Scan reads signs and says "No reference photos yet".
- The crops of each display in a saved capture: the replay does not use them.
- Only a phone at a stop can tell: how far away Vision reads LED displays, how steady north is beside trams, heat over a long trip.
