// Makes data/explore/ from the iPhone app's lists and photos: node tools/explore-from-ios.mts [the app's folder Explore, default: the one here]
// (macOS: sips reads its HEIC files, ffmpeg with SVT-AV1 writes AVIF). What is loaded from Wikimedia Commons stays in $EXPLORE_CACHE, outside the
// repository: one request at a time, ten a minute at most, a break after "too many requests". Only size and format of a photo are changed here.
import { execFileSync } from 'node:child_process';
import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
const ROOT = path.dirname(import.meta.dirname),
  FROM = path.resolve(process.argv[2] ?? path.join(ROOT, 'apps/ios/Santiago/Resources/Data/Explore'));
const TO = path.join(ROOT, 'data/explore'),
  CACHE = process.env.EXPLORE_CACHE ?? path.join(os.homedir(), 'Library/Caches/santiago-explore-web');
/** Cards are upright and use the app's own 4:5 part; only the activities' photos, with which the page opens, also have a wide one. */
const TALL = [
    [640, 31],
    [1080, 33],
  ] as const,
  WIDE = [
    [1400, 33],
    [2400, 38],
  ] as const,
  JPEG = 480;
type Photo = {
  file: string;
  commons: string;
  source: string;
  author: string;
  licence: string;
  licenceURL: string;
  focus: [number, number];
  tone: string;
  line?: Record<string, string>;
  season?: string;
  bundled: boolean;
  size?: [number, number];
};
type Some = Photo | Photo[] | Record<string, Photo>;
const read = (f: string) => JSON.parse(fs.readFileSync(f, 'utf8'));
const all = read(path.join(FROM, 'photos.json')) as { activities: Record<string, Some>; places: Record<string, Some> };
const choice = read(path.join(ROOT, 'apps/ios/scripts/explore-photos/choice.json')) as unknown;
/** Where in the whole photo its subject is, by its name on Commons (`focus` is where in the app's upright part). */
const at = new Map<string, [number, number]>();
(function look(x: unknown) {
  if (!x || typeof x !== 'object') return;
  const c = x as { commons?: string; at?: [number, number] };
  if (c.commons && c.at) at.set(c.commons, c.at);
  Object.values(x).forEach(look);
})(choice);
const listOf = (s: Some): Photo[] =>
  Array.isArray(s)
    ? s
    : 'file' in s
      ? [s as Photo]
      : Object.entries(s as Record<string, Photo>).map(([season, p]) => ({ ...p, season: p.season ?? season }));
const run = (cmd: string, ...args: string[]) =>
  execFileSync(cmd, args, { stdio: ['ignore', 'pipe', 'pipe'], maxBuffer: 1 << 28 });
const nameOf = (p: Photo) => p.file.replace(/\.\w+$/, ''),
  pause = (ms: number) => new Promise((r) => setTimeout(r, ms));
/** The folder on Commons: the first letters of the name's MD5. */
const folderOf = (p: Photo) =>
  crypto.createHash('md5').update(p.commons.slice(5).replaceAll(' ', '_')).digest('hex').slice(0, 2);
const address = (p: Photo, width: number) =>
  ((n, d) => `https://thumb.wikimedia.org/wikipedia/commons/thumb/${d[0]}/${d}/${n}/${width}px-${n}`)(
    encodeURIComponent(p.commons.slice(5).replaceAll(' ', '_')).replace(
      /['*]/g,
      (c) => '%' + c.charCodeAt(0).toString(16).toUpperCase(),
    ),
    folderOf(p),
  );
let last = 0;
async function fetched(p: Photo, width: number): Promise<string> {
  const file = path.join(
    CACHE,
    `${folderOf(p)}-${width}-${crypto.createHash('sha1').update(p.commons).digest('hex').slice(0, 12)}.jpg`,
  );
  for (let turn = 0; !fs.existsSync(file) && turn < 3; turn++) {
    await pause(Math.max(0, last + 6100 - Date.now()));
    last = Date.now();
    const r = await fetch(address(p, width), { headers: { 'User-Agent': 'photo-research/1.0' } });
    if (r.status === 429 || r.status === 503)
      await pause(1000 * Math.max(240, Number(r.headers.get('retry-after')) || 0));
    else if (!r.ok || !r.headers.get('content-type')?.startsWith('image/'))
      throw new Error(`${r.status} ${address(p, width)}`);
    else fs.writeFileSync(file, Buffer.from(await r.arrayBuffer()));
  }
  return file;
}
const avif = (from: string, to: string, width: number, crf: number) =>
  run(
    'ffmpeg',
    '-y',
    '-v',
    'error',
    '-i',
    from,
    '-vf',
    `scale=${width}:-2:flags=lanczos,format=yuv420p10le`,
    '-c:v',
    'libsvtav1',
    '-preset',
    '3',
    '-crf',
    String(crf),
    '-svtav1-params',
    'tune=0:avif=1',
    '-frames:v',
    '1',
    '-update',
    '1',
    to,
  );
fs.mkdirSync(CACHE, { recursive: true });
fs.mkdirSync(path.join(TO, 'photos'), { recursive: true });
const made = new Map<string, Record<string, unknown>>();
async function make(p: Photo, hasWide = false) {
  if (made.has(p.file)) return made.get(p.file)!;
  const name = nameOf(p),
    png = path.join(CACHE, name + '.png'),
    to = (rest: string) => path.join(TO, 'photos', `${name}${rest}`);
  if (p.bundled) {
    if (!fs.existsSync(png)) run('sips', '-s', 'format', 'png', path.join(FROM, p.file), '--out', png);
    for (const [w, q] of TALL) if (!fs.existsSync(to(`-${w}.avif`))) avif(png, to(`-${w}.avif`), w, q);
    if (!fs.existsSync(to(`-${JPEG}.jpg`)))
      run(
        'sips',
        '-s',
        'format',
        'jpeg',
        '-s',
        'formatOptions',
        '50',
        '--resampleWidth',
        String(JPEG),
        png,
        '--out',
        to(`-${JPEG}.jpg`),
      );
    if (hasWide) {
      const big = await fetched(p, 3840);
      for (const [w, q] of WIDE) if (!fs.existsSync(to(`-wide-${w}.avif`))) avif(big, to(`-wide-${w}.avif`), w, q);
    }
  }
  const page = 'https://commons.wikimedia.org/wiki/' + p.commons.replaceAll(' ', '_');
  const x = {
    name,
    commons: p.commons.slice(5),
    ...(p.source === page || decodeURI(p.source) === page ? {} : { source: p.source }),
    author: p.author,
    licence: p.licence,
    licenceURL: p.licenceURL,
    focus: p.focus,
    tone: p.tone,
    ...(p.line ? { line: p.line } : {}),
    ...(p.season ? { season: p.season } : {}),
    folder: folderOf(p),
    ...(p.bundled ? { bundled: hasWide ? 2 : 1, wide: at.get(p.commons.slice(5)) ?? p.focus } : { width: p.size![0] }),
  };
  made.set(p.file, x);
  return x;
}
const out = { activities: {} as Record<string, unknown[]>, places: {} as Record<string, unknown[]> };
for (const [k, v] of Object.entries(all.activities)) {
  out.activities[k] = [];
  for (const p of listOf(v)) out.activities[k].push(await make(p, true));
}
for (const [k, v] of Object.entries(all.places)) {
  out.places[k] = [];
  for (const p of listOf(v)) out.places[k].push({ ...(await make(p)), ...(p.season ? { season: p.season } : {}) });
}
const rows = (o: object) =>
  Object.entries(o)
    .filter(([, v]) => v.length)
    .map(([k, v]) => `${JSON.stringify(k)}:${JSON.stringify(v)}`)
    .join(',\n');
fs.writeFileSync(
  path.join(TO, 'photos.json'),
  `{"activities":{\n${rows(out.activities)}\n},"places":{\n${rows(out.places)}\n}}\n`,
);
for (const kind of ['ski', 'mtb', 'hikes', 'trips', 'sights'])
  fs.writeFileSync(
    path.join(TO, `${kind}.json`),
    `[\n${(read(path.join(FROM, `explore-${kind}.json`)) as unknown[]).map((r) => JSON.stringify(r)).join(',\n')}\n]\n`,
  );
const size = fs
  .readdirSync(path.join(TO, 'photos'))
  .reduce((s, f) => s + fs.statSync(path.join(TO, 'photos', f)).size, 0);
console.log(made.size, 'photos,', (size / 1e6).toFixed(1), 'MB');
