"""Scan's reference-photo thumbnails, published with the site (stop-images/thumbs/<hash>.webp).

Scan shows the closest reference photo of a recognised stop as a small picture (56 × 42 CSS px, src/stopvision.ts).
Commons photos come from upload.wikimedia.org's thumbnails, as for the rest of the app. Every other photo (Panoramax
instances) would be loaded at runtime from the host that keeps it: instead the build makes a small copy of it once
(112 × 84 px WebP, ~2 kB), names it by its content and stores it beside the tiles. The tile's ref
then reads "t:<hash>:<the photo's own ref>", so the photo's page link and credit stay those of the original.

Only photos whose licence lets anyone share a copy with credit (LICENCE_OK) are copied; the others keep their ref and
are loaded from their host as before (count printed). Used by tools/build_stop_images.py (each run, before it writes
the tiles) and on its own:  python3 tools/build_stop_images.py --thumbs
"""
import hashlib
import io
import os
import re
import time
import urllib.error
import urllib.parse
import urllib.request

# How the copies are made: the picture as Scan shows it (56 × 42 CSS px, object-fit: cover), at twice that, so the
# middle of the photo cut to 4:3 at W × H px; WebP at QUALITY: ~2 kB on average (80 photos: 1.96 kB, at most 3.6 kB;
# PSNR 33.7 dB against the uncompressed cut)
W, H, QUALITY = 112, 84, 80
HASH_LEN = 16
DIR = 'thumbs'
# Licences that allow sharing a copy with credit (the credit and licence stay on the ref and are shown with it)
LICENCE_OK = re.compile(r'^\s*(cc[- ]?by(?:[- ]sa)?(?:[- ]\d\.\d)?|cc0(?:[- ]1\.0)?|public domain|pd)\s*$', re.I)
# Hosts copied: those Scan would otherwise load photos from at runtime. Commons (upload.wikimedia.org) stays as it is.
KEEP_HOSTS = ('upload.wikimedia.org', 'commons.wikimedia.org')
UA = 'Mozilla/5.0 (compatible; stop-thumbs/1.0)'  # generic: no contact details in requests
GAP = 1.0  # seconds between two downloads (one at a time)
REF = re.compile(r'^t:([0-9a-f]{%d}):(.*)$' % HASH_LEN, re.S)


def log(*a):
    import sys
    print(*a, file=sys.stderr, flush=True)


def original(ref):
    """The photo's own ref ("p:…", "u:…"), with or without a copy."""
    m = REF.match(ref)
    return m.group(2) if m else ref


def thumb_hash(ref):
    m = REF.match(ref)
    return m.group(1) if m else None


def wanted(ref, licence):
    """Is this a photo Scan would load from a host other than Commons, under a licence that allows a copy?
    → 'copy', 'licence' (another host, but not copied for its licence) or None (nothing to do)."""
    ref = original(ref)
    if ref[:2] not in ('p:', 'u:'):
        return None
    host = urllib.parse.urlsplit(ref[2:]).hostname or ''
    if not host or host in KEEP_HOSTS:
        return None
    return 'copy' if LICENCE_OK.match(licence or '') else 'licence'


def cache_key(ref):
    """The key the photo has in tools/build_stop_images.py's image cache (photo_key()), from its ref."""
    url = ref[2:]
    if ref.startswith('p:'):
        m = (re.search(r'/derivat\w*/(\w\w)/(\w\w)/(\w\w)/(\w\w)/([\w-]+)/', url)
             or re.search(r'/pictures/([0-9a-f-]{36})/', url))
        if m:
            return 'pnx-' + (''.join(m.groups()[:4]) + '-' + m.group(5) if len(m.groups()) == 5 else m.group(1))
    return hashlib.sha1(url.encode()).hexdigest()


_last = [0.0]


def download(url, tries=5):
    for attempt in range(tries):
        wait = _last[0] + GAP - time.time()
        if wait > 0:
            time.sleep(wait)
        _last[0] = time.time()
        try:
            with urllib.request.urlopen(urllib.request.Request(url, headers={'User-Agent': UA}), timeout=60) as res:
                return res.read()
        except urllib.error.HTTPError as e:
            if e.code in (400, 401, 403, 404, 410):
                log('  !', e.code, url[:120])
                return None
        except (urllib.error.URLError, TimeoutError, ConnectionError) as e:
            log('  !', str(e)[:120])
        time.sleep(min(60, 2 ** attempt * 2))  # 429 / 5xx / network: back off
    log('  ! gave up on', url[:120])
    return None


def source(ref, cache):
    """The original photo's bytes: from the build's image cache when there (the photo was fingerprinted from those),
    else downloaded once and kept there."""
    key = cache_key(ref)
    path = os.path.join(cache, 'img', key[-2:], key + '.jpg')
    if os.path.exists(path):
        with open(path, 'rb') as f:
            return f.read()
    body = download(ref[2:])
    if body:
        os.makedirs(os.path.dirname(path), exist_ok=True)
        tmp = f'{path}.{os.getpid()}.tmp'
        with open(tmp, 'wb') as f:
            f.write(body)
        os.replace(tmp, path)
    return body


def make(data):
    """Original bytes → (hash, WebP bytes)."""
    from PIL import Image, ImageOps
    im = ImageOps.exif_transpose(Image.open(io.BytesIO(data))).convert('RGB')
    s = max(W / im.width, H / im.height)
    im = im.resize((max(W, round(im.width * s)), max(H, round(im.height * s))), Image.Resampling.LANCZOS)
    left, top = (im.width - W) // 2, (im.height - H) // 2
    im = im.crop((left, top, left + W, top + H))
    out = io.BytesIO()
    im.save(out, 'WEBP', quality=QUALITY, method=6)
    body = out.getvalue()
    return hashlib.sha256(body).hexdigest()[:HASH_LEN], body


def localize(db, out_dir, cache):
    """Give every wanted photo of the tiles (db: key → {s: {uic: [[src, prov, edge, heading, ref, credit, licence,
    emb], …]}}) a copy in out_dir/thumbs/ and point its ref at it; remove copies no ref names any more. In place."""
    tdir = os.path.join(out_dir, DIR)
    os.makedirs(tdir, exist_ok=True)
    have = {f[:-5] for f in os.listdir(tdir) if f.endswith('.webp')}
    # original ref → hash of its copy (None: none could be made): the same photo at several stops, or again in a
    # later run, is copied once
    made: dict[str, str | None] = {original(r[4]): thumb_hash(r[4]) for tile in db.values()
                                   for refs in tile['s'].values() for r in refs if thumb_hash(r[4]) in have}
    n = {'copied': 0, 'new': 0, 'licence': 0, 'failed': 0}
    used = set()
    for tile in db.values():
        for refs in tile['s'].values():
            for r in refs:
                why = wanted(r[4], r[6])
                if why is None:
                    continue
                orig = original(r[4])
                if why == 'licence':  # (a copy made under an earlier rule goes back to the host)
                    r[4] = orig
                    n['licence'] += 1
                    continue
                if orig not in made:
                    made[orig] = None
                    data = source(orig, cache)
                    try:
                        if data:
                            h, body = make(data)
                            if h not in have:
                                path = os.path.join(tdir, h + '.webp')
                                with open(path + '.tmp', 'wb') as f:
                                    f.write(body)
                                os.replace(path + '.tmp', path)
                                have.add(h)
                                n['new'] += 1
                            made[orig] = h
                    except Exception as e:  # not an image the decoder reads: stays on its host
                        log('  !', orig[:120], str(e)[:80])
                h = made[orig]
                if h:
                    r[4] = f't:{h}:{orig}'
                    used.add(h)
                    n['copied'] += 1
                else:
                    r[4] = orig
                    n['failed'] += 1
    gone = have - used
    for h in gone:
        os.remove(os.path.join(tdir, h + '.webp'))
    size = sum(os.path.getsize(os.path.join(tdir, h + '.webp')) for h in used)
    log(f'thumbs: {n["copied"]} refs on {len(used)} copies ({size / 1e6:.1f} MB; {n["new"]} new, {len(gone)} removed), '
        f'{n["licence"]} left on their host for their licence, {n["failed"]} could not be fetched or read')
    return n
