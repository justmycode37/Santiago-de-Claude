// Makes explore/ from the iPhone app's lists and photos (macOS: sips reads its HEIC files): node tools/explore-from-ios.mts
// The photos stay as they are apart from size and format; author and licence go into src/explore/photos.ts.
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
const ROOT = path.dirname(import.meta.dirname), FROM = path.join(ROOT, 'ios/Santiago/Resources/Data/Explore'), TO = path.join(ROOT, 'explore');
const read = (f: string) => JSON.parse(fs.readFileSync(path.join(FROM, f), 'utf8'));
type Photo = { file: string; commons: string; source: string; author: string; licence: string; licenceURL: string; focus: [number, number]; tone: string };
const photos = read('photos.json') as { activities: Record<string, Photo[]> };
const TAKE = { 'cover-winter': 'ski-1', 'cover-summer': 'hike-2', ski: 'ski-3', mtb: 'mtb-1', hikes: 'hike-1', events: 'event-1', trips: 'trip-3' }, WIDTHS = [600, 1200];
const sips = (...args: string[]) => execFileSync('sips', args, { stdio: ['ignore', 'pipe', 'inherit'] }).toString();
fs.mkdirSync(TO, { recursive: true });
const out = Object.entries(TAKE).map(([name, id]) => {
  const p = Object.values(photos.activities).flat().find((x) => x.file === `${id}.heic`)!, from = path.join(FROM, p.file);
  const [width, height] = ['pixelWidth', 'pixelHeight'].map((k) => Number(/: (\d+)/.exec(sips('-g', k, from))![1]));
  for (const w of WIDTHS) for (const [format, ext, quality] of [['avif', 'avif', '50'], ['jpeg', 'jpg', '68']])
    sips('-s', 'format', format, '-s', 'formatOptions', quality, '--resampleWidth', String(w), from, '--out', path.join(TO, `${name}-${w}.${ext}`));
  const { source, author, licence, licenceURL, focus, tone } = p;
  return [name, { title: p.commons.replace(/^File:|\.\w+$/g, ''), author, licence, licenceURL, source, focus, tone, width, height, widths: WIDTHS }] as const;
});
fs.writeFileSync(path.join(ROOT, 'src/explore/photos.ts'), `// Made by tools/explore-from-ios.mts: the photos of Explore, each with its author and licence.
export interface Photo { title: string; author: string; licence: string; licenceURL: string; source: string; focus: [number, number]; tone: string; width: number; height: number; widths: number[] }
export type PhotoName = ${out.map(([n]) => `'${n}'`).join(' | ')};
export const PHOTOS: Record<PhotoName, Photo> = {
${out.map(([n, p]) => `  '${n}': ${JSON.stringify(p)},`).join('\n')}
};
`);
type Row = (string | number)[];
// (an area's row: id, name, lifts, runs; one with a single lift is no outing)
const area = (r: Row): Row | null => (Number(r[2]) > 2 ? [r[1], '', r[4], r[5]] : null);
const lists: Record<string, [file: string, row: (r: Row) => Row | null]> = {
  ski: ['explore-ski.json', area], mtb: ['explore-mtb.json', area],
  hikes: ['explore-hikes.json', (r) => [`${r[2]} – ${r[3]}`, `${r[1]} · ${r[4]} km`, r[11], r[12]]], trips: ['explore-trips.json', (r) => [r[2], r[3], r[7], r[8]]],
};
for (const [name, [file, row]] of Object.entries(lists)) fs.writeFileSync(path.join(TO, `${name}.json`), `[\n${(read(file) as Row[]).map(row).filter((r) => !!r && Number(r[2]) > 45 && Number(r[3]) > 5).map((r) => JSON.stringify(r)).join(',\n')}\n]\n`);
