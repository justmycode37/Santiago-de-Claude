#!/usr/bin/env python3
"""Reference photos from Wikimedia Commons, only to look at: never into the app, never as textures.

  photos.py <id> --category "Bundeshaus Bern" [--most 40]      all pictures of a category
  photos.py <id> --search "Bundeshaus Südfassade" [--most 20]  a search
  photos.py <id> --file "File:Something.jpg" [--width 3000]     one, large
They go to <shared>/<id>/photos/ with photos.json (address, author, licence, where it was taken from) and a contact sheet contact-*.jpg."""
import argparse, io, json, re, time, urllib.error, urllib.parse, urllib.request
from kit import frame as fr

API = 'https://commons.wikimedia.org/w/api.php'
AGENT = {'User-Agent': 'curl/8'}


def ask(url):
    for i in range(5):
        try:
            with urllib.request.urlopen(urllib.request.Request(url, headers=AGENT), timeout=60) as r: return r.read()
        except urllib.error.HTTPError as e:
            if e.code not in (429, 503) or i == 4: raise
            time.sleep(10 * 2 ** i)


def query(width, **q):
    q = {'action': 'query', 'format': 'json', 'prop': 'imageinfo|coordinates', 'iiprop': 'url|size|mime|extmetadata', 'iiurlwidth': width, 'colimit': 500, 'coprimary': 'all', **q}
    d = json.loads(ask(API + '?' + urllib.parse.urlencode(q))); return list(d.get('query', {}).get('pages', {}).values())


def picture(i, width):
    """A picture small enough to be kind to Wikimedia: the originals are rationed, the thumbnails of the listed sizes (w.wiki/GHa) are not."""
    u = (i.get('thumburl') or i['url']).split('?')[0]
    if '/thumb/' not in u and i['width'] > 330: w = max(q for q in (330, 500, 960, 1280, 1920, 3840) if q < i['width'] and q <= max(330, width)); u = u.replace('/commons/', '/commons/thumb/') + f'/{w}px-' + u.rsplit('/', 1)[1]
    return ask(u)


def main():
    a = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter); a.add_argument('id'); a.add_argument('--category'); a.add_argument('--search'); a.add_argument('--file', nargs='*'); a.add_argument('--most', type=int, default=30); a.add_argument('--width', type=int, default=1280); a = a.parse_args()
    from PIL import Image, ImageDraw
    d = fr.folder(a.id) / 'photos'; d.mkdir(exist_ok=True); lst = d / 'photos.json'; known = json.loads(lst.read_text()) if lst.exists() else []
    if a.category: pages = query(a.width, generator='categorymembers', gcmtitle='Category:' + a.category, gcmtype='file', gcmlimit=min(200, a.most * 2))
    elif a.search: pages = query(a.width, generator='search', gsrsearch=a.search, gsrnamespace=6, gsrlimit=min(50, a.most))
    else: pages = query(a.width, titles='|'.join(a.file))
    new = []
    for p in pages:
        i = (p.get('imageinfo') or [{}])[0]
        if i.get('mime') not in ('image/jpeg', 'image/png', 'image/tiff') or len(new) >= a.most: continue
        old = next((k for k in known if k['title'] == p['title']), None)
        if old and not a.file: new.append(old); continue
        m = i.get('extmetadata', {}); txt = lambda k: re.sub('<[^>]+>', '', m.get(k, {}).get('value', '')).strip(); c = (p.get('coordinates') or [{}])[0]
        n = old['n'] if old else max([k['n'] for k in known], default=0) + 1; f = f'{n:03d}.jpg'
        try: im = Image.open(io.BytesIO(picture(i, a.width))).convert('RGB')
        except urllib.error.HTTPError as e: print(f"  left out, {e.code}: {p['title']}"); continue
        im.save(d / f, quality=92); time.sleep(1.5)  # politely: Wikimedia answers 429 to more
        e = dict(n=n, file=f, title=p['title'], page=i['descriptionurl'], author=txt('Artist')[:80], licence=txt('LicenseShortName'), taken=txt('DateTimeOriginal')[:20], camera=[c['lat'], c['lon']] if c else None, size=im.size)
        if old: known[known.index(old)] = e
        else: known.append(e)
        new.append(e); lst.write_text(json.dumps(known, indent=1, ensure_ascii=False))
    cols, W, H = 5, 380, 290
    for s in range(0, len(new), 20):
        part = new[s:s + 20]; sheet = Image.new('RGB', (cols * W, -(-len(part) // cols) * H), 'white'); dr = ImageDraw.Draw(sheet)
        for k, e in enumerate(part): im = Image.open(d / e['file']); im.thumbnail((W - 8, H - 26)); x, y = k % cols * W, k // cols * H; sheet.paste(im, (x + 4, y + 20)); dr.text((x + 6, y + 5), f"{e['n']}  {e['title'][5:50]}", fill='black')
        out = d / f"contact-{re.sub('[^a-z0-9]+', '-', (a.category or a.search or 'files').lower())[:30]}-{s // 20 + 1}.jpg"; sheet.save(out, quality=85); print(out)
    print(f'{len(new)} pictures, {len(known)} in all; addresses and authors in {lst}')


if __name__ == '__main__': main()
