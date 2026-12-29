"""Every photo of a named place as the cover of Explore crops it (402 x 686 pt on an iPhone 17 Pro), the words' area shaded and the soft end in white;
under it the whole photo with that part framed. To see before anybody else does: a face, a tower or a train that is cut off, or that lies under the words.
A photo wider than the cover fills its height, so "at" moves it only sideways; higher up comes only what is cut lower ("crop", in the app).
After take.py: python3 -I cover.py <cache/img of the photos' folder> <out prefix> [number or key …]"""

import sys, json, hashlib, subprocess, tempfile, os
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont, ImageOps

heics = Path(__file__).resolve().parents[2] / 'Santiago/Resources/Data/Explore'
js, img, out, only = heics / 'photos.json', Path(sys.argv[1]), sys.argv[2], sys.argv[3:]
W, H = 402, 686
K = 0.62
w, h = round(W * K), round(H * K)
WORDS = (352 / H, 546 / H)
SOFT = 570 / H
names = {}
for f in ('explore-trips', 'explore-sights', 'explore-hikes', 'explore-ski', 'explore-mtb'):
    for r in json.loads((heics / f'{f}.json').read_text()):
        texts = [x for x in r if isinstance(x, str)]
        names[str(r[0])] = (
            r[2] if f in ('explore-trips', 'explore-sights') else (texts[1] if len(texts) > 1 else texts[0])
        )


def load(x):
    if x.get('bundled'):
        t = Path(tempfile.gettempdir()) / f"cover-{x['file']}-{(heics / x['file']).stat().st_mtime_ns}.jpg"
        if not t.exists():
            subprocess.run(
                ['sips', '-s', 'format', 'jpeg', str(heics / x['file']), '--out', str(t)],
                check=True,
                capture_output=True,
            )
        return Image.open(t).convert('RGB')
    n = hashlib.sha1(x['commons'][5:].encode()).hexdigest()[:16]
    for s in (1920, 1280, 960, 3840, 500, 330, 250):
        f = img / f'{n}-{s}.jpg'
        if f.exists():
            return ImageOps.exif_transpose(Image.open(f)).convert('RGB')


def cell(key, x, n):
    p = load(x)
    c = Image.new('RGB', (w + 14, h + 200), 'white')
    d = ImageDraw.Draw(c)
    f = lambda s: ImageFont.truetype('/System/Library/Fonts/Helvetica.ttc', s)
    if p is None:
        d.text((4, 40), f'{n} {key}\nno copy here', 'red', f(15))
        return c
    s = max(w / p.width, h / p.height)
    pw, ph = p.width * s, p.height * s
    fx, fy = x['focus']
    ox = min(0, max(w - pw, w * 0.5 - pw * fx))
    oy = min(0, max(h - ph, h * 0.5 - ph * fy))
    box = (-ox / s, -oy / s, (w - ox) / s, (h - oy) / s)
    q = p.resize((w, h), Image.LANCZOS, box=box)
    shade = Image.new('RGBA', (w, h), (0, 0, 0, 0))
    sd = ImageDraw.Draw(shade)
    sd.rectangle((0, h * WORDS[0], w, h * WORDS[1]), fill=(0, 0, 0, 95))
    sd.rectangle((0, h * SOFT, w, h), fill=(255, 255, 255, 190))
    q = Image.alpha_composite(q.convert('RGBA'), shade).convert('RGB')
    c.paste(q, (0, 22))
    k = min(w / p.width, 150 / p.height)
    t = p.resize((round(p.width * k), round(p.height * k)))
    td = ImageDraw.Draw(t)
    td.rectangle([v * k for v in box], outline='red', width=2)
    c.paste(t, (0, h + 26))
    name = names.get(key.split('/', 1)[1].split('@')[0]) or names.get(key.split('/')[-1].split('@')[0]) or key
    d.text((0, 3), f'{n}  {name}'[:32], 'black', f(15))
    return c


P = json.loads(js.read_text())['places']
flat = []
for key, v in P.items():
    if 'commons' in v:
        flat.append((key, v))
    else:
        flat += [(f'{key}@{s}', y) for s, y in v.items()]
all = [(n + 1, k, v) for n, (k, v) in enumerate(flat)]
if only:
    all = [a for a in all if any(o == str(a[0]) or o == a[1] for o in only)]
cols, rows = 8, 3
for i in range(0, len(all), cols * rows):
    part = all[i : i + cols * rows]
    r = -(-len(part) // cols)
    s = Image.new('RGB', (cols * (w + 14), r * (h + 200)), 'white')
    for j, (n, k, v) in enumerate(part):
        s.paste(cell(k, v, n), (j % cols * (w + 14), j // cols * (h + 200)))
    s.save(f'{out}-{i // (cols * rows) + 1}.jpg', quality=85)
(Path(out + '-keys.txt')).write_text(
    '\n'.join(f"{n}\t{k}\t{v['focus']}\t{v.get('size')}\t{v['bundled']}\t{v['file']}" for n, k, v in all)
)
print(len(all))
