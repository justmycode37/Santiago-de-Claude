# Models from Hugging Face

Published with the site under `models/hf/<repo>/<revision>/<file>`: `apps/web/scripts/models.mts` downloads them when the site is
built, at the fixed revision the app names, and checks them against their SHA-256; the page checks them again before
use (`apps/web/src/util.ts` `modelBytes()`). Unchanged from the originals. All under the Apache License 2.0
(https://www.apache.org/licenses/LICENSE-2.0).

- `PaddlePaddle/PP-OCRv5_mobile_det_onnx` and `PaddlePaddle/latin_PP-OCRv5_mobile_rec_onnx` (PaddleOCR's PP-OCRv5
  mobile text detector and latin recogniser): the AR camera's display reader (`apps/web/src/ppocr.ts`).
- `onnx-community/dinov2-small`, `onnx/model_quantized.onnx` (Meta's DINOv2 ViT-S/14, 8-bit ONNX export): Scan's photo
  fingerprints (`apps/web/src/stopvision.ts`, `tools/build_stop_images.py`).
