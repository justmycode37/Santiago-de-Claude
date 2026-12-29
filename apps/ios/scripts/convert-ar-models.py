#!/usr/bin/env python3
"""Makes the AR camera's Core ML models (Santiago/Resources/Models/) from the ones the web app uses, and checks them.

  uv venv -p 3.12 /tmp/ar-models && uv pip install -p /tmp/ar-models/bin/python torch==2.7.0 torchvision==0.22.0 coremltools==9.0 \
      onnx==1.24.0 onnx2torch==1.5.15 onnxruntime==1.32.0 numpy==2.5.5 pillow==13.0.0 transformers==4.57.6 huggingface-hub==0.36.2 \
      scikit-learn==1.10.0
  /tmp/ar-models/bin/python apps/ios/scripts/convert-ar-models.py WORK [--check PHOTOS]

WORK: a folder outside the repository for the downloads. PHOTOS: a folder of street photos (.jpg) to compare with the ONNX originals on.
What was measured: apps/ios/docs/ar.md.

VehicleDetector.mlpackage   Megvii's YOLOX-tiny (COCO, Apache-2.0), weights in 8-bit palettes. In: a 416 x 416 picture (BGR 0-255, the
                            photo at the top left, the rest grey 114). Out: 3549 x 8 numbers: box centre and size in the picture's
                            pixels, objectness, and how much it is a bus, a train, any other class.
StopPhotos.mlpackage        Meta's DINOv2 ViT-S/14 (Apache-2.0), weights in 6-bit palettes. In: the middle square of a photo at
                            224 x 224 (RGB). Out: the 128 numbers data/stop-images/ keeps of each photo (the class token and the mean
                            patch, then the PCA of data/stop-images/index.js).
"""

import argparse, base64, glob, hashlib, json, pathlib, shutil, sys, urllib.request
import numpy as np, torch, onnxruntime as ort, coremltools as ct
import coremltools.optimize.coreml as cto
from PIL import Image

ROOT = pathlib.Path(__file__).resolve().parents[3]
OUT = ROOT / 'apps/ios/Santiago/Resources/Models'
YOLOX = (
    'https://github.com/Megvii-BaseDetection/YOLOX/releases/download/0.1.1rc0/yolox_tiny.onnx',
    '427cc366d34e27ff7a03e2899b5e3671425c262ea2291f88bb942bc1cc70b0f7',
)
DINO = (
    'https://huggingface.co/onnx-community/dinov2-small/resolve/8b1f705a3a7f6f062f6bdd21986c1583d3ef105d/onnx/model.onnx',
    'f22797eabf810a75e41de68d378541ebea372122b25c4ce3ef25ff618250c20a',
)
# (the ONNX file above is an export of these weights; it is what the conversion is checked against)
DINO_WEIGHTS = (
    'facebook/dinov2-small',
    'ed25f3a31f01632728cabb09d1542f84ab7b0056',
    'ae1e99fcefd534ed978cdeb8326f08030c96e28b7a81ffcbc98a857c84d14be1',
)
SIDE = 416


def dino_weights():
    from huggingface_hub import hf_hub_download

    repo, revision, want = DINO_WEIGHTS
    got = hashlib.sha256(
        pathlib.Path(hf_hub_download(repo, 'model.safetensors', revision=revision)).read_bytes()
    ).hexdigest()
    if got != want:
        sys.exit(f'{repo} {revision}: SHA-256 {got}, expected {want}')
    return repo, revision


def fetch(spec, work):
    url, want = spec
    f = work / (want[:12] + '.onnx')
    if not f.exists():
        f.write_bytes(urllib.request.urlopen(url, timeout=60).read())
    got = hashlib.sha256(f.read_bytes()).hexdigest()
    if got != want:
        sys.exit(f'{url}: SHA-256 {got}, expected {want}')
    return str(f)


def index():
    t = (ROOT / 'data/stop-images/index.js').read_text()
    return json.loads(t[t.index('=') + 1 :].rstrip().rstrip(';'))


def grid():
    g, st = [], []
    for k in (8, 16, 32):
        n = SIDE // k
        y, x = np.mgrid[:n, :n]
        g.append(np.stack((x, y), -1).reshape(-1, 2))
        st.append(np.full((n * n, 1), k))
    return np.concatenate(g).astype(np.float32), np.concatenate(st).astype(np.float32)


class Vehicles(torch.nn.Module):
    def __init__(self, path):
        super().__init__()
        from onnx2torch import convert

        self.net = convert(path).eval()
        g, st = grid()
        self.register_buffer('grid', torch.tensor(g)[None])
        self.register_buffer('stride', torch.tensor(st)[None])

    def forward(self, image):
        o = self.net(image)
        c = o[..., 5:]
        others = torch.cat((c[..., :5], c[..., 7:]), -1).amax(-1, keepdim=True)
        return torch.cat(
            (
                (o[..., :2] + self.grid) * self.stride,
                torch.exp(o[..., 2:4]) * self.stride,
                o[..., 4:5],
                c[..., 5:7],
                others,
            ),
            -1,
        )


class Photos(torch.nn.Module):
    def __init__(self, idx):
        super().__init__()
        from transformers import Dinov2Model

        p, k = idx['pca'], idx['pca']['k']
        read = lambda n, ty: np.frombuffer(base64.b64decode(p[n]), ty)
        repo, revision = dino_weights()
        self.net = Dinov2Model.from_pretrained(repo, revision=revision, attn_implementation='eager').eval()
        for n, v in (
            ('mu', np.array(idx['model']['mean']).reshape(1, 3, 1, 1) * 255),
            ('sd', np.array(idx['model']['std']).reshape(1, 3, 1, 1) * 255),
            ('mean', read('mean', np.float32)),
            ('w', read('w', np.int8).reshape(768, k) * read('scale', np.float32)[None]),
        ):
            self.register_buffer(n, torch.tensor(np.array(v), dtype=torch.float32))
        with torch.no_grad():  # the position table at 224 px, as constants
            pos = self.net.embeddings.interpolate_pos_encoding(torch.zeros(1, 257, 384), 224, 224).clone()
        self.net.embeddings.interpolate_pos_encoding = lambda *_: pos

    def hidden(self, image):
        return self.net(pixel_values=(image - self.mu) / self.sd).last_hidden_state

    def forward(self, image):
        h = self.hidden(image)
        unit = lambda v: v / torch.sqrt((v * v).sum(-1, keepdim=True) + 1e-6)
        v = torch.cat((unit(h[:, 0]), unit(h[:, 1:].mean(1))), -1) * 2**-0.5
        return unit((v - self.mean) @ self.w)


def package(net, side, layout, out, dtype, bits, meta):
    with torch.no_grad():
        traced = torch.jit.trace(net.eval(), torch.rand(1, 3, side, side) * 255)
    ml = ct.convert(
        traced,
        inputs=[ct.ImageType(name='image', shape=(1, 3, side, side), color_layout=layout, scale=1.0)],
        outputs=[ct.TensorType(name=out, dtype=dtype)],
        minimum_deployment_target=ct.target.iOS18,
    )
    ml = cto.palettize_weights(
        ml, cto.OptimizationConfig(global_config=cto.OpPalettizerConfig(mode='kmeans', nbits=bits))
    )
    ml.author, ml.license, ml.short_description = meta
    return ml


def letterbox(f):
    im = Image.open(f).convert('RGB')
    r = SIDE / max(im.size)
    c = Image.new('RGB', (SIDE, SIDE), (114,) * 3)
    c.paste(im.resize((round(im.width * r), round(im.height * r)), Image.BILINEAR), (0, 0))
    return c


def middle(f):
    im = Image.open(f).convert('RGB')
    s = min(im.size)
    x, y = (im.width - s) // 2, (im.height - s) // 2
    return im.crop((x, y, x + s, y + s)).resize((224, 224), Image.BILINEAR)


def overlap(a, b):
    w, h = min(a[2], b[2]) - max(a[0], b[0]), min(a[3], b[3]) - max(a[1], b[1])
    i = max(w, 0) * max(h, 0)
    return i / ((a[2] - a[0]) * (a[3] - a[1]) + (b[2] - b[0]) * (b[3] - b[1]) - i)


def boxes(xy, wh, obj, vehicle, best):  # as yoloxDecode of apps/web/src/ppocr.ts
    s = obj * vehicle
    ok = np.flatnonzero((obj >= 0.3) & (s >= 0.3) & best)
    b, kept = np.concatenate((xy - wh / 2, xy + wh / 2), 1), []
    for i in ok[np.argsort(-s[ok])]:
        if all(overlap(b[i], b[j]) < 0.45 for j in kept):
            kept.append(i)
    return [(b[i], s[i]) for i in kept[:6]]


def check(photos, yolox, dino, detector, descriptor, idx):
    files = sorted(glob.glob(f'{photos}/**/*.jpg', recursive=True))
    g, st = grid()
    a, b = ort.InferenceSession(yolox), ort.InferenceSession(dino)
    found = same = extra = 0
    ious, cos, net = [], [], Photos(idx).eval()
    mu, sd = np.array(idx['model']['mean'], np.float32), np.array(idx['model']['std'], np.float32)
    for f in files:
        im = letterbox(f)
        o = a.run(None, {'images': np.asarray(im)[..., ::-1].transpose(2, 0, 1)[None].astype(np.float32)})[0][0]
        c = o[:, 5:]
        ref = boxes(
            (o[:, :2] + g) * st, np.exp(o[:, 2:4]) * st, o[:, 4], c[:, 5:7].max(1), np.isin(c.argmax(1), (5, 6))
        )
        m = detector.predict({'image': im})['boxes'][0]
        got = boxes(m[:, :2], m[:, 2:4], m[:, 4], m[:, 5:7].max(1), m[:, 5:7].max(1) >= m[:, 7])
        found += len(ref)
        pairs = [max((overlap(r[0], x[0]) for x in got), default=0) for r in ref]
        same += sum(v > 0.7 for v in pairs)
        ious += [v for v in pairs if v > 0.7]
        extra += sum(all(overlap(r[0], x[0]) <= 0.7 for r in ref) for x in got)
        sq = middle(f)
        h = b.run(None, {'pixel_values': ((np.asarray(sq, np.float32) / 255 - mu) / sd).transpose(2, 0, 1)[None]})[0]
        unit = lambda v: v / np.linalg.norm(v)
        v = np.concatenate((unit(h[0, 0]), unit(h[0, 1:].mean(0)))) / 2**0.5
        want = unit((v - net.mean.numpy()) @ net.w.numpy())
        cos.append(float(want @ descriptor.predict({'image': sq})['descriptor'][0]))
    print(
        f'{len(files)} photos. Vehicles: the original finds {found}, the package {same} of them (overlap {np.mean(ious or [0]):.3f}) and {extra} more.'
    )
    print(f'Photo numbers: cosine to the original {np.mean(cos):.4f}, least {np.min(cos):.4f}')


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('work', type=pathlib.Path)
    ap.add_argument('--check')
    args = ap.parse_args()
    args.work.mkdir(parents=True, exist_ok=True)
    idx, yolox, dino = index(), fetch(YOLOX, args.work), fetch(DINO, args.work)
    detector = package(
        Vehicles(yolox),
        SIDE,
        ct.colorlayout.BGR,
        'boxes',
        np.float16,
        8,
        (
            'Megvii',
            'Apache License 2.0',
            'YOLOX-tiny (COCO), release 0.1.1rc0: buses, trams and trains in a picture. Weights in 8-bit palettes.',
        ),
    )
    descriptor = package(
        Photos(idx),
        224,
        ct.colorlayout.RGB,
        'descriptor',
        np.float32,
        6,
        (
            'Meta AI',
            'Apache License 2.0',
            'DINOv2 ViT-S/14 with the PCA of data/stop-images/index.js: 128 numbers of a photo. Weights in 6-bit palettes.',
        ),
    )
    OUT.mkdir(parents=True, exist_ok=True)
    for ml, name in ((detector, 'VehicleDetector'), (descriptor, 'StopPhotos')):
        shutil.rmtree(OUT / f'{name}.mlpackage', ignore_errors=True)
        ml.save(str(OUT / f'{name}.mlpackage'))
    if args.check:
        check(args.check, yolox, dino, detector, descriptor, idx)


main()
