"""PC front end and pipeline helpers for the vehicle display benchmark.

Default mode runs YOLOE + PP-OCRv5 on frames (same CLI as before):
  python -I ocr_frames.py --models DIR --images DIR --out ocr.json [--labels FILE] [--no-detector]

Subcommands (consolidated from make_events, range_detect, range_crops, render_demo, quantize_yolox):
  python -I ocr_frames.py events OCR_JSON... --frames DIR --out DIR
  python -I ocr_frames.py range-detect --models DIR --frames DIR/VIDEO --out detections.jsonl
  python -I ocr_frames.py range-crops --bench DIR --video VIDEO --detections FILE --frames DIR --models DIR --out DIR
  python -I ocr_frames.py render-demo ROOT NAME TITLE
  python -I ocr_frames.py quantize-yolox OUT.onnx [yolox_tiny.onnx]
"""
import argparse, difflib, hashlib, json, math, os, subprocess, sys, tempfile, textwrap, time, unicodedata, urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
CHARS = os.path.join(HERE, "display-characters.json")
PROMPTS = ["city bus", "tramway", "train"]
KINDS = ["bus", "tram", "train"]


def iou(a, b):
    ax1, ay1, bx1, by1 = a[0] + a[2], a[1] + a[3], b[0] + b[2], b[1] + b[3]
    inter = max(0, min(ax1, bx1) - max(a[0], b[0])) * max(0, min(ay1, by1) - max(a[1], b[1]))
    return inter / max(1e-9, a[2] * a[3] + b[2] * b[3] - inter)


def load_yolo(models_dir):
    from ultralytics import YOLOE
    yolo = YOLOE(os.path.join(models_dir, "yoloe-11s-seg.pt"))
    yolo.set_classes(PROMPTS, yolo.get_text_pe(PROMPTS))
    return yolo


class TextDetector:
    def __init__(self, path):
        import onnxruntime as ort
        self.session = ort.InferenceSession(path, providers=["CPUExecutionProvider"])

    def __call__(self, bgr, limit=960):
        import cv2, numpy as np, pyclipper
        h, w = bgr.shape[:2]
        m = max(h, w)
        scale = min(1.0, limit / m) if m > limit else (limit / m if m < 320 else 1.0)
        nh, nw = max(32, round(h * scale / 32) * 32), max(32, round(w * scale / 32) * 32)
        img = (cv2.resize(bgr, (nw, nh)).astype(np.float32) / 255.0 - [0.485, 0.456, 0.406]) / [0.229, 0.224, 0.225]
        prob = self.session.run(None, {self.session.get_inputs()[0].name: img.transpose(2, 0, 1)[None].astype(np.float32)})[0][0, 0]
        mask = (prob > 0.3).astype(np.uint8)
        contours, _ = cv2.findContours(mask, cv2.RETR_LIST, cv2.CHAIN_APPROX_SIMPLE)
        boxes = []
        for c in contours[:1000]:
            if cv2.contourArea(c) < 6:
                continue
            x, y, bw, bh = cv2.boundingRect(c)
            if float(prob[y:y + bh, x:x + bw][mask[y:y + bh, x:x + bw] > 0].mean()) < 0.6:
                continue
            poly = cv2.boxPoints(cv2.minAreaRect(c))
            length = cv2.arcLength(poly, True)
            if not length:
                continue
            off = pyclipper.PyclipperOffset()
            off.AddPath([tuple(p) for p in poly.astype(np.int64)], pyclipper.JT_ROUND, pyclipper.ET_CLOSEDPOLYGON)
            grown = off.Execute(cv2.contourArea(poly) * 1.6 / length)
            if not grown:
                continue
            g = np.array(grown[0], dtype=np.float64)
            x0, y0 = max(0, float(g[:, 0].min()) / nw), max(0, float(g[:, 1].min()) / nh)
            x1, y1 = min(1, float(g[:, 0].max()) / nw), min(1, float(g[:, 1].max()) / nh)
            if (y1 - y0) * h >= 5 and (x1 - x0) * w >= 5:
                boxes.append((x0, y0, x1, y1))
        return boxes


class TextRecognizer:
    def __init__(self, path):
        import onnxruntime as ort
        self.session = ort.InferenceSession(path, providers=["CPUExecutionProvider"])
        self.chars = json.load(open(CHARS, encoding="utf-8"))

    def __call__(self, bgr):
        import cv2, numpy as np
        h, w = bgr.shape[:2]
        if h < 4 or w < 4:
            return "", 0.0
        nw = int(min(1600, max(16, math.ceil(48 * w / h))))
        img = cv2.resize(bgr, (nw, 48)).astype(np.float32) / 127.5 - 1.0
        tensor = np.zeros((1, 3, 48, max(320, nw)), np.float32)
        tensor[0, :, :, :nw] = img.transpose(2, 0, 1)
        out = self.session.run(None, {self.session.get_inputs()[0].name: tensor})[0][0]
        text, scores, prev = "", [], -1
        for i, p in zip(out.argmax(1), out.max(1)):
            if i != 0 and i != prev:
                text += self.chars[i] if i < len(self.chars) else ""
                scores.append(float(p))
            prev = i
        return text.strip(), (float(np.mean(scores)) if scores else 0.0)


def read_region(image, region, det, rec, upscale_to=1600):
    import cv2
    H, W = image.shape[:2]
    x0, y0, x1, y1 = region
    px0, py0, px1, py1 = int(x0 * W), int(y0 * H), int(math.ceil(x1 * W)), int(math.ceil(y1 * H))
    crop = image[py0:py1, px0:px1]
    if crop.shape[0] < 16 or crop.shape[1] < 16:
        return []
    scale = min(2.0, upscale_to / crop.shape[1])
    if scale > 1:
        crop = cv2.resize(crop, None, fx=scale, fy=scale, interpolation=cv2.INTER_CUBIC)
    ch, cw = crop.shape[:2]
    out = []
    for bx0, by0, bx1, by1 in det(crop):
        piece = crop[int(by0 * ch):int(math.ceil(by1 * ch)), int(bx0 * cw):int(math.ceil(bx1 * cw))]
        text, score = rec(piece)
        if not text:
            continue
        gx0, gy0 = (px0 + bx0 * (px1 - px0)) / W, (py0 + by0 * (py1 - py0)) / H
        gx1, gy1 = (px0 + bx1 * (px1 - px0)) / W, (py0 + by1 * (py1 - py0)) / H
        out.append({"text": text, "score": round(score, 4),
                    "box": [round(gx0, 5), round(gy0, 5), round(gx1 - gx0, 5), round(gy1 - gy0, 5)]})
    return out


def merge(texts):
    result = []
    for t in texts:
        dup = next((r for r in result if r["text"] == t["text"] and iou(r["box"], t["box"]) > 0.5), None)
        if dup is None:
            result.append(t)
        elif t["score"] > dup["score"]:
            dup.update(t)
    return result


def cmd_ocr(argv):
    import cv2, numpy as np
    ap = argparse.ArgumentParser()
    ap.add_argument("--models", required=True)
    ap.add_argument("--images", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--labels")
    ap.add_argument("--no-detector", action="store_true")
    ap.add_argument("--min-height", type=float, default=0.0)
    ap.add_argument("--skip-scene", action="store_true")
    ap.add_argument("--recursive", action="store_true")
    ap.add_argument("--only")
    args = ap.parse_args(argv)
    det, rec = TextDetector(os.path.join(args.models, "det.onnx")), TextRecognizer(os.path.join(args.models, "rec.onnx"))
    yolo = None if args.no_detector else load_yolo(args.models)
    if args.recursive:
        names = sorted(os.path.relpath(os.path.join(d, f), args.images).replace(os.sep, "/")
                       for d, _, fs in os.walk(args.images) for f in fs if f.lower().endswith((".jpg", ".png")))
    else:
        names = sorted(os.listdir(args.images))
    if args.only:
        names = [n for n in names if n.startswith(args.only)]
    if args.labels:
        wanted = {e["image"] for e in json.load(open(args.labels, encoding="utf-8"))["images"]}
        names = [n for n in names if n in wanted]
    frames, done = [], set()
    if os.path.exists(args.out + "l"):
        for line in open(args.out + "l", encoding="utf-8"):
            try:
                frame = json.loads(line)
                frames.append(frame)
                done.add(frame["image"])
            except ValueError:
                pass
    with open(args.out + "l", "a", encoding="utf-8") as checkpoint:
        for name in names:
            if name in done:
                continue
            image = cv2.imread(os.path.join(args.images, name))
            if image is None:
                continue
            started, vehicles = time.perf_counter(), []
            if yolo is not None:
                res = yolo.predict(image[:, :, ::-1].copy(), imgsz=512, conf=0.25, verbose=False)[0]
                H, W = image.shape[:2]
                for i in np.argsort(-res.boxes.conf.cpu().numpy())[:3]:
                    x0, y0, x1, y1 = res.boxes.xyxy[i].cpu().numpy().tolist()
                    box = [x0 / W, y0 / H, x1 / W, y1 / H]
                    if box[3] - box[1] < args.min_height:
                        continue
                    upper = [box[0], box[1], box[2], box[1] + (box[3] - box[1]) * 0.55]
                    texts = merge(read_region(image, box, det, rec) + read_region(image, upper, det, rec))
                    vehicles.append({"kind": KINDS[int(res.boxes.cls[i])], "score": round(float(res.boxes.conf[i]), 4),
                                     "box": [round(box[0], 5), round(box[1], 5), round(box[2] - box[0], 5), round(box[3] - box[1], 5)],
                                     "texts": texts})
            whole = [] if args.skip_scene or vehicles else read_region(image, [0, 0, 1, 1], det, rec, upscale_to=2400)
            frames.append({"image": name, "width": image.shape[1], "height": image.shape[0], "vehicles": vehicles,
                           "sceneTexts": whole, "ms": round((time.perf_counter() - started) * 1000)})
            checkpoint.write(json.dumps(frames[-1], ensure_ascii=False) + "\n")
            checkpoint.flush()
            print(name, len(vehicles), "vehicles", len(whole), "scene texts", file=sys.stderr)
    json.dump({"engine": "pc: yoloe-11s-seg.pt + PP-OCRv5 mobile det + latin_PP-OCRv5_mobile_rec (onnxruntime CPU)",
               "frames": frames}, open(args.out, "w", encoding="utf-8"), ensure_ascii=False, indent=1)


def cmd_events(argv):
    import cv2, numpy as np
    ap = argparse.ArgumentParser()
    ap.add_argument("ocr", nargs="+")
    ap.add_argument("--frames", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--per-sheet", type=int, default=6)
    ap.add_argument("--min-frames", type=int, default=2)
    args = ap.parse_args(argv)
    frames = sorted((f for p in args.ocr for f in json.load(open(p, encoding="utf-8"))["frames"]), key=lambda f: f["image"])
    events, current, previous, boxes = [], None, None, {}
    for f in frames:
        video, index = f["image"].split("/")[0], int(os.path.splitext(f["image"].split("/")[-1])[0])
        vehicle = max(f["vehicles"], key=lambda v: v["box"][3], default=None)
        same = (current and vehicle and previous and previous[0] == video
                and index - previous[1] <= 2 and iou(previous[2], vehicle["box"]) >= 0.2)
        if vehicle is None:
            current = None
        elif same:
            current["frames"].append(f["image"])
        else:
            current = {"id": len(events), "video": video, "frames": [f["image"]]}
            events.append(current)
        if vehicle is not None:
            boxes[f["image"]] = vehicle["box"]
            previous = (video, index, vehicle["box"])
            if current is not None and vehicle["box"][3] >= current.get("bestHeight", 0):
                current["bestHeight"], current["best"], current["bestBox"] = vehicle["box"][3], f["image"], vehicle["box"]
    os.makedirs(args.out, exist_ok=True)
    json.dump({"events": events}, open(os.path.join(args.out, "events.json"), "w", encoding="utf-8"), indent=1)
    tile_w, tile_h = 640, 250
    labelled = [e for e in events if len(e["frames"]) >= args.min_frames]
    for start in range(0, len(labelled), args.per_sheet):
        chunk = labelled[start:start + args.per_sheet]
        sheet = np.full((tile_h * len(chunk), tile_w * 2, 3), 40, np.uint8)
        for k, e in enumerate(chunk):
            views = [e["frames"][0], e["frames"][len(e["frames"]) // 2] if e["best"] == e["frames"][0] else e["best"]]
            for j, name in enumerate(views):
                img = cv2.imread(os.path.join(args.frames, name))
                H, W = img.shape[:2]
                x, y, w, h = boxes[name]
                c = img[int(max(0, y - 0.03) * H):int(min(1, y + h * 0.55) * H),
                        int(max(0, x - 0.02) * W):int(min(1, x + w + 0.02) * W)]
                sc = min(tile_w / c.shape[1], (tile_h - 24) / c.shape[0])
                c = cv2.resize(c, None, fx=sc, fy=sc, interpolation=cv2.INTER_AREA if sc < 1 else cv2.INTER_CUBIC)
                sheet[k * tile_h + 24:k * tile_h + 24 + c.shape[0], j * tile_w:j * tile_w + c.shape[1]] = c
            cv2.putText(sheet, f"#{e['id']}  ({len(e['frames'])} frames)", (6, k * tile_h + 18), cv2.FONT_HERSHEY_SIMPLEX, 0.6, (0, 255, 255), 2)
        cv2.imwrite(os.path.join(args.out, f"sheet-{start // args.per_sheet:02d}.jpg"), sheet, [cv2.IMWRITE_JPEG_QUALITY, 88])
    print(len(events), "events")


def cmd_range_detect(argv):
    import cv2, numpy as np
    ap = argparse.ArgumentParser()
    ap.add_argument("--models", required=True)
    ap.add_argument("--frames", required=True)
    ap.add_argument("--out", required=True)
    a = ap.parse_args(argv)
    yolo = load_yolo(a.models)
    done = {json.loads(l)["image"] for l in open(a.out, encoding="utf-8") if l.strip()} if os.path.exists(a.out) else set()
    video = os.path.basename(os.path.normpath(a.frames))
    with open(a.out, "a", encoding="utf-8") as out:
        for name in sorted(os.listdir(a.frames)):
            key = f"{video}/{name}"
            if key in done or not name.endswith(".jpg"):
                continue
            img = cv2.imread(os.path.join(a.frames, name))
            H, W = img.shape[:2]
            res = yolo.predict(img[:, :, ::-1].copy(), imgsz=512, conf=0.25, verbose=False)[0]
            boxes = []
            for i in np.argsort(-res.boxes.conf.cpu().numpy())[:6]:
                x0, y0, x1, y1 = res.boxes.xyxy[i].cpu().numpy().tolist()
                boxes.append({"kind": KINDS[int(res.boxes.cls[i])], "score": round(float(res.boxes.conf[i]), 4),
                              "box": [round(x0 / W, 5), round(y0 / H, 5), round((x1 - x0) / W, 5), round((y1 - y0) / H, 5)]})
            out.write(json.dumps({"image": key, "width": W, "height": H, "vehicles": boxes}) + "\n")
            out.flush()


def track_boxes(frames):
    tracks, live, nid = {}, [], 0
    for n, boxes in frames:
        live = [(tid, ln, lb) for tid, ln, lb in live if n - ln <= 2]
        pairs = sorted(((iou(lb, b), i, j) for i, (_, _, lb) in enumerate(live) for j, b in enumerate(boxes)), reverse=True)
        used_t, used_b, nxt = set(), set(), []
        for v, i, j in pairs:
            if v < 0.3 or i in used_t or j in used_b:
                continue
            ratio = boxes[j][3] / max(1e-6, live[i][2][3])
            if ratio > 1.35 or ratio < 1 / 1.35:
                continue
            used_t.add(i)
            used_b.add(j)
            tid = live[i][0]
            tracks[tid].append((n, boxes[j]))
            nxt.append((tid, n, boxes[j]))
        nxt.extend(l for i, l in enumerate(live) if i not in used_t)
        for j, b in enumerate(boxes):
            if j not in used_b:
                tracks[nid] = [(n, b)]
                nxt.append((nid, n, b))
                nid += 1
        live = nxt
    return tracks


def _fold(s):
    s = unicodedata.normalize("NFKD", s.replace("ß", "ss")).encode("ascii", "ignore").decode().lower()
    return "".join(c for c in s if c.isalnum())


def _names_display(text, line, destination):
    t = _fold(text)
    if not t:
        return False
    fl = _fold(line)
    if t == fl or (t.startswith(fl) and len(t) > len(fl) + 2):
        return True
    parts = [_fold(destination)] + [_fold(x) for x in destination.split(",")] + [_fold(w) for w in destination.replace(",", " ").split() if len(w) >= 4]
    return any(len(t) >= 3 and difflib.SequenceMatcher(None, t, p).ratio() >= 0.7 for p in parts if p)


def cmd_range_crops(argv):
    import cv2, numpy as np
    ap = argparse.ArgumentParser()
    for k in ("--bench", "--video", "--detections", "--frames", "--models", "--out"):
        ap.add_argument(k, required=True)
    ap.add_argument("--fps", type=float, default=5)
    ap.add_argument("--bench-fps", type=float, default=1)
    ap.add_argument("--reuse")
    a = ap.parse_args(argv)
    det, rec = TextDetector(os.path.join(a.models, "det.onnx")), TextRecognizer(os.path.join(a.models, "rec.onnx"))
    load = lambda f: json.load(open(os.path.join(a.bench, f), encoding="utf-8"))
    events = {e["id"]: e for e in load("bern-video-events.json")["events"]}
    labels = [l for l in load("bern-video-labels.json")["labels"] if l["line"] != "-"]
    ocr1 = {f["image"]: f for f in load("bern-video-ocr.json")["frames"]}
    dets = [d for d in (json.loads(l) for l in open(a.detections, encoding="utf-8") if l.strip()) if d["image"].startswith(a.video + "/")]
    H, W = dets[0]["height"], dets[0]["width"]
    num = lambda name: int(os.path.splitext(name.split("/")[-1])[0])
    frames5 = {num(d["image"]): d for d in dets}
    tracks = track_boxes([(n, [v["box"] for v in frames5[n]["vehicles"]]) for n in sorted(frames5)])
    at = {(n, tuple(b)): tid for tid, pts in tracks.items() for n, b in pts}
    os.makedirs(os.path.join(a.out, "crops"), exist_ok=True)
    reuse = {(r["event"], r["frame"]): r for r in json.load(open(a.reuse, encoding="utf-8"))["frames"]} if a.reuse and os.path.exists(a.reuse) else {}
    meta, skipped, sized, tied, claimed = [], [], [], {}, {}
    for lab in labels:
        e = events.get(lab["event"])
        if not e or not e["frames"][0].startswith(a.video + "/"):
            continue
        tids, near, unmatched = set(), None, 0
        for name in e["frames"]:
            f1 = ocr1.get(name)
            if not f1 or not f1["vehicles"]:
                continue
            v1 = max(f1["vehicles"], key=lambda v: v["box"][3])
            m = int(round((num(name) - 1) / a.bench_fps * a.fps)) + 1
            best = max(((iou(v1["box"], b), (m, tuple(b))) for b in [v["box"] for v in frames5.get(m, {"vehicles": []})["vehicles"]]), default=(0, None))
            if best[0] >= 0.5:
                tids.add(at[best[1]])
            else:
                unmatched += 1
            if near is None or v1["box"][3] > near["box"][3]:
                near = v1
        if len(tids) != 1 or near is None or unmatched:
            skipped.append({"event": lab["event"], "why": f"tracks: {len(tids)}, labelled views on no track: {unmatched}"})
            continue
        tid = tids.pop()
        tied[lab["event"]] = (tid, lab)
        claimed.setdefault(tid, []).append(lab["event"])

    def align(prev, cur):
        p = cv2.resize(prev, (cur.shape[1], cur.shape[0]), interpolation=cv2.INTER_LINEAR)
        (dx, dy), _ = cv2.phaseCorrelate(cv2.cvtColor(p, cv2.COLOR_BGR2GRAY).astype(np.float32),
                                         cv2.cvtColor(cur, cv2.COLOR_BGR2GRAY).astype(np.float32))
        return cv2.warpAffine(p, np.array([[1, 0, dx], [0, 1, dy]], dtype=np.float32), (cur.shape[1], cur.shape[0]), borderMode=cv2.BORDER_REPLICATE)

    for ev, (tid, lab) in sorted(tied.items()):
        if len(claimed[tid]) > 1:
            skipped.append({"event": ev, "why": f"its track also carries passes {claimed[tid]}"})
            continue
        crops, rows_out = [], []
        for n, box in tracks[tid]:
            img = cv2.imread(os.path.join(a.frames, f"{n:05d}.jpg"))
            x, y, w, h = box
            bx, by = int(max(0, x - 0.04 * w) * W), int(max(0, y) * H)
            bw, bh = max(1, int(min(1, x + 1.04 * w) * W) - bx), max(1, int(min(1, y + 0.55 * h) * H) - by)
            crops.append((n, box, img[by:by + bh, bx:bx + bw], (bx, by, bw, bh)))
        for k, (n, box, crop, r) in enumerate(crops):
            base = f"{lab['event']:03d}_{n:05d}"
            cv2.imwrite(os.path.join(a.out, "crops", base + ".png"), crop)
            row = {"event": lab["event"], "frame": n, "t": (n - 1) / a.fps, "line": lab["line"],
                   "destination": lab["destination"], "box": box, "glyphPx": None, "crop": base + ".png", "region": r}
            if k >= 2:
                three = [align(crops[k - 2][2], crop), align(crops[k - 1][2], crop), crop]
                best = max(three, key=lambda im: float(cv2.cvtColor(im, cv2.COLOR_BGR2GRAY).std()))
                cv2.imwrite(os.path.join(a.out, "crops", base + "_best.png"), best)
                cv2.imwrite(os.path.join(a.out, "crops", base + "_max.png"), np.maximum(np.maximum(three[0], three[1]), three[2]))
                row["best"], row["max"] = base + "_best.png", base + "_max.png"
            old = reuse.get((lab["event"], n))
            row["bench"] = old["bench"] if old and old["region"] == list(r) else read_region(crop, [0, 0, 1, 1], det, rec)
            rows_out.append(row)
        shares, by = [], []
        for row in rows_out:
            bx, byy, bw, bh = row["box"]
            if bx < 0.005 or byy < 0.005 or bx + bw > 0.995 or byy + bh > 0.995:
                continue
            hits = [(t["box"][3] * row["region"][3], t["text"]) for t in row["bench"] if _names_display(t["text"], lab["line"], lab["destination"])]
            if hits:
                hpx, text = max(hits)
                shares.append(hpx / (bh * H))
                by.append(text)
        share = sorted(shares)[len(shares) // 2] if shares else None
        for row in rows_out:
            row["glyphPx"] = round(share * row["box"][3] * H, 1) if share is not None else None
        meta += rows_out
        sized.append({"event": ev, "share": round(share, 4) if share is not None else None,
                      "from": len(shares), "texts": sorted(set(by))[:6]})
    json.dump({"video": a.video, "fps": a.fps, "frames": meta, "skipped": skipped, "sized": sized},
              open(os.path.join(a.out, "range.json"), "w", encoding="utf-8"), ensure_ascii=False)
    print(f"{len(meta)} frames, {len(skipped)} passes left out", file=sys.stderr)


def cmd_render_demo(argv):
    import cv2
    S, name, title = argv[0], argv[1], argv[2]
    rows = json.load(open(f"{S}/demo/{name}.json", encoding="utf-8"))
    colors = {"visualCandidate": (60, 200, 60), "conflicting": (40, 40, 230), "unknown": (160, 160, 160), "verifiedService": (200, 200, 0)}
    tmp, writer = f"{S}/demo/{name}.avi", None
    for r in rows:
        img = cv2.imread(os.path.join(f"{S}/holdout/frames", r["image"]))
        H, W = img.shape[:2]
        x, y, w, h = r["box"]
        c = colors.get(r["state"], (255, 255, 255))
        cv2.rectangle(img, (int(x * W), int(y * H)), (int((x + w) * W), int((y + h) * H)), c, 6)
        for lines, y0, sc in [
            ([(title, (255, 255, 255)), (f"Decision: {r['label']}  [{r['reason']}]", c)], 0, 0.9),
            ([(l, (230, 230, 230)) for l in textwrap.wrap("OCR: " + " | ".join(r["texts"][:8]) if r["texts"] else "OCR: (nothing read on this vehicle)", 120)[:2]]
             + [("This frame vs board: " + r["match"], (0, 220, 255))], None, 0.75),
        ]:
            hh = 34 * len(lines) + 14
            yy = H - hh if y0 is None else y0
            over = img.copy()
            cv2.rectangle(over, (0, yy), (W, yy + hh), (0, 0, 0), -1)
            cv2.addWeighted(over, 0.65, img, 0.35, 0, img)
            for k, (t, col) in enumerate(lines):
                cv2.putText(img, t, (16, yy + 34 * (k + 1)), cv2.FONT_HERSHEY_SIMPLEX, sc, col, 2, cv2.LINE_AA)
        if writer is None:
            writer = cv2.VideoWriter(tmp, cv2.VideoWriter_fourcc(*"MJPG"), 2, (W, H))
        writer.write(img)
    writer.release()
    out = f"{S}/demo/{name}.mp4"
    subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-i", tmp, "-vf", "scale=1280:-2", "-c:v", "libx264", "-pix_fmt", "yuv420p", "-crf", "24", out], check=True)
    os.remove(tmp)
    print(out)


def cmd_quantize_yolox(argv):
    from onnxruntime.quantization import QuantType, quantize_dynamic
    url = "https://github.com/Megvii-BaseDetection/YOLOX/releases/download/0.1.1rc0/yolox_tiny.onnx"
    tiny = "427cc366d34e27ff7a03e2899b5e3671425c262ea2291f88bb942bc1cc70b0f7"
    int8 = "133f59eee2aff39d5e0cf7e19438d4c677fb64392ce7141b6afdb085db4cafaf"
    sha = lambda p: hashlib.sha256(open(p, "rb").read()).hexdigest()
    out = argv[0]
    src = argv[1] if len(argv) > 1 else os.path.join(tempfile.mkdtemp(), "yolox_tiny.onnx")
    if not os.path.exists(src):
        urllib.request.urlretrieve(url, src)
    if sha(src) != tiny:
        sys.exit(f"{src}: not the release's yolox_tiny.onnx")
    quantize_dynamic(src, out, weight_type=QuantType.QUInt8)
    got = sha(out)
    print(out, got, "(as in src/yolox.ts)" if got == int8 else f"DIFFERENT from src/yolox.ts ({int8})")


COMMANDS = {
    "events": cmd_events, "range-detect": cmd_range_detect, "range-crops": cmd_range_crops,
    "render-demo": cmd_render_demo, "quantize-yolox": cmd_quantize_yolox,
}


def main(argv=None):
    argv = sys.argv[1:] if argv is None else argv
    if argv and argv[0] in COMMANDS:
        COMMANDS[argv[0]](argv[1:])
    else:
        cmd_ocr(argv)


if __name__ == "__main__":
    main()
