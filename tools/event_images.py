#!/usr/bin/env python3
"""Copy the event pictures still loaded from organisers' sites into the site, so the map's event cards contact no one.

For each `"image":"https://…"` in the given event files (community-programmes.js, swiss-workshops.js: one programme a
line), downloads the picture once, writes it as event-images/<folder>/<16 hex of the address's SHA-256>.webp (at most
600 px wide, as the card shows it at 150 px), and rewrites the line: "image" names the site's copy and "imageSource"
keeps the address it was taken from (credit only; the page never loads it). A picture that cannot be had keeps no
image: the card shows its category instead, as it does for programmes without one.

  python tools/event_images.py community-programmes.js:community swiss-workshops.js:workshops

Needs Pillow (pip install pillow).
"""
import hashlib
import io
import json
import os
import re
import sys
import time
import urllib.request

from PIL import Image, ImageOps

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
WIDTH = 600
UA = 'Mozilla/5.0 (event pictures copier)'
IMAGE = re.compile(r'"image":("https?://[^"]+")')


def fetch(url):
    for attempt in range(3):
        try:
            req = urllib.request.Request(url, headers={'User-Agent': UA})
            with urllib.request.urlopen(req, timeout=60) as r:
                return r.read()
        except OSError as e:
            if attempt == 2:
                print(f'  could not fetch {url}: {e}', file=sys.stderr)
                return None
            time.sleep(2 * (attempt + 1))


def webp(data):
    im = ImageOps.exif_transpose(Image.open(io.BytesIO(data)))
    im = im.convert('RGBA' if im.mode in ('RGBA', 'LA', 'P') else 'RGB')
    if im.width > WIDTH:
        im = im.resize((WIDTH, round(im.height * WIDTH / im.width)), Image.Resampling.LANCZOS)
    out = io.BytesIO()
    im.save(out, 'WEBP', quality=80, method=6)
    return out.getvalue()


def main(specs):
    for spec in specs:
        name, folder = spec.split(':')
        path = os.path.join(ROOT, name)
        lines = open(path, encoding='utf-8').read().split('\n')
        os.makedirs(os.path.join(ROOT, 'event-images', folder), exist_ok=True)
        done = {}
        copied = lost = 0
        for i, line in enumerate(lines):
            m = IMAGE.search(line)
            if not m:
                continue
            url = json.loads(m.group(1))
            if url not in done:
                rel = f'event-images/{folder}/{hashlib.sha256(url.encode()).hexdigest()[:16]}.webp'
                file = os.path.join(ROOT, rel)
                if not os.path.exists(file):
                    data = fetch(url)
                    try:
                        body = webp(data) if data else None
                    except Exception as e:  # not a picture (an error page)
                        print(f'  not a picture: {url}: {e}', file=sys.stderr)
                        body = None
                    if body:
                        with open(file, 'wb') as f:
                            f.write(body)
                    time.sleep(0.5)
                done[url] = rel if os.path.exists(file) else None
            rel = done[url]
            if rel:
                copied += 1
                lines[i] = line.replace(m.group(0), f'"image":{json.dumps(rel)},"imageSource":{json.dumps(url)}', 1)
            else:
                lost += 1
                lines[i] = re.sub(r',?"image":"https?://[^"]+"', '', line, count=1)
        with open(path, 'w', encoding='utf-8', newline='\n') as f:
            f.write('\n'.join(lines))
        print(f'{name}: {copied} pictures copied ({len([v for v in done.values() if v])} files), {lost} could not be had')


if __name__ == '__main__':
    main(sys.argv[1:] or ['community-programmes.js:community', 'swiss-workshops.js:workshops'])
