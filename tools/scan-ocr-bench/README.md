# Scan sign-reading bench

Real Swiss stop-sign photos with what their sign says, read by Scan's sign reader and judged by Scan's own matching
(`apps/web/src/stopvision.ts`: `useText`, `locateName`, candidate scoring, the stops of `data/stops/platforms.js` and the timetable lines
of `data/stop-images/` around the photo's place). It decided that Scan reads signs with PP-OCR (`apps/web/src/ppocr.ts`, the AR
camera's display reader) instead of Tesseract.js. Not part of `npm test`.

| File | What |
| --- | --- |
| `manifest.json` | 162 photos: Commons file, author, licence, the stop (UIC), what the sign says, region (de/fr/it, from the place), polarity, near/far, the platform letter on the sign if any, the GPS given to Scan (6 m from the stop's edge), SHA-256 of the downloaded file |
| `bench.mts --fetch` | Downloads the photos into `tools/cache/scan-ocr-bench/images/` (not committed) |
| `bench.mts` | Runs the engines and prints the table |

```sh
npm i --no-save onnxruntime-web@1.20.1 tesseract.js@6.0.1 jpeg-js@0.4.4   # tesseract.js only for the baseline
node tools/scan-ocr-bench/bench.mts --fetch
node tools/scan-ocr-bench/bench.mts                         # PP-OCR as Scan runs it, and Tesseract as Scan ran it
node tools/scan-ocr-bench/bench.mts --engines ppocr --det scan,960,p960,1280,p1280 --verbose
```

Wikimedia serves thumbnails only to clients that name a contact in their User-Agent: put yours in `$WIKIMEDIA_UA` or on
the first line of `~/.config/scan-ocr-bench/user-agent.txt` (`ScanOcrBench/1.0 (you@example.org)`). It is sent to
Wikimedia only and never printed. Downloads are one at a time, a second apart.

## What is measured

- **Stop recall**: Scan recognised the right stop from the sign (`recognised() === 'sign'`): the stop the photo is of,
  or a stop of the same name within 500 m (a station and its bus stop).
- **Wrong stop**: Scan recognised any other stop.
- **Edge recall / wrong edge**: on the 10 photos with a platform letter on the sign, the edge Scan took from the sign
  (`edgeOf()`: "Platform sign read" or "Destination read").
- **ms/photo**: each engine's own work on one photo, one thread, Node 24 with onnxruntime-web 1.20.1 (WASM) and
  tesseract.js 6.0.1, on a Ryzen 7 9800X3D with the machine otherwise idle. PP-OCR's time includes its pixel work
  in JS; Tesseract's is its `recognize()` calls only.

PP-OCR reads the whole picture once (`readRegion` with `SIGN_LIMITS`, then `layoutOf`, both from the app). Tesseract
is run as Scan ran it on a photo: four readings (page / sparse-text mode in turn, the upper part / the whole picture in
turn, polarity guessed from the picture and flipped on the second), grey, contrast 1.35, at most 1400 px wide, in the
language of the place.

## Results

162 photos (de 58, fr 59, it 45; light-on-dark 108, dark-on-light 54; near 100, far 62; 10 with a platform letter),
126 stops. Stops found from the sign:

| | All | de | fr | it | light-on-dark | dark-on-light | near | far | Wrong stop |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Tesseract (as Scan ran it) | 77 (48 %) | 28 | 28 | 21 | 47 | 30 | 54 | 23 | 0 |
| PP-OCR (as Scan runs it) | 106 (65 %) | 33 | 40 | 33 | 74 | 32 | 63 | 43 | 0 |

Platforms: 0 of 10 for both, no wrong one. Scan takes a platform from the sign only when its letter stands next to a
word like Kante, Gleis or Voie (`SIGNLOC.parse`), or from destinations only one edge serves; these signs show a bare
letter. So the bench says nothing about platform reading.

Time per photo (ms, mean; three runs on the idle machine, each engine in turn on every photo):

| Run | Tesseract all / de / fr / it | PP-OCR all / de / fr / it | PP-OCR ÷ Tesseract (worst region) |
| --- | --- | --- | --- |
| 1 | 722 / 783 / 622 / 773 | 688 / 658 / 774 / 614 | 0.95 (fr 1.24) |
| 2 | 716 / 777 / 621 / 762 | 685 / 655 / 773 / 607 | 0.96 (fr 1.24) |
| 3 | 725 / 788 / 629 / 769 | 707 / 692 / 800 / 606 | 0.98 (fr 1.27) |

Medians: Tesseract 568–577, PP-OCR 591. By polarity (run 3): dark-on-light 873 against 798, light-on-dark 624
against 688. Runs 1 and 2 used the variant `p1280`, run 3 Scan's own code (`scan`); each photo got the same verdict
in all three.

### How PP-OCR's settings were chosen

On the same photos (one run, every variant on every photo; the choice was made on this bench, there is no held-out
set):

| Variant | All | de | fr | it | ms |
| --- | --- | --- | --- | --- | --- |
| Tesseract | 77 | 28 | 28 | 21 | 743 |
| `960`: detector at 960 px, lines 20 % taller (the AR camera's) | 80 | 21 | 34 | 25 | 488 |
| `p960`: 960 px, lines as boxed | 97 | 26 | 41 | 30 | 487 |
| `1280`: 1280 px, lines 20 % taller | 94 | 26 | 35 | 33 | 698 |
| `p1280`: 1280 px, lines as boxed (Scan's `SIGN_LIMITS`) | 106 | 33 | 40 | 33 | 703 |

The AR camera reads each line 20 % taller for route numbers taller than their destination; on signs that made the
recogniser double letters ("Beleeveeplatz"). At 960 px German signs fell below Tesseract (26 against 28). 30 lines
a picture (the AR camera reads 8 per display crop); reading the lines in batches (`b960`) was no faster in a spot timing (not a full bench run).
Also tried, in an earlier run before a station and its bus stop of the same name counted as one: 640 px (the AR
camera's own size), 66 stops.

## How the photos were chosen

Commons files of Swiss stops, found through the stop photos of `data/stop-images/` and Commons categories of stops. 632
candidates (1280 px thumbnails) were labelled from 500 px previews by AI agents following written instructions: is
the stop's name readable on a sign, what it says, polarity, near/far, a platform letter on the same sign. 175 were
usable. Kept: usable with high or medium confidence, whose sign fits a stop within 500 m of where the photo is filed
(that stop is the answer). Left out: the photos Scan was developed on (Simmirank, Aspholz, Buchs Rathaus) and signs
naming no stop in the stop list. The labels were not checked by a person; a wrong label counts against both engines
alike.
