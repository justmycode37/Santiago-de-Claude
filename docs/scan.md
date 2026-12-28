# Scan: recognising stops with the camera

Scan opens the rear camera (or takes a photo); in the app it is reached through the **AR** button of a journey
([ar.md](ar.md)), no longer from the ••• menu. Code: `stopvision.ts`, loaded on first use; the photo
database `data/stop-images/` is built by `tools/build_stop_images.py`. Its `pca.js` (the projection of the photo
fingerprints) loads only with the photo model, so the AR camera never asks for it.

## What it tells you

Three separate answers, each only as far as the evidence goes:

| Answer | From | Said as |
| --- | --- | --- |
| **Which stop** | The stop name on the sign (OCR), checked against the stops around you | "Recognised" only with a read, distinctive name; GPS, compass and photos alone say "Nearby" |
| **Which edge you're looking at** | Bay letter or destinations on that sign (only text on the same sign as the name), photos of that edge, the compass | "You're looking at Bay B (towards …)", "(probably)" when it is not certain |
| **Which side of the road you're on** | GPS, only for bus/tram stops whose two edges clearly face each other across one road, when the fix is precise enough; or the compass while you look across at the other side's sign | "You're at …; … is across the road", or "not clear from GPS" |

During a journey it adds where your next ride leaves: from this side, from the other side ("Cross over" only when
the stop is recognised, the boarding edge is confirmed and your side is certain), or from another stop. The
boarding edge comes from the route; the Kante engine's `Due` confirms it live (by bay letter, or by the
direction the vehicle leaves in where edges have no letters).

When the sign clearly names a stop far from your GPS position, Scan says "Check location: sign and location
disagree" instead of showing the wrong stop.

The sign that was read is **outlined in the picture** (the rest dimmed, a label with the stop and bay; green when
recognised, orange for a conflict). The outline is measured from where the words were read; it disappears when
the phone turns. Map-based pins (approximate) have a dashed border.

## What photos can and cannot do

Reference photos help decide **which stop** (as a tie-breaker; alone they pick the right stop among those around
you about two times in three). They are **not** used to decide which edge or side of the road: 84 % of the
street-level photos look along the road, like a dashcam, so both sides of a stop look alike in them, and only about
21 % of edges (Bern and Zürich) have a photo looking across the road at their own kerb. Edges come from the sign,
the compass, the edge positions in `data/stops/platforms.js`, the per-edge timetable and `Due`.

### The photo shown with a result

The sheet shows the closest reference photo as a 56 × 42 px picture with its credit and licence; the credit links
to the photo's own page (Commons, Panoramax, Mapillary). Commons photos load from upload.wikimedia.org's
thumbnails. Every other photo (Panoramax, from four instances) is a copy the site publishes itself,
`data/stop-images/thumbs/<hash>.webp`: 112 × 84 px WebP (2× the shown size, cut to 4:3 as shown), about 2 kB, named by
its content. `tools/build_stop_images.py --thumbs` makes them when `tools/build_stop_images.py` writes the tiles (or alone:
`--thumbs`), only for photos under a licence that allows a copy with credit (all are CC BY-SA 4.0 today); the tile's
ref is then `t:<hash>:<the photo's ref>`. December 2026: 2,064 copies for 2,080 refs, 3.8 MB in all. Nothing is
loaded ahead: the page asks for one picture when it shows a result (`loading="lazy"`), and the service worker keeps
the last 300 it was asked for (`THUMBS` in `apps/web/src/sw/sw.ts`). SBB's station photos (data.sbb.ch) are no longer a
source: their 20 stations all have 8-9 Commons photos.

## How the sign is read

- PP-OCRv5 (`ppocr.ts`, onnxruntime-web; the same models as the AR camera's display reader, opened once and shared
  through the `reader` hook) reads the whole picture, or the part around a tap. Scan's limits (`SIGN_LIMITS`): the
  detector sees the picture at 1280 px on its long side, up to 30 lines are read, each as the detector boxed it.
  One model reads one picture at a time, so a sign reading and a display reading wait for each other.
- The models run in a worker (`ppocr-reader.ts` starts `ppocr-worker.ts`, a classic worker with single-threaded
  WebAssembly, as the photo model's): the page only shrinks the picture to 1920 px and hands its pixels over, so the
  camera view keeps moving while a picture is read. The page fetches the models (Cache Storage, SHA-256 checked) and
  hands their bytes to the worker. Scan's own reader (`apps/web/scan-bench.html`, no AR camera) ends with its worker when Scan
  closes; with the AR camera's reader, Scan's readings still waiting are skipped. Without a worker the models open
  on the page, with the same results.
- `layoutOf()` turns PP-OCR's lines into words: each line split at its spaces, a word's box the share of the line
  its characters take, its confidence the line's score × 100. The stop name is the biggest text on a sign;
  destinations under it are smaller. All words count for matching names; the typical text size uses confident
  words only.
- One latin recogniser reads German, French and Italian signs, light-on-dark and dark-on-light alike, so there is
  no language to pick and no inverted second reading. A photo is read once.
- Every reading is sent to the app as a `scan:text` event (`{ text, tap }`, lines in reading order);
  platform/bay words are parsed with `SIGNLOC.parse` (signloc.ts) when it is loaded. A bay letter counts only
  next to a word like Kante, Gleis or Voie, so a bare "A" on a pole does not.

## Tested

With real Swiss stop-sign photos as the camera feed and simulated GPS/compass (headless Chromium, phone size):
sign + GPS recognised (Simmirank, Aspholz, Buchs Rathaus); no GPS: the big name wins over destinations (Aspholz);
wrong GPS: "Check location"; side of the road correct from both sides of Zürich Aspholz, "not clear" at ±15 m,
no verdict at the Aarau bus station (several bays close together). Missed: signs the reader cannot read (busy
scenes, small angled signs) stay "Nearby".

On 162 Commons photos of Swiss stop signs (`tools/scan-ocr-bench/`), with GPS at the stop: the right stop recognised
from 106 with PP-OCR, 77 with Tesseract.js (which Scan used before), each of de/fr/it better; no wrong stop with
either; about the same time per photo on a desktop (Node, one thread). None of the 10 platform letters was taken
from a sign (bare letters, see above). Not measured: speed on phones, and live video.

The page's thread during sign readings (`apps/web/scan-bench.html`, built site, headless Chromium on a desktop, three bench
photos, three readings each): on the page, each reading was one task as long as the reading itself (0.6–1.0 s; 2.6–4.2 s
with the CPU slowed 4×, about a phone's), the three of a photo one task of 1.8–3.0 s; in the worker, no task over
50 ms, and the same text read. Same 106 stops on `tools/scan-ocr-bench/`.

## Reusable by other features

| Piece | Where | What it does |
| --- | --- | --- |
| Sign layout | `layoutOf()`, `locateName()`, `signRegion()` in `stopvision.ts` | PP-OCR lines → words with picture-pixel boxes; where a name is written; the sign plate around it |
| Highlight overlay | `drawHighlight()` | Outline + dim + label for any box in picture pixels on a `object-fit: cover` video or image |
| Side of the road | `sideOf()`, `standing()` | Which of two facing edges you are at, from GPS + accuracy (abstains when unclear) |
| Edge names | `edgeName()`, `towards()` | "Bay A (towards …)" / "the stop towards …" from data/stops/platforms.js + GTFS lines |
| Next boarding point | `route` hook in `index.html` | The next ride of the journey under way: stop, edge index (also for Kante journeys), line, time, whether the edge is confirmed |
| Live boarding check | `checkRoute()` + `due` hook | Ties a ride to an edge with Kante `Due` (quay label or departure bearing) |
| Sign/GPS conflict | in `useText()` | A big, distinctive stop name far from the GPS fix |
| Text events | `scan:text` | Everything Scan reads, for other features (indoor positioning) |
| Word events | `scan:words` | Every word of each reading with its box in picture pixels and confidence (`ScanWordsDetail`), e.g. for vehicle displays (`ARCORE.read`) |
