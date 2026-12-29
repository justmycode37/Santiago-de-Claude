"""Asks Wikimedia Commons, politely, everything kept in cache/. The API lets a client without contact details ask ten times a minute
(mediawiki.org/wiki/Wikimedia_APIs/Rate_limits), so: PetScan lists, the API is asked for fifty files at once, thumbnails one after another; ten requests a minute in all."""

import fcntl, hashlib, html, json, os, re, subprocess, threading, time, urllib.parse
from pathlib import Path

# What is made and loaded lies outside the repository: $EXPLORE_PHOTOS, else a folder of the caches.
ROOT = Path(os.environ.get('EXPLORE_PHOTOS') or Path.home() / 'Library/Caches/santiago-explore-photos').resolve()
CACHE = ROOT / 'cache'
for d in ('api', 'img', 'gate'):
    (CACHE / d).mkdir(parents=True, exist_ok=True)
UA = 'photo-research/1.0'
API = 'https://commons.wikimedia.org/w/api.php'
PETSCAN = 'https://petscan.toolforge.org/'
GAP = {'api': 6.3, 'petscan': 1.0, 'img': 6.1, 'page': 1.0}
PAUSE = 240  # seconds of silence after "too many requests"


class Turn:
    """One request after another, over all processes, with a pause between them; silence for some minutes once Commons says it is too much."""

    def __init__(self, kind):
        self.kind = kind

    def __enter__(self):
        # PetScan is another server and has its own turn.
        self.f = open(CACHE / 'gate' / ('petscan' if self.kind == 'petscan' else 'all'), 'a+')
        fcntl.flock(self.f, fcntl.LOCK_EX)
        self.f.seek(0)
        self.next = json.loads(self.f.read() or '{}')
        time.sleep(max(0, max(self.next.get(self.kind, 0), self.next.get('all', 0)) - time.time()))
        if self.kind != 'petscan':
            self.brake()
        return self

    def brake(self):
        """The log is asked too, whatever the times above say: never more than ten requests to Wikimedia in a minute, none for PAUSE after a 429."""
        log = CACHE / 'gate' / 'requests.log'
        while log.exists():
            last = [l.split()[:3] for l in log.read_text().splitlines()[-400:]]
            last = [(int(t), c) for t, k, c in last if k != 'petscan']
            now = time.time()
            wait = max(
                [0]
                + [t + PAUSE - now for t, c in last if c == '429']
                + ([last[-10][0] + 61 - now] if len(last) >= 10 else [])
            )
            if wait <= 0:
                return
            time.sleep(wait)

    def __exit__(self, *_):
        self.next[self.kind] = time.time() + GAP[self.kind]
        self.next['all'] = max(self.next.get('all', 0), time.time() + 0.3)
        self.f.seek(0)
        self.f.truncate()
        self.f.write(json.dumps(self.next))
        self.f.close()

    def quiet(self, seconds):
        print('too much, quiet for', seconds, self.kind, flush=True)
        self.next['all'] = time.time() + seconds


def fetch(url, kind, to=None):
    """The answer of one request (`to`: written there)."""
    part = (
        str(to or CACHE / 'gate' / f'answer-{threading.get_ident()}-{hashlib.sha1(url.encode()).hexdigest()[:8]}')
        + '.part'
    )
    for turn in range(3):
        with Turn(kind) as t:
            r = subprocess.run(
                [
                    'curl',
                    '-sL',
                    '--compressed',
                    '-D',
                    str(CACHE / 'gate' / 'headers'),
                    '-m',
                    '40' if kind == 'petscan' else '60',
                    '-A',
                    UA,
                    '-o',
                    part,
                    '-w',
                    '%{http_code} %header{retry-after}',
                    url,
                ],
                capture_output=True,
                text=True,
            )
            code, _, after = r.stdout.partition(' ')
            with open(CACHE / 'gate' / 'requests.log', 'a') as l:
                l.write(
                    f'{time.time():.0f} {kind} {code} '
                    + ' '.join(
                        x.strip()
                        for x in (CACHE / 'gate' / 'headers').read_text().splitlines()
                        if re.match('(?i)x-ratelimit-rem|x-cache-status|content-length', x)
                    )
                    + ' '
                    + url[-90:]
                    + '\n'
                )
            if code == '429':
                with open(CACHE / 'gate' / '429.log', 'a') as l:
                    l.write(
                        url
                        + '\n'
                        + (CACHE / 'gate' / 'headers').read_text()
                        + Path(part).read_text(errors='replace')[-600:]
                        + '\n'
                    )
                t.quiet(max(PAUSE, int(after or 0) if (after or '0').isdigit() else 0))
        if code == '200':
            if to:
                Path(part).rename(to)
                return to
            b = Path(part).read_bytes()
            Path(part).unlink()
            return b
        if code not in ('429', '500', '502', '503', '504') or kind == 'petscan':
            break
    raise RuntimeError(f'no answer ({code}): ' + url)


def kept(url, kind):
    f = CACHE / 'api' / (hashlib.sha1(url.encode()).hexdigest() + '.json')
    if f.exists():
        return json.loads(f.read_text())
    for turn in range(1 if 'srsearch' in url else 4):
        d = json.loads(fetch(url, kind))
        if 'busy' not in str(d.get('error', {}).get('code') if isinstance(d.get('error'), dict) else ''):
            break
    if 'error' in d:
        print('no answer:', str(d['error'])[10:50])
        return {}
    f.write_text(json.dumps(d, ensure_ascii=False))
    return d


def api(base=API, **q):
    return kept(base + '?' + urllib.parse.urlencode({'format': 'json', 'formatversion': 2, **q}), 'api')


def petscan(cat, depth=2, marked=True):
    """Titles of the files of a category and those below it. `marked`: those Commons calls quality, valued or featured (one template a question:
    two at once take PetScan minutes)."""
    out = []
    for t in ('Assessments', 'QualityImage') if marked else (None,):
        q = {
            'language': 'commons',
            'project': 'wikimedia',
            'categories': cat,
            'depth': depth,
            'ns[6]': 1,
            'format': 'json',
            'doit': 1,
        }
        if t:
            q['templates_yes'] = t
        d = kept(PETSCAN + '?' + urllib.parse.urlencode(q), 'petscan')
        out += [p['title'].replace('_', ' ') for p in (d.get('*') or [{}])[0].get('a', {}).get('*', [])]
    return [t for t in dict.fromkeys(out) if t.lower().endswith(('.jpg', '.jpeg'))]


def search(q, n=50):
    """Titles Commons' own search finds; one request."""
    d = api(action='query', list='search', srnamespace=6, srlimit=n, srsearch=q, srinfo='', srprop='')
    return [
        p['title'][5:] for p in d.get('query', {}).get('search', []) if p['title'].lower().endswith(('.jpg', '.jpeg'))
    ]


text = lambda s: re.sub(r'\s+', ' ', html.unescape(re.sub(r'<[^>]+>', ' ', s or ''))).strip()


def allowed(short):
    s = (short or '').lower()
    w = re.split(r'[\s-]', s)
    return 'nc' not in w and 'nd' not in w and s.startswith(('cc by', 'cc-by', 'cc0', 'public domain', 'pd'))


PROPS = dict(
    prop='imageinfo|coordinates',
    colimit=50,
    iiprop='url|size|extmetadata|mime',
    iiextmetadatafilter='Artist|LicenseShortName|LicenseUrl|ImageDescription|Assessments|Categories|DateTimeOriginal|Credit|Attribution',
)


def info(p):
    if 'imageinfo' not in p:
        return None
    i = p['imageinfo'][0]
    m = {k: v['value'] for k, v in i.get('extmetadata', {}).items()}
    c = (p.get('coordinates') or [{}])[0]
    return dict(
        title=p['title'],
        w=i['width'],
        h=i['height'],
        mime=i['mime'],
        url=i['url'],
        page=i['descriptionurl'],
        author=text(m.get('Artist')),
        licence=text(m.get('LicenseShortName')),
        licenceURL=m.get('LicenseUrl'),
        desc=text(m.get('ImageDescription')),
        marks=m.get('Assessments', ''),
        date=text(m.get('DateTimeOriginal')),
        cats=m.get('Categories', ''),
        credit=text(m.get('Credit')),
        attribution=text(m.get('Attribution')),
        lat=c.get('lat'),
        lon=c.get('lon'),
    )


def files(titles):
    """What Commons knows about these files (without "File:"), fifty a request; what was asked before is in cache/meta."""
    (CACHE / 'meta').mkdir(exist_ok=True)
    f = lambda t: CACHE / 'meta' / (hashlib.sha1(t.encode()).hexdigest()[:16] + '.json')
    ask = [t for t in titles if not f(t).exists()]
    for k in range(0, len(ask), 50):
        d = api(action='query', titles='|'.join('File:' + t for t in ask[k : k + 50]), **PROPS)
        for p in d.get('query', {}).get('pages', []):
            if info(p):
                f(p['title'][5:]).write_text(json.dumps(info(p), ensure_ascii=False))
    return {t: json.loads(f(t).read_text()) for t in titles if f(t).exists()}


def thumb(title, width):
    n = title.replace(' ', '_')
    m = hashlib.md5(n.encode()).hexdigest()
    q = urllib.parse.quote(n, safe="()',!*:@$;~")
    base = f"https://{'thumb' if width else 'upload'}.wikimedia.org/wikipedia/commons/"  # as the API's own answers (thumburl) have it
    return f'{base}thumb/{m[0]}/{m[:2]}/{q}/{width}px-{q}' if width else f'{base}{m[0]}/{m[:2]}/{q}'


def image_name(title, width):
    return f"{hashlib.sha1(title.encode()).hexdigest()[:16]}-{width or 'full'}.jpg"


def image(title, width=250):
    """The photo at one of the standard widths (250: what Commons' own category pages show, so mostly at hand there; 500, 960, 1280, 1920, 3840; None: as it is), from the cache or Commons."""
    f = CACHE / 'img' / f"{hashlib.sha1(title.encode()).hexdigest()[:16]}-{width or 'full'}.jpg"
    if width == 250 and (CACHE / 'img' / f.name.replace('-250', '-330')).exists():
        return CACHE / 'img' / f.name.replace('-250', '-330')
    return f if f.exists() else fetch(thumb(title, width), 'img', f)
