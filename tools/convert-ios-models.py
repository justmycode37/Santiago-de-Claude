#!/usr/bin/env python3
# /// script
# requires-python = ">=3.11"
# dependencies = ["astc-encoder-py==0.1.12", "pillow==13.0.0"]
# ///
"""Turns the iPhone app's vehicles (.svm) into files a browser reads: data/vehicles3d/ (docs/models-3d.md).

  uv run tools/convert-ios-models.py [--ref origin/native-ios-dev] [--out data] [--only sbb-rabe501]

The models are read from git at --ref, or from the folder --from (one that holds Vehicles/). The same input gives the same bytes. Of the shapes nothing changes: they are only
packed anew, deflate for LZMA, each level for itself. The painted pages are unpacked from ASTC and packed as WebP without loss."""

import argparse, hashlib, io, json, lzma, struct, subprocess, sys, tarfile, zlib
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import astc_encoder as astc
from PIL import Image

ROOT = Path(__file__).resolve().parent.parent
RESOURCES = (
    'apps/ios/Santiago/Resources',
    'ios/Santiago/Resources',
)  # (the second: where they were before the new folder layout, for an older --ref)
PAGE = 1024
VEHICLE = b'SWV1'
# What a car's head keeps; its doors, cabs and colour are in vehicles.json.
CAR = ('name', 'length', 'width', 'height', 'floor', 'lean', 'page', 'join', 'faces', 'turns')


def digest(data):
    return hashlib.sha256(data).hexdigest()[:16]


def compact(value):
    return json.dumps(value, ensure_ascii=False, separators=(',', ':')).encode()


def deflate(raw):
    z = zlib.compressobj(9, zlib.DEFLATED, -15)
    return z.compress(raw) + z.flush()


def container(magic, head, streams):
    """Magic, length of the head (u32), the head (JSON, filled up to 4 bytes), then the streams its levels name (`at`, `packed`)."""
    text = compact(head)
    text += b' ' * (-len(text) % 4)
    return magic + struct.pack('<I', len(text)) + text + b''.join(streams)


class Streams(list):
    def add(self, raw):
        packed = deflate(raw)
        place = {'at': sum(map(len, self)), 'packed': len(packed)}
        self.append(packed)
        return place


def bounds(raw, corners):
    """Millimetres: the lowest and the highest x, y, z of a level as it lies in the file, in columns of differences."""
    low, high = [], []
    for axis in range(3):
        a, b = (
            raw[2 * axis * corners : (2 * axis + 1) * corners],
            raw[(2 * axis + 1) * corners : (2 * axis + 2) * corners],
        )
        value, values = 0, []
        for lo, hi in zip(a, b):
            value = (value + lo + (hi << 8)) & 0xFFFF
            values.append(value - (value >> 15 << 16))
        low.append(min(values))
        high.append(max(values))
    return low, high


def webp(blocks):
    """One page. Its alpha said how much is glass, 0 for nearly all of it; browsers may multiply colours by alpha as they unpack a picture, which would leave those black.
    So the file has 255 for paint and 127 for glass."""
    image = astc.ASTCImage(astc.ASTCType.U8, PAGE, PAGE, 1)
    astc.ASTCContext(astc.ASTCConfig(astc.ASTCProfile.LDR, 6, 6), 1).decompress(
        blocks, image, astc.ASTCSwizzle.from_str('RGBA')
    )
    page = Image.frombytes('RGBA', (PAGE, PAGE), bytes(image.data))
    page.putalpha(page.getchannel('A').point([255 - (glass + 1) // 2 for glass in range(256)]))
    out = io.BytesIO()
    page.save(out, 'WEBP', lossless=True, quality=100, method=5, exact=True)
    if Image.open(io.BytesIO(out.getvalue())).convert('RGBA').tobytes() != page.tobytes():
        raise SystemExit('a page changed as it was packed')
    return out.getvalue()


def vehicle(data):
    """-> (the shapes' file, the pages)"""
    if data[:4] != b'SVM2':
        raise SystemExit('not a vehicle')
    length = struct.unpack_from('<I', data, 4)[0]
    head, body = json.loads(data[8 : 8 + length]), data[8 + length :]
    part = lambda place: body[place[0] : place[0] + place[1]]
    shapes, at = zlib.decompress(part(head['shapes']), -15), 0
    streams, cars = Streams(), []
    for car in head['cars']:
        levels, boxes = [], []
        for level in car['lods']:
            size = level['corners'] * 16 + level['numbers'] * 2
            raw = shapes[at : at + size]
            at += size
            boxes.append(bounds(raw, level['corners']))
            levels.append({'corners': level['corners'], 'numbers': level['numbers'], **streams.add(raw)})
        low, high = ([pick(v) for v in zip(*(box[i] for box in boxes))] for i, pick in enumerate((min, max)))
        cars.append({**{k: car[k] for k in CAR if car.get(k) is not None}, 'low': low, 'high': high, 'levels': levels})
    if at != len(shapes):
        raise SystemExit(f'{head["id"]}: shapes left over')
    pages = [webp(lzma.decompress(part(page['data']))[: page['levels'][0]]) for page in head['pages']]
    return container(VEHICLE, {'id': head['id'], 'cars': cars}, streams), pages


def source(args):
    """name -> bytes, of Vehicles/."""
    if args.folder:
        return {str(p.relative_to(args.folder)): p.read_bytes() for p in sorted((args.folder / 'Vehicles').iterdir())}
    for k, folder in enumerate(RESOURCES):
        made = subprocess.run(
            ['git', '-C', str(ROOT), 'archive', f'{args.ref}:{folder}', 'Vehicles'],
            capture_output=True,
            check=k == len(RESOURCES) - 1,
        )
        if made.returncode == 0:
            break
    tar = made.stdout
    with tarfile.open(fileobj=io.BytesIO(tar)) as files:
        return {m.name: files.extractfile(m).read() for m in files if m.isfile()}


def main():
    cli = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    cli.add_argument('--ref', default='origin/native-ios-dev')
    cli.add_argument('--from', dest='folder', type=Path)
    cli.add_argument('--out', type=Path, default=ROOT / 'data')
    cli.add_argument('--only', help='models with this in their name, without the lists: to try something out')
    cli.add_argument('--jobs', type=int, default=4)
    args = cli.parse_args()
    files, written = source(args), {}
    chosen = lambda folder, end: [
        n for n in sorted(files) if n.startswith(folder) and n.endswith(end) and (not args.only or args.only in n)
    ]

    names = chosen('Vehicles/', '.svm')
    models = {}
    with ThreadPoolExecutor(args.jobs) as pool:
        made = list(pool.map(lambda n: vehicle(files[n]), names))
    for name, (shapes, pages) in zip(names, made):
        name = Path(name).stem
        written[f'vehicles3d/{name}.bin'] = shapes
        for i, page in enumerate(pages):
            written[f'vehicles3d/{name}-{i}.webp'] = page
        models[name] = {
            'bytes': len(shapes),
            'hash': digest(shapes),
            'pages': [{'bytes': len(p), 'hash': digest(p)} for p in pages],
        }

    if not args.only:
        for name in ('vehicles.json', 'fleet.json'):
            written[f'vehicles3d/{name}'] = files[f'Vehicles/{name}']
        written['vehicles3d/index.json'] = compact(
            {
                'version': 1,
                'models': models,
                'lists': {n: digest(files[f'Vehicles/{n}']) for n in ('vehicles.json', 'fleet.json')},
            }
        )
    folder = args.out / 'vehicles3d'
    folder.mkdir(parents=True, exist_ok=True)
    # (a model that is gone in the app goes here, too)
    if not args.only:
        for old in folder.iterdir():
            if f'vehicles3d/{old.name}' not in written and old.suffix in ('.bin', '.webp', '.json'):
                old.unlink()
    for name, data in written.items():
        (args.out / name).write_bytes(data)
    total = lambda end: sum(len(d) for n, d in written.items() if n.endswith(end))
    print(
        f'{len(models)} vehicles: shapes {total(".bin"):,}, pages {total(".webp"):,}; lists {total(".json"):,}; all {total(""):,} bytes'
    )


if __name__ == '__main__':
    main()
