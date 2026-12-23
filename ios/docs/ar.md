# AR camera and Scan (iOS)

The native port of the web app's AR camera ([docs/ar.md](../../docs/ar.md), [docs/scan.md](../../docs/scan.md)).
Code: `Santiago/AR/`. With the AR add-on on: a journey's **AR** button (guidance) or the map's camera button (Scan).

## Two modes

- **Journey** (`AppModel.arContext` set): one flow for the whole trip. `ARPhase.of` works out where the traveller is
  (GPS when it is good to 50 m, else the timetable): find the stop and the vehicle of the next ride, on board (where
  to get off), the last walk (arrow to the door), there. A new phase must hold 3 s before the guidance restarts.
  The journey screen builds the context with `ARGuidanceContext(journey:)` from the engine's `Kante_V1_Journey`.
  A fix older than 45 s counts as none (underground), and a ride ends 5 min after its arrival unless GPS says otherwise.
- **Scan** (no context): reads any stop sign or vehicle display in view and lists what it recognised. Sign text is
  looked up with Kante `Search` near the traveller; a recognised display is checked with Kante `Identify`.

## How a vehicle is recognised

| Part | iOS | Web |
| --- | --- | --- |
| OCR | Vision `VNRecognizeTextRequest` (on device, nothing bundled); every other read looks closely at one vehicle's display band | Tesseract + PP-OCR |
| Vehicle boxes | Blocks of display text grown into a vehicle box (`DisplayRegions`); no detector model is bundled | YOLOX |
| Which vehicle, labels | `VehicleSession` / `VehicleReader` / `DisplayMatcher`: straight ports of `artrack.ts` / `arcore.ts`, same rules and constants | same |
| Board | Kante `Due` of the boarding stop every 15 s (`to` = where you get off); `Match` binds the trip when the plan has none | same (`Due`) |
| Arrow | A 3D arrow standing in the world (ARKit aligned with gravity and compass), plus a turn arrow in the card; only with GPS ≤ 30 m and a camera heading | a 2D arrow |

The labels follow the web's rules: navy "Your bus 10 → Rüti" only from this vehicle's own reads on a fresh, complete
board where every run with that display boards here and serves your stop; rose "Not yours" only from text naming
something listed, in two pictures; otherwise the display text alone. Because the boxes come from the text, they
arrive at the OCR's pace, so the tracker runs with `TrackLimits.textBoxes` (a track may miss a read or two).

## Tests

`scripts/test-ar-core.sh` runs the logic tests on the Mac without a simulator (SwiftPM): the web's matcher cases, the
display bench (`tools/display-bench`, same numbers as `tools/test_arcore.mts`: 70/111 and 24/35 right vehicles
accepted, none wrong), the web's scripted tracker scenarios, bearings, phases, sign text and the Kante adapters. The
same files run in the app's test bundle.

## Not done

- A vehicle detector model: text-derived boxes miss vehicles whose display was not read, and a crossing of two
  unread vehicles is not seen.
- Only a phone at a stop can tell how well Vision reads LED displays at a distance, and how steady the compass-aligned
  arrow is near trams.
- The web's debug capture ("save last 10 s") and the photo database of stops.
