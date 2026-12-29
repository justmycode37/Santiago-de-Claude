// After a run of move.mjs: which paths in the files led somewhere before the move, and lead nowhere now?  node layout/look.mjs <checkout> [--accept]
// Whatever is written like a path counts, from the file's own folder or any above it. Most of what is left is meant so (addresses on the website, names
// in packages): what was looked at is in looked-at.txt, and only what is new is said.
import fs from 'node:fs';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { moved } from './map.mjs';
import { TEXT, isGenerated } from './patches.mjs';
const ROOT = path.resolve(process.argv[2]), P = path.posix, SEEN = path.join(import.meta.dirname, 'looked-at.txt');
const git = (input, ...a) => execFileSync('git', a, { cwd: ROOT, input, maxBuffer: 1 << 30 });
const start = git('', 'log', '-1', '--format=%P', '--grep=^New folder layout, 1 of 4').toString().trim();
const tree = (files) => { const s = new Set(files); for (const f of files) for (let d = P.dirname(f); d !== '.' && !s.has(d); d = P.dirname(d)) s.add(d); return s; };
const files = git('', 'ls-tree', '-r', '-z', '--name-only', start).toString().split('\0').filter(Boolean), was = tree(files), is = tree(git('', 'ls-files', '-z').toString().split('\0').filter(Boolean));
const there = (set, file, p) => {
  for (let d = P.dirname(file); ; d = P.dirname(d)) { const at = P.normalize(P.join(d, p)).replace(/\/$/, ''); if (at !== '.' && set.has(at)) return true; if (d === '.') return false; }
};
const PATH = /(?<![\w@%~.\-/\\])(?:\.{1,2}\/)*[\w.\-]+(?:\/[\w.\-@+]+)+/g, out = [];
for (const f of files) {
  let t;
  try { t = moved(f); } catch { t = f; }
  if (!t || !TEXT.test(f) || isGenerated(t) || !fs.existsSync(path.join(ROOT, t))) continue;
  const now = fs.readFileSync(path.join(ROOT, t), 'utf8'), mine = new Set();
  for (const [p0] of now.matchAll(PATH)) {
    const p = p0.replace(/[.\-]+$/, '');
    if (!mine.has(p) && there(was, f, p) && !there(is, t, p)) { mine.add(p); out.push(`${t}\t${p}`); }
  }
}
const seen = new Set(fs.existsSync(SEEN) ? fs.readFileSync(SEEN, 'utf8').split(/\r?\n/) : []), fresh = out.filter((l) => !seen.has(l));
if (process.argv.includes('--accept')) fs.writeFileSync(SEEN, out.sort().join('\n') + '\n');
console.log(fresh.length ? `${fresh.length} paths that led somewhere before the move lead nowhere now; put them right, or --accept:\n${fresh.join('\n')}` : `every path leads somewhere, as before (${out.length} looked at)`);
if (fresh.length && !process.argv.includes('--accept')) process.exitCode = 1;
