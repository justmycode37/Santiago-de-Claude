# AR camera and Scan (iOS)

The native form of the web app's AR camera ([docs/ar.md](../../../docs/ar.md)) and Scan ([docs/scan.md](../../../docs/scan.md)), with the same
rules, numbers and words. Code: `Santiago/AR/`. With the AR add-on on: a journey's **AR** button (guidance), or the camera button on the
map (Scan).

| File | What it does |
|---|---|
| `ARScreen`, `ScanCard` | The screens: the picture, the marks on it, glass at the top and bottom, the page when the camera is not allowed |
| `ARGuidanceStore` | The state: phases, who reads which picture, what is shown |
| `Camera/` | `ARCameraView` (ARKit), `PlainCameraView` (where ARKit does not run), `ModelEyes` (the three readers, each an actor) |
| `Model/VehicleTracker`, `VehicleDecision` | `apps/web/src/artrack.ts` |
| `Model/ScanSession`, `ScanSheet`, `StopImages`, `QuayEdges` | `apps/web/src/stopvision.ts`, `apps/web/src/engine-departures.ts` |
| `Model/Sight`, `SeenText` | The questions to the shared matching in Rust, [which stop a sign names and which departure a display shows](../../../docs/ar-matching.md). Without the engine's library the camera names nothing |
| `Model/ARGuidanceContext`, `JourneyContext`, `TripPhase` | The journey as the camera needs it, and where on it the traveller is |

## Two modes

- **A journey** (`AppModel.arContext`, made with `ARGuidanceContext(journey:destinationName:)`). `TrackedTrip` takes the traveller's place
  from the live tracking when it follows this very journey (`journeyID`); otherwise `ARPhase.of` works it out from GPS (good to 50 m, not
  older than 45 s) and the times. A new phase of the latter must hold for 3 s. The times are the rider's own run on the live board, so a late
  ride stays "to come", and nobody is taken to be on it while the board has it coming or at the stop. If it leaves from another platform,
  the search starts afresh there; until that platform's place is known (from the trip, or the bundled stops) there is no arrow and no distance. Before a ride: the stop, its vehicle and the arrow. On board: where to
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
| The way | an arrow on the picture that says which way to turn; on the planned walk, chevrons on the ground | an arrow on the picture |

**The arrow** needs GPS to 30 m and a compass to be believed (`CompassTrust`): its own error at most 30°, and ARKit's north within 40° of it. The
same holds for the stops' tags and the side of the road. After six seconds of disagreement with a good compass ARKit looks for north again. The
arrow follows the planned walk (`WayAhead`) and points straight at the target only without one. The chevrons lie on the ground only for a
traveller who is on that walk (10 m, GPS to 12 m), and never on the way to a train: a straight line can lead over a platform's edge.

The camera, ARKit and the compass run only while they are seen (`CameraState.runs`): not behind a picked photo, nor while the app is not in front.
The marks are laid out as the picture lies, left to right in every language (`onPicture()`); their words keep the language's direction
(`wordsOnPicture()`).

**Held sideways** the app stays upright on the phone (portrait only), but the readers need a picture that stands upright: `HeldPhone` takes the edge
of the screen that is up from gravity, in ARKit's camera transform, or the motion sensors' where ARKit does not run. It changes only 10° past the
middle between two ways, and not while the phone lies nearly flat. Boxes, tags and shifts are counted in the upright picture; `ARLiveView` lays
the marks out on an upright screen and turns them with the phone, so outlines lie on what they mark and labels and arrows stand upright. The words of
the bar and the card stay with the app. When the phone is turned, the outlines go until the next read.

VoiceOver passes the marks over: what matters of them is announced, and the card says it.

None of it runs on the main actor, nor does matching what was read (`VehicleWatch`, `SignMatcher`). A hot phone (thermal state serious: 2.5×, critical: 5×) or Low Power Mode (2×) reads less often. The
models are let go two minutes after the camera closes.

What leaves the phone: no picture, no text read and no position. The engine on the phone is asked for the departures of the stop Scan shows, the server only once the camera has recognised it, what is due at
the stop to board at, and the trip ridden, by their ids; the site for the reference photos' files of the area (tiles of about 2 km)
and its small copy of the photo it shows, or Wikimedia Commons for one of theirs. Panoramax and Mapillary are only opened by a tap on the
credit.

### The models

`scripts/convert-ar-models.py` makes both packages from the originals the web app uses and compares them. In `Resources/Models/`:

| Package | Size | From | Licence |
|---|---|---|---|
| `VehicleDetector` | 5.0 MB, 8-bit palettes | YOLOX-tiny (COCO), release 0.1.1rc0, © Megvii | Apache 2.0 |
| `StopPhotos` | 16 MB, 6-bit palettes | DINOv2 ViT-S/14, © Meta; with the PCA of `data/stop-images/index.js` | Apache 2.0 |

For the acknowledgements, as the licence asks (Apache License 2.0, https://www.apache.org/licenses/LICENSE-2.0; its text for YOLOX is in
`data/models/yolox/LICENSE`; neither project has a NOTICE file of its own to pass on):

- **YOLOX-tiny**, YOLOX 0.1.1rc0, Copyright (c) 2021-2022 Megvii Inc. https://github.com/Megvii-BaseDetection/YOLOX, file `yolox_tiny.onnx`,
  SHA-256 `427cc366d34e27ff7a03e2899b5e3671425c262ea2291f88bb942bc1cc70b0f7`. Changed: converted to Core ML; the boxes are worked out in the model and
  only the classes bus, train and the likeliest other are given; weights in 8-bit palettes.
- **DINOv2 ViT-S/14** (`dinov2-small`), Copyright (c) Meta Platforms, Inc. and affiliates. https://github.com/facebookresearch/dinov2, weights
  https://huggingface.co/facebook/dinov2-small at `ed25f3a31f01632728cabb09d1542f84ab7b0056`. Changed: converted to Core ML at 224 px; the class token and the
  mean patch joined and taken to 128 numbers by the project's own PCA; weights in 6-bit palettes.

Both are in the app, so Scan works without a download the site would first have to publish. Checked on a Mac:

- **Vehicles**, 201 street photos: the package finds all 19 of the original's, one more, boxes overlap 0.99.
- **Stop photos**, 168 street photos against the 58,067 fingerprints: the right stop from its other photos 130 times (the web's model:
  128), by Scan's own rule 105 right and 4 wrong (web: 103 and 5). 4-bit weights (12 MB) drifted too far from the stored fingerprints.
- **Signs**, the web's 162 photos (`tools/scan-ocr-bench`): Vision gives Scan the right stop from 119, never a wrong one; PP-OCR 106. The
  settings were chosen on the same photos: German, French and Italian together, no minimum height, no language correction. Names of the
  stops around as custom words need that correction and made it worse (62 of 92 against 68).
- **Displays**: Vision reads both pictures of `shared/fixtures/ppocr-display-*` without a mistake. The videos of `tools/display-bench` are not
  kept, so Vision could not be compared on them; the matcher gives the web's numbers there (70/111 and 24/35, none wrong).

A model made again on new `data/stop-images/` needs the script to run again (the PCA is part of it).

## Look and access

Glass for the buttons, the status line and the card; your vehicle is green with a tick, another one grey with a
cross, or red where boarding it would be a mistake (your line turning short, out of service); the web has red for all of these. The arrow is the
accent. The page forces the dark look, so text is white on dark glass over any picture. Your vehicle
found and a stop recognised are felt (haptics) and said by VoiceOver, as are a change of phase and every short message. The torch is in the top bar.

Developer mode adds a line with sizes and times and, in debug builds, **Save last 10 s**: the web's `ar-capture/1` file
([field test](../../../docs/ar-field-test.md)), to put into `tools/ar-replays/`. It holds no pictures.

## Tests and pictures

- `scripts/test-logic.sh` runs the rules on the Mac. `VehicleReplayTests` goes through every scenario of `apps/web/tests/test_ar.mts` and compares each
  label with the web's (`scripts/ar-replay-fixture.mjs` records them); `ScanSessionTests` does so for the 162 signs
  (`scripts/scan-fixture.mjs`). `DisplayBenchTests`
  replays the display bench. All of them ask the shared matching itself, which the script builds with cargo; `SignBenchTests` reads the photos with Vision.
- Scenes: `ar-scan`, `ar-conflict`, `ar-find-vehicle`, `ar-not-yours`, `ar-onboard`, `ar-last-walk`, `ar-denied`. A still picture plays the
  camera and goes through the same readers: those of the sign bench, once fetched, or `ar-scan:/path/to/a.jpg`. `-- -ar.up right` (`left`, `bottom`)
  holds the phone that way.

## Not ported, and why

- The photo thumbnails of Commons and the pack files need the network; without it Scan reads signs and says "No reference photos yet".
- The crops of each display in a saved capture: the replay does not use them.
- Only a phone at a stop can tell: how far away Vision reads LED displays, how steady north is beside trams, heat over a long trip.
