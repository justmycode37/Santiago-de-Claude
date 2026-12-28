"""Takes the photos build.py has made into the app, without what only the choice needs: python3 -I take.py [<folder with photos.json and bundled/>]"""

import json, os, shutil, sys
from pathlib import Path

src = Path(
    sys.argv[1]
    if len(sys.argv) > 1
    else os.environ.get('EXPLORE_PHOTOS') or Path.home() / 'Library/Caches/santiago-explore-photos'
)
to = Path(__file__).resolve().parents[2] / 'Santiago/Resources/Data/Explore'
KEEP = ('file', 'commons', 'source', 'author', 'licence', 'licenceURL', 'focus', 'tone', 'line', 'season', 'bundled')
used = set()


def one(p):
    if p.get('bundled'):
        name = Path(p['file']).name
        assert name.endswith('.heic') and (src / 'bundled' / name).is_file(), name
        used.add(name)
        p['file'] = name
    else:
        p['file'] = p['commons'].split(':', 1)[1].replace(' ', '_').replace('/', '_')  # its name on the device
    out = {k: p[k] for k in KEEP if p.get(k) is not None}
    if not p.get('bundled'):
        out['size'] = p['size']  # (of a bundled one, "size" is the whole photo's)
    return out


def some(v):
    return one(v) if 'commons' in v else {k: one(x) for k, x in v.items()}


d = json.loads((src / 'photos.json').read_text())
out = {
    'activities': {k: [one(x) for x in l] for k, l in d['activities'].items()},
    'places': {k: some(v) for k, v in d['places'].items()},
}
for f in to.glob('*.heic'):
    if f.name not in used:
        f.unlink()
for n in sorted(used):
    shutil.copyfile(src / 'bundled' / n, to / n)
(to / 'photos.json').write_text(json.dumps(out, ensure_ascii=False, indent=1) + '\n')
print(len(used), 'photos in the app,', round(sum((to / n).stat().st_size for n in used) / 1e6, 1), 'MB')
