"""PC front end and pipeline helpers for the vehicle display benchmark (YOLOE + PP-OCRv5)."""

import argparse, difflib, hashlib, json, math, os, subprocess, sys, tempfile, textwrap, time, unicodedata, urllib.request
from os.path import join

HERE = os.path.dirname(os.path.abspath(__file__))
CHARS, PROMPTS, KINDS = (
    join(HERE, "display-characters.json"),
    ["city bus", "tramway", "train"],
    ["bus", "tram", "train"],
)
_jload = lambda p: json.load(open(p, encoding="utf-8"))
_jdump = lambda p, o, **kw: json.dump(o, open(p, "w", encoding="utf-8"), **kw)
_box = lambda x0, y0, x1, y1: [round(x0, 5), round(y0, 5), round(x1 - x0, 5), round(y1 - y0, 5)]
_fnum = lambda s: int(os.path.splitext(s.split("/")[-1])[0])
_fold = lambda s: "".join(
    c
    for c in unicodedata.normalize("NFKD", s.replace("ß", "ss")).encode("ascii", "ignore").decode().lower()
    if c.isalnum()
)


def _parse(argv, req="", opt="", flags="", typed=(), pos=()):
    ap = argparse.ArgumentParser()
    for k, kw in (
        list(pos)
        + [(k, {"required": True}) for k in req.split()]
        + [(k, {}) for k in opt.split()]
        + [(k, {"action": "store_true"}) for k in flags.split()]
        + [(k, {"type": t, "default": d}) for k, t, d in typed]
    ):
        ap.add_argument(k, **kw)
    return ap.parse_args(argv)


def _jsonl(path):
    out = []
    for line in open(path, encoding="utf-8") if os.path.exists(path) else ():
        try:
            out.append(json.loads(line))
        except ValueError:
            pass
    return out


def iou(a, b):
    inter = max(0, min(a[0] + a[2], b[0] + b[2]) - max(a[0], b[0])) * max(
        0, min(a[1] + a[3], b[1] + b[3]) - max(a[1], b[1])
    )
    return inter / max(1e-9, a[2] * a[3] + b[2] * b[3] - inter)


def load_yolo(models_dir):
    from ultralytics import YOLOE

    yolo = YOLOE(join(models_dir, "yoloe-11s-seg.pt"))
    yolo.set_classes(PROMPTS, yolo.get_text_pe(PROMPTS))
    return yolo


def detect_vehicles(yolo, img, limit, min_height=0.0):
    import numpy as np

    (H, W), b = img.shape[:2], yolo.predict(img[:, :, ::-1].copy(), imgsz=512, conf=0.25, verbose=False)[0].boxes
    return [
        (xy, {"kind": KINDS[int(b.cls[i])], "score": round(float(b.conf[i]), 4), "box": _box(*xy)})
        for i in np.argsort(-b.conf.cpu().numpy())[:limit]
        for x0, y0, x1, y1 in (b.xyxy[i].cpu().numpy().tolist(),)
        if (xy := [x0 / W, y0 / H, x1 / W, y1 / H])[3] - xy[1] >= min_height
    ]


class _Onnx:
    def __init__(self, path):
        import onnxruntime as ort

        self.session = ort.InferenceSession(path, providers=["CPUExecutionProvider"])

    def _run(self, x):
        return self.session.run(None, {self.session.get_inputs()[0].name: x})[0]


class TextDetector(_Onnx):
    def __call__(self, bgr, limit=960):
        import cv2, numpy as np, pyclipper

        h, w = bgr.shape[:2]
        m = max(h, w)
        sc = min(1.0, limit / m) if m > limit else (limit / m if m < 320 else 1.0)
        nh, nw = max(32, round(h * sc / 32) * 32), max(32, round(w * sc / 32) * 32)
        img = (cv2.resize(bgr, (nw, nh)).astype(np.float32) / 255.0 - [0.485, 0.456, 0.406]) / [0.229, 0.224, 0.225]
        prob = self._run(img.transpose(2, 0, 1)[None].astype(np.float32))[0, 0]
        mask, boxes = (prob > 0.3).astype(np.uint8), []
        for c in cv2.findContours(mask, cv2.RETR_LIST, cv2.CHAIN_APPROX_SIMPLE)[0][:1000]:
            x, y, bw, bh = cv2.boundingRect(c)
            if (
                cv2.contourArea(c) < 6
                or float(prob[y : y + bh, x : x + bw][mask[y : y + bh, x : x + bw] > 0].mean()) < 0.6
                or not (length := cv2.arcLength(poly := cv2.boxPoints(cv2.minAreaRect(c)), True))
            ):
                continue
            off = pyclipper.PyclipperOffset()
            off.AddPath([tuple(p) for p in poly.astype(np.int64)], pyclipper.JT_ROUND, pyclipper.ET_CLOSEDPOLYGON)
            if grown := off.Execute(cv2.contourArea(poly) * 1.6 / length):
                g = np.array(grown[0], dtype=np.float64)
                x0, y0, x1, y1 = (
                    *np.maximum(0.0, g.min(0) / (nw, nh)).tolist(),
                    *np.minimum(1.0, g.max(0) / (nw, nh)).tolist(),
                )
                if (y1 - y0) * h >= 5 and (x1 - x0) * w >= 5:
                    boxes.append((x0, y0, x1, y1))
        return boxes


class TextRecognizer(_Onnx):
    def __init__(self, path):
        super().__init__(path)
        self.chars = _jload(CHARS)

    def __call__(self, bgr):
        import cv2, numpy as np

        h, w = bgr.shape[:2]
        if min(h, w) < 4:
            return "", 0.0
        nw = int(min(1600, max(16, math.ceil(48 * w / h))))
        tensor = np.zeros((1, 3, 48, max(320, nw)), np.float32)
        tensor[0, :, :, :nw] = (cv2.resize(bgr, (nw, 48)).astype(np.float32) / 127.5 - 1.0).transpose(2, 0, 1)
        idx, probs = (out := self._run(tensor)[0]).argmax(1), out.max(1)
        keep = [(int(i), float(p)) for k, (i, p) in enumerate(zip(idx, probs)) if i and (k == 0 or i != idx[k - 1])]
        return "".join(self.chars[i] for i, _ in keep if i < len(self.chars)).strip(), (
            float(np.mean([p for _, p in keep])) if keep else 0.0
        )


def read_region(image, region, det, rec, upscale_to=1600):
    import cv2

    (H, W), (x0, y0, x1, y1) = image.shape[:2], region
    px0, py0, px1, py1 = int(x0 * W), int(y0 * H), int(math.ceil(x1 * W)), int(math.ceil(y1 * H))
    crop = image[py0:py1, px0:px1]
    if min(crop.shape[:2]) < 16:
        return []
    if (sc := min(2.0, upscale_to / crop.shape[1])) > 1:
        crop = cv2.resize(crop, None, fx=sc, fy=sc, interpolation=cv2.INTER_CUBIC)
    (ch, cw), pw, ph = crop.shape[:2], px1 - px0, py1 - py0
    return [
        {
            "text": text,
            "score": round(score, 4),
            "box": _box((px0 + bx0 * pw) / W, (py0 + by0 * ph) / H, (px0 + bx1 * pw) / W, (py0 + by1 * ph) / H),
        }
        for bx0, by0, bx1, by1 in det(crop)
        for text, score in (
            rec(crop[int(by0 * ch) : int(math.ceil(by1 * ch)), int(bx0 * cw) : int(math.ceil(bx1 * cw))]),
        )
        if text
    ]


def merge(texts):
    result = []
    for t in texts:
        if (dup := next((r for r in result if r["text"] == t["text"] and iou(r["box"], t["box"]) > 0.5), None)) is None:
            result.append(t)
        elif t["score"] > dup["score"]:
            dup.update(t)
    return result


def cmd_ocr(argv):
    import cv2

    a = _parse(
        argv,
        "--models --images --out",
        "--labels --only",
        "--no-detector --skip-scene --recursive",
        (("--min-height", float, 0.0),),
    )
    det, rec, yolo = (
        TextDetector(join(a.models, "det.onnx")),
        TextRecognizer(join(a.models, "rec.onnx")),
        None if a.no_detector else load_yolo(a.models),
    )
    raw = (
        sorted(
            os.path.relpath(join(d, f), a.images).replace(os.sep, "/")
            for d, _, fs in os.walk(a.images)
            for f in fs
            if f.lower().endswith((".jpg", ".png"))
        )
        if a.recursive
        else sorted(os.listdir(a.images))
    )
    wanted, frames = ({e["image"] for e in _jload(a.labels)["images"]} if a.labels else None), _jsonl(a.out + "l")
    done = {f["image"] for f in frames}
    names = [
        n for n in raw if n not in done and (not a.only or n.startswith(a.only)) and (wanted is None or n in wanted)
    ]
    with open(a.out + "l", "a", encoding="utf-8", buffering=1) as ckpt:
        for name in names:
            if (image := cv2.imread(join(a.images, name))) is None:
                continue
            started = time.perf_counter()
            vehicles = [
                {
                    **info,
                    "texts": merge(
                        read_region(image, xy, det, rec)
                        + read_region(image, [xy[0], xy[1], xy[2], xy[1] + (xy[3] - xy[1]) * 0.55], det, rec)
                    ),
                }
                for xy, info in (detect_vehicles(yolo, image, 3, a.min_height) if yolo is not None else ())
            ]
            whole = [] if a.skip_scene or vehicles else read_region(image, [0, 0, 1, 1], det, rec, upscale_to=2400)
            row = {
                "image": name,
                "width": image.shape[1],
                "height": image.shape[0],
                "vehicles": vehicles,
                "sceneTexts": whole,
                "ms": round((time.perf_counter() - started) * 1000),
            }
            frames.append(row)
            ckpt.write(json.dumps(row, ensure_ascii=False) + "\n")
            print(name, len(vehicles), "vehicles", len(whole), "scene texts", file=sys.stderr)
    _jdump(
        a.out,
        {
            "engine": "pc: yoloe-11s-seg.pt + PP-OCRv5 mobile det + latin_PP-OCRv5_mobile_rec (onnxruntime CPU)",
            "frames": frames,
        },
        ensure_ascii=False,
        indent=1,
    )


def cmd_events(argv):
    import cv2, numpy as np

    a = _parse(
        argv,
        "--frames --out",
        typed=(("--per-sheet", int, 6), ("--min-frames", int, 2)),
        pos=(("ocr", {"nargs": "+"}),),
    )
    events, current, previous, boxes = [], None, None, {}
    for f in sorted((f for p in a.ocr for f in _jload(p)["frames"]), key=lambda f: f["image"]):
        video, idx, v = (
            f["image"].split("/")[0],
            _fnum(f["image"]),
            max(f["vehicles"], key=lambda v: v["box"][3], default=None),
        )
        if v is None:
            current = None
            continue
        if (
            current
            and previous
            and previous[0] == video
            and idx - previous[1] <= 2
            and iou(previous[2], v["box"]) >= 0.2
        ):
            current["frames"].append(f["image"])
        else:
            current = {"id": len(events), "video": video, "frames": [f["image"]]}
            events.append(current)
        boxes[f["image"]], previous = v["box"], (video, idx, v["box"])
        if v["box"][3] >= current.get("bestHeight", 0):
            current.update(bestHeight=v["box"][3], best=f["image"], bestBox=v["box"])
    os.makedirs(a.out, exist_ok=True)
    _jdump(join(a.out, "events.json"), {"events": events}, indent=1)
    tw, th, labelled = 640, 250, [e for e in events if len(e["frames"]) >= a.min_frames]
    for start in range(0, len(labelled), a.per_sheet):
        chunk = labelled[start : start + a.per_sheet]
        sheet = np.full((th * len(chunk), tw * 2, 3), 40, np.uint8)
        for k, e in enumerate(chunk):
            for j, name in enumerate(
                (e["frames"][0], e["frames"][len(e["frames"]) // 2] if e["best"] == e["frames"][0] else e["best"])
            ):
                img = cv2.imread(join(a.frames, name))
                (H, W), (x, y, w, h) = img.shape[:2], boxes[name]
                c = img[
                    int(max(0, y - 0.03) * H) : int(min(1, y + h * 0.55) * H),
                    int(max(0, x - 0.02) * W) : int(min(1, x + w + 0.02) * W),
                ]
                sc = min(tw / c.shape[1], (th - 24) / c.shape[0])
                c = cv2.resize(c, None, fx=sc, fy=sc, interpolation=cv2.INTER_AREA if sc < 1 else cv2.INTER_CUBIC)
                sheet[k * th + 24 : k * th + 24 + c.shape[0], j * tw : j * tw + c.shape[1]] = c
            cv2.putText(
                sheet,
                f"#{e['id']}  ({len(e['frames'])} frames)",
                (6, k * th + 18),
                cv2.FONT_HERSHEY_SIMPLEX,
                0.6,
                (0, 255, 255),
                2,
            )
        cv2.imwrite(join(a.out, f"sheet-{start // a.per_sheet:02d}.jpg"), sheet, [cv2.IMWRITE_JPEG_QUALITY, 88])
    print(len(events), "events")


def cmd_range_detect(argv):
    import cv2

    a = _parse(argv, "--models --frames --out")
    yolo, video, done = (
        load_yolo(a.models),
        os.path.basename(os.path.normpath(a.frames)),
        {r["image"] for r in _jsonl(a.out)},
    )
    with open(a.out, "a", encoding="utf-8", buffering=1) as out:
        for name in (n for n in sorted(os.listdir(a.frames)) if n.endswith(".jpg") and f"{video}/{n}" not in done):
            img = cv2.imread(join(a.frames, name))
            out.write(
                json.dumps(
                    {
                        "image": f"{video}/{name}",
                        "width": img.shape[1],
                        "height": img.shape[0],
                        "vehicles": [info for _, info in detect_vehicles(yolo, img, 6)],
                    }
                )
                + "\n"
            )


def track_boxes(frames):
    tracks, live, nid = {}, [], 0
    for n, boxes in frames:
        live, used_t, used_b, nxt = [l for l in live if n - l[1] <= 2], set(), set(), []
        for v, i, j in sorted(
            ((iou(lb, b), i, j) for i, (_, _, lb) in enumerate(live) for j, b in enumerate(boxes)), reverse=True
        ):
            if (
                v >= 0.3
                and i not in used_t
                and j not in used_b
                and 1 / 1.35 <= boxes[j][3] / max(1e-6, live[i][2][3]) <= 1.35
            ):
                used_t.add(i)
                used_b.add(j)
                tracks[live[i][0]].append((n, boxes[j]))
                nxt.append((live[i][0], n, boxes[j]))
        nxt += [l for i, l in enumerate(live) if i not in used_t]
        for b in (b for j, b in enumerate(boxes) if j not in used_b):
            tracks[nid], nid = [(n, b)], nid + 1
            nxt.append((nid - 1, n, b))
        live = nxt
    return tracks


def _names_display(text, line, dest):
    t, fl = _fold(text), _fold(line)
    if not t:
        return False
    parts = [_fold(x) for x in [dest, *dest.split(","), *(w for w in dest.replace(",", " ").split() if len(w) >= 4)]]
    return (
        t == fl
        or (t.startswith(fl) and len(t) > len(fl) + 2)
        or any(len(t) >= 3 and difflib.SequenceMatcher(None, t, p).ratio() >= 0.7 for p in parts if p)
    )


def cmd_range_crops(argv):
    import cv2, numpy as np

    a = _parse(
        argv,
        "--bench --video --detections --frames --models --out",
        "--reuse",
        typed=(("--fps", float, 5), ("--bench-fps", float, 1)),
    )
    det, rec = TextDetector(join(a.models, "det.onnx")), TextRecognizer(join(a.models, "rec.onnx"))
    bf = lambda n, k: _jload(join(a.bench, f"bern-video-{n}.json"))[k]
    events, ocr1 = {e["id"]: e for e in bf("events", "events")}, {f["image"]: f for f in bf("ocr", "frames")}
    labels, dets = (
        [l for l in bf("labels", "labels") if l["line"] != "-"],
        [d for d in _jsonl(a.detections) if d["image"].startswith(a.video + "/")],
    )
    H, W, frames5 = dets[0]["height"], dets[0]["width"], {_fnum(d["image"]): d for d in dets}
    tracks = track_boxes([(n, [v["box"] for v in frames5[n]["vehicles"]]) for n in sorted(frames5)])
    at, cdir = {(n, tuple(b)): tid for tid, pts in tracks.items() for n, b in pts}, join(a.out, "crops")
    os.makedirs(cdir, exist_ok=True)
    reuse = (
        {(r["event"], r["frame"]): r for r in _jload(a.reuse)["frames"]} if a.reuse and os.path.exists(a.reuse) else {}
    )
    meta, skipped, sized, tied, claimed = [], [], [], {}, {}
    for lab in labels:
        if not (e := events.get(lab["event"])) or not e["frames"][0].startswith(a.video + "/"):
            continue
        hits_ev = [
            max(
                (
                    (iou(max(ocr1[nm]["vehicles"], key=lambda v: v["box"][3])["box"], v["box"]), (m, tuple(v["box"])))
                    for v in frames5.get(m, {}).get("vehicles", ())
                ),
                default=(0, None),
            )
            for nm in e["frames"]
            if nm in ocr1 and ocr1[nm]["vehicles"]
            for m in (int(round((_fnum(nm) - 1) / a.bench_fps * a.fps)) + 1,)
        ]
        tids, unmatched = {at[k] for sc, k in hits_ev if sc >= 0.5}, sum(sc < 0.5 for sc, _ in hits_ev)
        if len(tids) != 1 or unmatched:
            skipped.append(
                {"event": lab["event"], "why": f"tracks: {len(tids)}, labelled views on no track: {unmatched}"}
            )
            continue
        tied[lab["event"]] = ((tid := tids.pop()), lab)
        claimed.setdefault(tid, []).append(lab["event"])

    def align(prev, cur):
        hw = (cur.shape[1], cur.shape[0])
        p = cv2.resize(prev, hw, interpolation=cv2.INTER_LINEAR)
        (dx, dy), _ = cv2.phaseCorrelate(*(cv2.cvtColor(im, cv2.COLOR_BGR2GRAY).astype(np.float32) for im in (p, cur)))
        return cv2.warpAffine(
            p, np.array([[1, 0, dx], [0, 1, dy]], dtype=np.float32), hw, borderMode=cv2.BORDER_REPLICATE
        )

    for ev, (tid, lab) in sorted(tied.items()):
        if len(claimed[tid]) > 1:
            skipped.append({"event": ev, "why": f"its track also carries passes {claimed[tid]}"})
            continue
        crops, rows_out = [], []
        for n, box in tracks[tid]:
            img, (x, y, w, h) = cv2.imread(join(a.frames, f"{n:05d}.jpg")), box
            bx, by = int(max(0, x - 0.04 * w) * W), int(max(0, y) * H)
            bw, bh = max(1, int(min(1, x + 1.04 * w) * W) - bx), max(1, int(min(1, y + 0.55 * h) * H) - by)
            crops.append((n, box, img[by : by + bh, bx : bx + bw], (bx, by, bw, bh)))
        for k, (n, box, crop, r) in enumerate(crops):
            base, old = f"{lab['event']:03d}_{n:05d}", reuse.get((lab["event"], n))
            cv2.imwrite(join(cdir, base + ".png"), crop)
            row = {
                "event": lab["event"],
                "frame": n,
                "t": (n - 1) / a.fps,
                "line": lab["line"],
                "destination": lab["destination"],
                "box": box,
                "glyphPx": None,
                "crop": base + ".png",
                "region": r,
                "bench": old["bench"]
                if old and old["region"] == list(r)
                else read_region(crop, [0, 0, 1, 1], det, rec),
            }
            if k >= 2:
                three = [align(crops[k - 2][2], crop), align(crops[k - 1][2], crop), crop]
                cv2.imwrite(
                    join(cdir, base + "_best.png"),
                    max(three, key=lambda im: float(cv2.cvtColor(im, cv2.COLOR_BGR2GRAY).std())),
                )
                cv2.imwrite(join(cdir, base + "_max.png"), np.maximum(np.maximum(three[0], three[1]), three[2]))
                row["best"], row["max"] = base + "_best.png", base + "_max.png"
            rows_out.append(row)
        hits = [
            (mx[0] / (r["box"][3] * H), mx[1])
            for r in rows_out
            if min(r["box"][0], r["box"][1]) >= 0.005
            and max(r["box"][0] + r["box"][2], r["box"][1] + r["box"][3]) <= 0.995
            and (
                hs := [
                    (t["box"][3] * r["region"][3], t["text"])
                    for t in r["bench"]
                    if _names_display(t["text"], lab["line"], lab["destination"])
                ]
            )
            and (mx := max(hs))
        ]
        share = sorted(s for s, _ in hits)[len(hits) // 2] if hits else None
        meta += [{**r, "glyphPx": round(share * r["box"][3] * H, 1) if share is not None else None} for r in rows_out]
        sized.append(
            {
                "event": ev,
                "share": round(share, 4) if share is not None else None,
                "from": len(hits),
                "texts": sorted({t for _, t in hits})[:6],
            }
        )
    _jdump(
        join(a.out, "range.json"),
        {"video": a.video, "fps": a.fps, "frames": meta, "skipped": skipped, "sized": sized},
        ensure_ascii=False,
    )
    print(f"{len(meta)} frames, {len(skipped)} passes left out", file=sys.stderr)


def cmd_render_demo(argv):
    import cv2

    S, name, title = argv[:3]
    colors = {
        "visualCandidate": (60, 200, 60),
        "conflicting": (40, 40, 230),
        "unknown": (160, 160, 160),
        "verifiedService": (200, 200, 0),
    }
    tmp, writer = f"{S}/demo/{name}.avi", None
    for r in _jload(f"{S}/demo/{name}.json"):
        img = cv2.imread(join(f"{S}/holdout/frames", r["image"]))
        (H, W), (x, y, w, h), c = img.shape[:2], r["box"], colors.get(r["state"], (255, 255, 255))
        cv2.rectangle(img, (int(x * W), int(y * H)), (int((x + w) * W), int((y + h) * H)), c, 6)
        ocr_txt = "OCR: " + " | ".join(r["texts"][:8]) if r["texts"] else "OCR: (nothing read on this vehicle)"
        ocr_lines = [(l, (230, 230, 230)) for l in textwrap.wrap(ocr_txt, 120)[:2]] + [
            ("This frame vs board: " + r["match"], (0, 220, 255))
        ]
        for lines, y0, sc in (
            ([(title, (255, 255, 255)), (f"Decision: {r['label']}  [{r['reason']}]", c)], 0, 0.9),
            (ocr_lines, None, 0.75),
        ):
            hh, over = 34 * len(lines) + 14, img.copy()
            yy = H - hh if y0 is None else y0
            cv2.addWeighted(cv2.rectangle(over, (0, yy), (W, yy + hh), (0, 0, 0), -1), 0.65, img, 0.35, 0, img)
            for k, (t, col) in enumerate(lines):
                cv2.putText(img, t, (16, yy + 34 * (k + 1)), cv2.FONT_HERSHEY_SIMPLEX, sc, col, 2, cv2.LINE_AA)
        writer = writer or cv2.VideoWriter(tmp, cv2.VideoWriter_fourcc(*"MJPG"), 2, (W, H))
        writer.write(img)
    writer.release()
    out = f"{S}/demo/{name}.mp4"
    subprocess.run(
        ["ffmpeg", "-y", "-loglevel", "error", "-i", tmp]
        + "-vf scale=1280:-2 -c:v libx264 -pix_fmt yuv420p -crf 24".split()
        + [out],
        check=True,
    )
    os.remove(tmp)
    print(out)


def cmd_quantize_yolox(argv):
    from onnxruntime.quantization import QuantType, quantize_dynamic

    tiny, int8 = (
        "427cc366d34e27ff7a03e2899b5e3671425c262ea2291f88bb942bc1cc70b0f7",
        "133f59eee2aff39d5e0cf7e19438d4c677fb64392ce7141b6afdb085db4cafaf",
    )
    sha = lambda p: hashlib.sha256(open(p, "rb").read()).hexdigest()
    out, src = argv[0], argv[1] if len(argv) > 1 else join(tempfile.mkdtemp(), "yolox_tiny.onnx")
    if not os.path.exists(src):
        urllib.request.urlretrieve(
            "https://github.com/Megvii-BaseDetection/YOLOX/releases/download/0.1.1rc0/yolox_tiny.onnx", src
        )
    if sha(src) != tiny:
        sys.exit(f"{src}: not the release's yolox_tiny.onnx")
    quantize_dynamic(src, out, weight_type=QuantType.QUInt8)
    print(
        out,
        got := sha(out),
        "(as in apps/web/src/yolox.ts)" if got == int8 else f"DIFFERENT from apps/web/src/yolox.ts ({int8})",
    )


COMMANDS = {
    n.replace("_", "-"): globals()["cmd_" + n]
    for n in ("events", "range_detect", "range_crops", "render_demo", "quantize_yolox")
}


def main(argv=None):
    argv = sys.argv[1:] if argv is None else argv
    (COMMANDS[argv[0]](argv[1:]) if argv and argv[0] in COMMANDS else cmd_ocr(argv))


if __name__ == "__main__":
    main()
