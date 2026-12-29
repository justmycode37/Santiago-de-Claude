# Vehicle display bench (recorded video)

Labelled Bern bus and tram passes, with each frame's vehicle boxes and OCR text, for measuring which vehicle the
camera thinks it sees from its destination display. `apps/web/tests/test_ar.mts` (part of `npm test`) replays both sets
through `apps/web/src/artrack.ts` and checks the numbers.

| Path | Content |
| --- | --- |
| `data/bern-video-ocr.json` | Per-frame detections and OCR text (boxes normalised, top-left origin) for 2,177 frames of four public videos, 1 frame/s. |
| `data/bern-video-events.json` | Frames grouped into vehicle passes (largest vehicle followed through consecutive frames). |
| `data/bern-video-labels.json` | 111 passes labelled with the line and destination shown. Video URLs are listed in the file. |
| `data/bern-board.json` | 39 bus/tram line–destination pairs from transport.opendata.ch stationboards at ten Bern stops (21 Nov 2026), the closed set the matcher chooses from. |
| `data-holdout/` | The held-out set in the same format: 3,243 frames at 2 frames/s from four other videos, 36 labelled passes. |
| `display-characters.json` | The latin recogniser's output characters (CTC blank first, space last), as in `apps/web/src/ppocr.ts`. From PaddlePaddle's latin_PP-OCRv5_mobile_rec, Apache-2.0. |
| `ocr_frames.py`, `ocr_frames.py events` | Rebuild the OCR and event files from any folder of frames. `ocr_frames.py` is the same PP-OCRv5 front end as `apps/web/src/ppocr.ts`. |
| `ocr_frames.py range-detect`, `ocr_frames.py range-crops` | The reading-range pilot (`archive/docs/ar-reading-range.md`). |
| `ocr_frames.py render-demo` | Draws a pass's decisions onto its frames as a video. |

The videos themselves are not stored here. Rebuilding the OCR (Python 3.12+, `onnxruntime`,
`opencv-python-headless`, `pyclipper`, `ultralytics` with its CLIP dependency; PP-OCRv5 models from the PaddlePaddle
Hugging Face repos, YOLOE-11s-seg from the Ultralytics v8.3.0 release):

```sh
id=bern-video-1                                  # one folder of frames per video
mkdir -p frames/$id && ffmpeg -i video.mp4 -vf fps=1 -q:v 3 frames/$id/%05d.jpg
python -I tools/display-bench/ocr_frames.py --models MODELS --images frames --recursive --min-height 0.22 --skip-scene --out ocr.json
python -I tools/display-bench/ocr_frames.py events ocr.json --frames frames --out label     # events.json + labelling sheets
```

The bench was built for the native iOS app, now archived. Its Swift runner, the numbers it measured and how the sets
were labelled are in the [original Swift benchmark](https://github.com/justmycode37/Santiago-de-Claude/tree/0c22fc9cf143b3cafb629df917167dd0ef433101/archive/rightside/tools/display-bench).
