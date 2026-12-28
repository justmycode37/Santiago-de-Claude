// What the rules cannot see (a folder counted upwards, a list of folders in a build): changes of exact lines, each of which must be found exactly once.
// patches.json and new/ are made by keep.mjs from edits done by hand in a practice tree.
import fs from 'node:fs';
import path from 'node:path';
import { createHash } from 'node:crypto';
const HERE = import.meta.dirname, NEW = path.join(HERE, 'new');
/** The files whose paths are rewritten. */
export const TEXT = /\.(mts|cts|ts|js|mjs|json|py|sh|md|yml|yaml|html|css|swift|kt|kts|java|gradle|properties|rs|toml|proto|xml|ps1|service|timer|webmanifest|pro|txt|metal|h|cpp|sql)$|(^|\/)(\.gitignore|\.gitattributes|CMakeLists\.txt)$/;
export const isGenerated = (f) => /^data\/(bridges|event-images|landmarks3d|map-places|models\/hf|mtb|ski|stop-images|vehicles3d|events|stops|map|places)\/.*\.(js|json|geojson)$|^data\/stations3d\/.*\.(js|json)$|package-lock\.json$|^apps\/web\/profile-website\/|^shared\/i18n\/|^tools\/(search-eval|display-bench|station3d_data|scan-ocr-bench)\/.*\.(json|jsonl|geojson|csv)$|\/Fixtures\/|\.xcstrings$|^apps\/ios\/Santiago\/Resources\/|\/pb\/kante\/|Cargo\.lock$/.test(f);
/** These go into the last commit, not with the paths. */
export const isDoc = (f) => /^(README|AGENTS)\.md$|^docs\/(repository|features)\.md$|^data\/README\.md$/.test(f);
const file = path.join(HERE, 'patches.json');
/** new path → [[lines as they are after the rules, lines instead], …] */
export const PATCHES = fs.existsSync(file) ? JSON.parse(fs.readFileSync(file, 'utf8')) : {};
/** Files that are new, or written anew as a whole. */
export const NEWS = fs.existsSync(NEW) ? fs.readdirSync(NEW, { recursive: true, withFileTypes: true }).filter((e) => e.isFile()).map((e) => path.relative(NEW, path.join(e.parentPath, e.name)).replaceAll('\\', '/')) : [];
export const newText = (f) => fs.readFileSync(path.join(NEW, f), 'utf8').replaceAll('\r\n', '\n');
let start = '';
/** The last commit before the move: written @START@ here (its first nine: @BEFORE@), so that the same changes fit any run. */
export const setStart = (sha) => { start = sha; };
export const fill = (s) => s.replaceAll('@START@', start).replaceAll('@BEFORE@', start.slice(0, 9)), blank = (s) => (start ? s.replaceAll(start, '@START@').replaceAll(start.slice(0, 9), '@BEFORE@') : s);
const count = (s, x) => s.split(x).length - 1;
/** Whole lines only: "\n" before and after. */
export function patch(name, text, list = PATCHES[name] ?? []) {
  let s = '\n' + text;
  const wrong = [];
  for (const [a, b] of list.map((p) => p.map(fill))) {
    if (count(s, '\n' + a) !== 1) { wrong.push(`${name}: found ${count(s, '\n' + a)} times, not once:\n${a.slice(0, 600)}\n   instead: ${b.slice(0, 300)}`); continue; }
    s = s.replace('\n' + a, () => '\n' + b);
  }
  return [s.slice(1), wrong];
}
export const hash = (s) => createHash('sha256').update(blank(s.replaceAll('\r\n', '\n'))).digest('hex').slice(0, 16);
/** What the files written anew as a whole were before (after the rules). */
export const WAS = fs.existsSync(path.join(HERE, 'was.json')) ? JSON.parse(fs.readFileSync(path.join(HERE, 'was.json'), 'utf8')) : {};
