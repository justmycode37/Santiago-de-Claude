# AR camera on a journey

The **AR camera** add-on (Settings › Add-ons; `apps/web/src/extensions/ar/`, see [extensions.md](extensions.md)): one **AR**
button per journey, beside **Start** in the journey's footer (`apps/web/src/extensions/ar/index.ts`). It opens Scan's live
camera (`apps/web/src/stopvision.ts`) in an AR mode that goes with you through the whole trip. There is no shutter: it runs by
itself until it is closed. `?ar=0` in the address hides the button (remembered; `?ar=1` shows it again).

## Through the trip

Once a second AR works out where on the trip you are (`arPhase()`): from GPS when it follows you on the trip
(`tracking.ts`), else from the live timetable (`journeyProgress()`), and guides you accordingly:

| Where you are | What AR does |
| --- | --- |
| Before the trip, on a walk, at a change, waiting at the stop | Guides you to the boarding point of your **next ride** and looks for its vehicle (everything in the table below). |
| On board | Says where to get off, how many stops are left and when (no vehicle search, no arrow). A ride counts as boarded once GPS has you past its stop's platform or moving off along it ([journeys.md](journeys.md)), or, without GPS, two minutes after it leaves: someone still on the platform keeps the vehicle search. |
| A ride that left without you | Stays on its stop; the banner says it has gone. |
| The last walk | An arrow to the destination and the distance. |
| There | "You're there". |

A new target (the next ride, or a changed boarding point) starts afresh: a new vehicle session (`artrack.ts`), a new
`Due` board for its stop, no labels of the last one. Answers still on their way for the old one (a board, a read,
a detection) are dropped by a generation counter. The camera and its permissions stay from the first tap. Scan's
`route()` follows the same ride, so its one stop tag and "your ride leaves from this side" agree with AR.

## On screen

Kept to what helps now: the close button; one tag over the stop you board from (Scan's other stops are left out);
the sign Scan read outlined without dimming the picture; vehicles outlined only when there is something to say
(green: yours, red: not yours, faint: what its display says; a vehicle with nothing read is not outlined); the
arrow while GPS and compass are good; and a two-line card at the bottom (what to do, and where). Scan's
"Point at a stop" line shows only for camera problems.

## Looking for your vehicle

| Part | How | Status |
| --- | --- | --- |
| Stop and boarding edge | Scan's sign OCR + GPS + compass. It outlines the sign and says where the next ride leaves from ([scan.md](scan.md)). | Live |
| Vehicle outline | YOLOX-tiny with 8-bit weights (Megvii, Apache-2.0, `apps/web/src/ppocr.ts`, served from `models/yolox/`, 5 MB) in onnxruntime-web finds buses, trams and trains about 3× a second, from a 1080p camera, in a worker of its own (`apps/web/src/yolox-host.ts`, `apps/web/src/yolox-worker.ts`; on the page only where no worker can run it) (`?arres=max`: 4K). If it averages over 220 ms a picture on the phone (detections during which the display reader opened its models are not timed), YOLOX-nano (3.7 MB, half the time) takes over; `?ardet=nano` or `?ardet=tiny` fixes one. Tiny finds more far vehicles than nano and merges fewer side-by-side ones into one box ([ar-labels-bench.md](https://github.com/justmycode37/Santiago-de-Claude/blob/491dfc228b0b6141003b685bd9db367be5494287/archive/docs/ar-labels-bench.md)); both replaced COCO-SSD ([ar-reading-range.md](https://github.com/justmycode37/Santiago-de-Claude/blob/491dfc228b0b6141003b685bd9db367be5494287/archive/docs/ar-reading-range.md)). | Live; speed on phones not measured |
| Display reading | PP-OCRv5 (mobile detector + latin recogniser, `apps/web/src/ppocr.ts`, onnxruntime-web) reads one vehicle's display band at a time at full camera resolution, and a band across the road every fourth turn. Vehicles whose display is not known yet go first; a known one is read again every 1.5 s (`readTarget`). Scan reads signs with the same models (opened once, one reading at a time) on the whole picture. The models run in a worker of their own (`apps/web/src/ppocr-reader.ts`, `apps/web/src/ppocr-worker.ts`; on the page only where no worker can run them), so the page's thread is free for the camera view; each worker (this one, the vehicle detector's) has its own copy of onnxruntime's runtime, the models are in memory once. The models are Hugging Face's at fixed revisions, published with the site (`apps/web/scripts/models.mts` downloads them at build time from the repository's release `models`) and SHA-256 checked; only a matching copy is kept in Cache Storage (and only a mismatching cached copy is dropped). A failed load waits 1 min before trying again, doubling up to 30 min. The reader's worker (onnxruntime's working memory, about 200 MB, and the models) is let go 2 min after the camera closes; opened again within that time, AR finds it ready. | Live; reads rendered LED displays near and far (`tools/cli-checks.mts check-ppocr`); real displays and phone speed not measured |
| Which vehicle | Every detected vehicle is a track (`apps/web/src/artrack.ts`). Every read, stamped with the moment its picture was taken, goes to the track whose box held it then, and the matching shared with the phones ([ar-matching.md](ar-matching.md)) compares it with the ride and the Kante `Due` board. Green, red or the display text only, by the rules below. | Live |
| Banner | Your run, found on the board by its `tripId` and `serviceDate`: when it comes, and the boarding point when it changed. Times go stale 40 s after the last good poll. | Live |
| The way | A direction arrow toward the boarding edge plus the distance. Drawn only with a fresh compass heading and GPS accuracy of 30 m or better. | Live; a direction only, not anchored to the floor |

## The labels

The rules come from [ar-recognition-plan.md](https://github.com/justmycode37/Santiago-de-Claude/blob/491dfc228b0b6141003b685bd9db367be5494287/archive/docs/ar-recognition-plan.md) and hold by construction:

- **Green** ("Your bus 10 → Rüti"): the display matcher accepts this vehicle's own reads; the board is fresh and
  complete (`Due`'s `complete`); every run on the board with that display (also one timed as departed) can be
  boarded here (`pickup`) and lets you off at your stop (`servesTo`; your own trip counts when the engine does not
  say). Two vehicles that would both be green are both shown neutral.
- **Red** ("Not yours: 9 → Wabern", "Not in service"): text only, in two distinct frames, on a fresh board, and
  only when it names something: another departure on the board, a stop of your route before yours (a short turn),
  or out of service. A contradiction that names nothing listed ("7 Detrina" for "7 Ostring") is how correlated
  misreads of the right display look on the bench, so it gets no label. Reads of pictures taken within 0.12 s
  (Scan's sign reading and a display reading of the same picture) are one frame.
- **Not yours, whichever it is:** when a clear read fits up to three other departures about equally and clearly
  not the rider's display (a clean "Wabern" while a 9 and a 19 both go to Wabern, Tram-Endstation), it counts for red
  naming all of them ("Not yours: 9/19 → Wabern, Tram-Endstation"). The board's live times only order the names
  (the likelier in view first); they never make a vehicle green or red, and never set the rider's display aside.
- Otherwise the display text alone ("Display: 10 → Rüti"), or nothing. Timing never labels a vehicle.
- **Memory.** A vehicle keeps what its display said while it stays the same vehicle: once two pictures within 6 s
  match the same listed display on a fresh, complete board and none names another (or, for green only, one very
  clear picture), it stays green
  or red through garbled and unreadable reads, as when it passes side-on, for 20 s after the last picture that said
  it again. The colour is still decided against the live board at every moment (a stale board takes it away; a
  board whose departures changed is checked against the vehicle's own pictures again). Two reads of one picture,
  also of a stalled video, are one frame (`apps/web/src/ppocr.ts`). One
  picture that contradicts it hides the label until a later picture says it again; a second forgets it.
- **Same vehicle?** A crossing, an ambiguous match between two detections, a fast pan, or a vehicle seen more than
  once that vanishes into the box forgets everything. A box seen in one detection only and smaller than half of a
  remembered vehicle's box is flicker on a part of it (a tram's rear section as it turns) and changes nothing. A box
  that grows or shrinks faster than one vehicle's does (by the time between detections, from the bench) hides a
  remembered label until it is read again and drops any other. A box holding most of another vehicle's box gets no
  colour. Two separate text groups in one box that each match a listed display mean two vehicles: no label. A vehicle
  missing from one detection is gone: seen again, it is a new vehicle without a label.
- Without memory, a label lapses 8 s after the read that made it.

`apps/web/tests/test_ar.mts` replays scripted events through this code (crossings, late reads, stale and truncated
boards, wrong quays, twin buses, express and local with the same display, short turns, memory and its guards) and
checks what is shown after each one. `archive/tools/ar_bench.mts` replays the public-video bench through it at the phone's
pace ([ar-labels-bench.md](https://github.com/justmycode37/Santiago-de-Claude/blob/491dfc228b0b6141003b685bd9db367be5494287/archive/docs/ar-labels-bench.md)). In Developer mode, `?ardebug=1` adds "Save last 10 s" for field tests ([ar-field-test.md](ar-field-test.md)); a saved
capture goes into `tools/ar-replays/` and is replayed there too.

`tools/perf/benches.mjs ar` times a tap on AR to the first picture each reader has processed, with Chromium's fake
camera showing a vehicle display and nothing cached; the libraries and models come from the site it is pointed at. The downloads decide it on a phone's connection: on 9 Mbit/s (`--throttle`) the detector's model, the
two PP-OCR models and onnxruntime's runtime are 20 MB. So the detector goes first: its model and onnxruntime's
runtime (fetched with its script, not after the first model; the model's download stops if onnxruntime cannot load)
download before the display reader's models start (15 s at most): the detector's first picture comes after about
13 s instead of 25 s, the display reader's after about 25 s as before. Starting the sign reader's download before
the camera made all of them later (they share the connection), so it waits for the camera.

It also counts the page's tasks over 50 ms. With the detector on the page, each detection was one; in its worker
(December 2026, built site, headless Chromium on a desktop, medians of 3) there are none in 8 s of AR instead of 20 (2.4 s), and with
the page slowed 4× (YOLOX-nano, `?ardet=nano`: without it only the slowed page switches) 5 instead of 25 (4.2 → 0.3 s). As many
detections, and the same boxes to the last digit on 66 photos of stops. While the worker looks at a picture, what reads, moves or
draws the tracks waits for it, as it did when the page was held up (`detectionGate()`), so the limits of `artrack.ts` still fit.

## The decision logic

What a display says is worked out by the rules shared with the phones ([ar-matching.md](ar-matching.md)), what several pictures say
together by `apps/web/src/artrack.ts`, which is DOM-free (`apps/web/tests/test_ar.mts`, part of `npm test`). On the display bench
(`tools/display-bench`) the right vehicle gets its green label in 73 of 111 passes, and in 29 of 35 of the held-out set. No wrong
vehicle gets one in either. Those numbers come from PP-OCR text on recorded video, not from the web's PP-OCR on a phone.

## Not done yet

- Floor-anchored arrows. iOS Safari has no WebXR, and the native app that drew them with ARKit is archived
  ([`archive/README.md`](https://github.com/justmycode37/Santiago-de-Claude/blob/491dfc228b0b6141003b685bd9db367be5494287/archive/README.md)).
- Fusing what the camera sees into the position (sign as a position anchor, compass bias). The planning reviews found
  that a close sign cannot correct the compass, and that a vehicle read says little about where you are.
- `Identify` as a consistency check. Its `bearing` is the vehicle's travel direction, not the camera heading.
- From [the plan](https://github.com/justmycode37/Santiago-de-Claude/blob/491dfc228b0b6141003b685bd9db367be5494287/archive/docs/ar-recognition-plan.md): the `due` archive runs once enabled on the server
  (`deploy/units/kante-due-archive.service`); its comparison with Ist-Daten (`engine/tools/measure/ist_daten_hops.py compare`) needs
  a few days of it. The per-track posterior (step 4) is deferred ([ar-ambiguity-audit.md](https://github.com/justmycode37/Santiago-de-Claude/blob/491dfc228b0b6141003b685bd9db367be5494287/archive/docs/ar-ambiguity-audit.md)).
  The iOS PP-OCR text detector (step 3) waits for a measurement of Vision on small displays, which needs a Mac.
- **Only a real phone at a real stop can tell:** detector and PP-OCR speed, LED display reading, the gyro shift's
  axes, compass bias near trams, the iOS permission flow, battery and heat ([ar-field-test.md](ar-field-test.md)).
