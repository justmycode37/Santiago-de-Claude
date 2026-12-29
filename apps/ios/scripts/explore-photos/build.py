"""Makes photos.json, bundled/ and sheets/ out of choice.json, the photos somebody has looked at and chosen. Nothing is chosen here.
choice.json: { "activities": { kind: [Choice…] }, "places": { "<file>/<id>": Choice or { "winter": Choice, "summer": Choice } } }
Choice: { "commons": title without "File:", "at": [x, y] the subject in the whole photo (0…1), "crop": [left, top, width] of the 4:5 part (0…1 of the
photo's width and height; left out: worked out from "at"), "line", "lineSource", "season", "bundled" }
Usage (macOS, Python 3 with Pillow): python3 apps/ios/scripts/explore-photos/build.py, look at sheets/, then take.py brings them into the app"""

import hashlib, json, re, subprocess, sys
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont, ImageOps
import commons as c

ROOT = c.ROOT
HERE = Path(__file__).resolve().parent
W, H, MOST = 1200, 1500, 168_000
CC = {
    'CC0': 'https://creativecommons.org/publicdomain/zero/1.0/',
    'Public domain': 'https://creativecommons.org/publicdomain/mark/1.0/',
}


def crop(w, h, ch):
    """The 4:5 part in pixels; the subject lies in its upper half, at 40 %, where the photo allows."""
    x, y = ch['at']
    if 'crop' in ch:
        l, t, cw = ch['crop']
        cw *= w
        l *= w
        t *= h
    else:
        cw = min(w, h * W / H)
        l = min(max(0, x * w - cw / 2), w - cw)
        t = min(max(0, y * h - 0.4 * cw * H / W), h - cw * H / W)
    return [round(v) for v in (l, t, l + cw, min(h, t + cw * H / W))]


def slug(key):
    return ''.join(ch if ch.isalnum() else '-' for ch in key.lower())


def made(title, box, step, w, bundled):
    """A small picture of the 4:5 part and, if it is to be bundled, the file (at most MOST bytes), kept in cache/crops until title, part or size change."""
    d = c.CACHE / 'crops'
    d.mkdir(exist_ok=True)
    n = hashlib.sha1(f'{title}|{box}|{step}|{W}|{MOST}'.encode()).hexdigest()[:16]
    png, heic, small = d / f'{n}.png', d / f'{n}.heic', d / f'{n}-small.jpg'
    if small.exists() and (heic.exists() or not bundled):
        return small, heic
    p = ImageOps.exif_transpose(Image.open(c.image(title, step))).convert('RGB')
    k = p.width / w
    p = p.crop([round(v * k) for v in box])
    if bundled and not heic.exists():
        p.resize((W, H), Image.LANCZOS).save(png, compress_level=1)
        low, high = 5, 62
        while low < high:  # the best quality that is small enough
            q = (low + high + 1) // 2
            part = d / f'{n}-part.heic'
            subprocess.run(
                ['sips', '-s', 'format', 'heic', '-s', 'formatOptions', str(q), str(png), '--out', str(part)],
                check=True,
                capture_output=True,
            )
            if part.stat().st_size <= MOST:
                low = q
                part.rename(heic)
            else:
                high = q - 1
        png.unlink()
    p.resize((380, 475), Image.LANCZOS).save(small, quality=92)
    return small, heic


def author(i):
    """The name as it is to be shown: without addresses, notes and the account name Commons adds to Unsplash's authors."""
    a = re.split(
        r'\s*\(?\s*https?://|\s+NOTE:|\s+This (?:photo|file) was|\s*\( ?User:|\s+-\s+see my',
        i['author'] or i['attribution'],
    )[0].strip(' ,;(')
    p = a.split()
    return ' '.join(p[:-1]) if '(Unsplash' in i['title'] and len(p) > 1 and p[-1] == p[-1].lower() else a


def one(key, ch, meta):
    i = meta[ch['commons']]
    if not c.allowed(i['licence']):
        raise SystemExit(f"{key}: licence {i['licence']}")
    box = crop(i['w'], i['h'], ch)
    wide = box[2] - box[0]
    if wide < W:
        raise SystemExit(f'{key}: only {wide} px wide after cropping')
    need = i['w'] * W / wide
    step = next((s for s in (1280, 1920, 3840) if s >= need and s < i['w']), None)
    if not ch.get('bundled'):
        step = (
            1920 if (c.CACHE / 'img' / c.image_name(ch['commons'], 1920)).exists() else 960
        )  # (only looked at here: the app loads it itself)
    tmp, heic = made(ch['commons'], tuple(box), step, i['w'], ch.get('bundled'))
    q = Image.open(tmp)
    x, y = ch['at']
    near = [
        round(min(1, max(0, (x * i['w'] - box[0]) / wide)), 3),
        round(min(1, max(0, (y * i['h'] - box[1]) / (box[3] - box[1]))), 3),
    ]
    name = slug(key)
    out = dict(
        file=None,
        commons='File:' + ch['commons'],
        source=i['page'],
        author=author(i),
        licence=i['licence'],
        licenceURL=(i['licenceURL'] or CC.get(i['licence']) or '').replace('http://', 'https://'),
        focus=ch['at'],
        tone='#%02x%02x%02x' % q.resize((1, 1), Image.BOX).getpixel((0, 0)),
        line=ch.get('line'),
        lineSource=ch.get('lineSource'),
        season=ch.get('season'),
        bundled=bool(ch.get('bundled')),
        cropped=False,
        size=[i['w'], i['h']],
    )
    if out['bundled']:
        same = (ch['commons'], tuple(box))
        shared = one.done.get(same)
        one.done[same] = name = shared or name
        if not shared:
            (ROOT / 'bundled' / f'{name}.heic').write_bytes(heic.read_bytes())
        # The bundled file is the 4:5 part: its focus is told in the part; "part" says where it lies in the whole photo.
        out |= dict(
            file=f'bundled/{name}.heic',
            focus=near,
            cropped=True,
            part=[
                round(box[0] / i['w'], 4),
                round(box[1] / i['h'], 4),
                round(wide / i['w'], 4),
                round((box[3] - box[1]) / i['h'], 4),
            ],
        )
    return out, tmp


for d in ('bundled', 'sheets'):
    (ROOT / d).mkdir(parents=True, exist_ok=True)
one.done = {}


def sheet(path, all, cols=4, w=380):
    """Each photo as the app will show it: 4:5 with words on its lower part, the wide 16:9 below it."""
    f = lambda n, b=0: ImageFont.truetype('/System/Library/Fonts/Helvetica.ttc', n, index=b)
    h = w * 5 // 4
    wide = w * 9 // 16
    full = h + wide + 74
    s = Image.new('RGB', (cols * (w + 16) + 16, -(-len(all) // cols) * full + 16), 'white')
    d = ImageDraw.Draw(s)
    for n, (name, o, png) in enumerate(all):
        x, y = 16 + n % cols * (w + 16), 16 + n // cols * full
        p = Image.open(png).convert('RGB')
        shade = Image.new('L', (1, h))
        [shade.putpixel((0, k), int(max(0, (k / h - 0.5) / 0.5) * 170)) for k in range(h)]
        fx, fy = o['focus'] if o['bundled'] else (0.5, 0.4)
        top = int(min(max(0, fy * h - wide / 2), h - wide))
        s.paste(p.crop((0, top, w, top + wide)), (x, y + h + 6))
        p.paste(Image.new('RGB', p.size, 'black'), (0, 0), shade.resize(p.size))
        s.paste(p, (x, y))
        d.text((x + 16, y + h - 84), name.split('/')[-1][:26], 'white', f(26, 1))
        line = (o['line'] or {}).get('en', '')
        d.text((x + 16, y + h - 48), line[:44], 'white', f(16))
        d.text((x + 16, y + h - 28), line[44:], 'white', f(16))
        d.text((x, y + h + wide + 10), f"{name[:52]}", 'black', f(13))
        d.text((x, y + h + wide + 26), o['commons'][5:58], 'black', f(13))
        d.text((x, y + h + wide + 42), f"{o['author'][:36]}, {o['licence']}", 'black', f(13))
    s.save(path, quality=88)


def main():
    ch = json.loads((HERE / 'choice.json').read_text())
    flat = [(f'{k}-{n + 1}', x, ('activities', k)) for k, l in ch['activities'].items() for n, x in enumerate(l)]
    for k, x in ch['places'].items():
        if 'commons' in x:
            flat.append((k, x, ('places', k)))
        else:
            flat += [(f'{k}-{s}', dict(y, season=s), ('places', k, s)) for s, y in x.items()]
    lines = json.loads((HERE / 'lines.json').read_text())  # name, line and its source of each place
    for k, x, where in flat:
        if where[0] == 'places':
            for f, v in lines.get(where[1], {}).items():
                x.setdefault(f, v)
    meta = c.files(list(dict.fromkeys(x['commons'] for _, x, _ in flat)))
    out = {'activities': {}, 'places': {}}
    shown = {'activities': [], 'places': []}
    for key, x, where in flat:
        if x['commons'] not in meta:
            raise SystemExit(f"{key}: Commons does not know {x['commons']}")
        for l, t in (x.get('line') or {}).items():
            if len(t) > 60:
                raise SystemExit(f'{key}: {l} has {len(t)} letters')
        o, png = one(key, x, meta)
        shown[where[0]].append(
            ((x['name'] + (' ' + where[2] if len(where) == 3 else '')) if 'name' in x else key, o, png)
        )
        if where[0] == 'activities':
            out['activities'].setdefault(where[1], []).append(o)
        elif len(where) == 3:
            out['places'].setdefault(where[1], {})[where[2]] = o
        else:
            out['places'][where[1]] = o
    (ROOT / 'photos.json').write_text(json.dumps(out, ensure_ascii=False, indent=1))
    for k, l in shown.items():
        for n in range(0, len(l), 12):
            sheet(ROOT / 'sheets' / f'{k}-{n // 12 + 1}.jpg', l[n : n + 12])
    for f in (ROOT / 'bundled').glob('*.heic'):  # made here before, no longer chosen
        if f.name not in {n + '.heic' for n in one.done.values()}:
            f.unlink()
    size = sum(f.stat().st_size for f in (ROOT / 'bundled').glob('*.heic'))
    print(len(flat), 'photos,', len(list((ROOT / 'bundled').glob('*.heic'))), 'bundled,', round(size / 1e6, 1), 'MB')


main()
