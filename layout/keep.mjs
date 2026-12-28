// Keeps what was edited by hand in a practice tree after a run of move.mjs: node layout/keep.mjs <checkout>
// The difference between what the rules made (refs/layout/rules) and the files as they are now becomes patches.json and new/.
import fs from 'node:fs';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { blank, hash, patch, setStart } from './patches.mjs';
const ROOT = path.resolve(process.argv[2]), HERE = import.meta.dirname, WHOLE = new Set(['README.md']);
const git = (...a) => execFileSync('git', ['-c', 'core.safecrlf=false', '-c', 'core.longpaths=true', ...a], { cwd: ROOT, maxBuffer: 1 << 28 }).toString();
// (docs/repository.md names the commit before the move)
const START = git('log', '-1', '--format=%h', '--abbrev=9', '--grep=^New folder layout, 1 of 4', '--skip=0').trim() && git('log', '-1', '--format=%P', '--grep=^New folder layout, 1 of 4').trim();
setStart(START);
const lf = (s) => s.replaceAll('\r\n', '\n'), out = {}, news = [], was0 = {};
git('add', '-A', '-N');
const changes = git('diff', '--no-renames', '--name-status', 'refs/layout/rules').split('\n').filter(Boolean).map((l) => l.split('\t'));
fs.rmSync(path.join(HERE, 'new'), { recursive: true, force: true });
for (const [how, f] of changes) {
  if (/^(archive|layout)\//.test(f)) continue;
  if (how === 'D') throw new Error(`${f} was deleted: not something this knows`);
  const is = lf(fs.readFileSync(path.join(ROOT, f), 'utf8'));
  if (how !== 'A' && WHOLE.has(f)) was0[f] = hash(git('show', `refs/layout/rules:${f}`));
  if (how === 'A' || WHOLE.has(f)) { fs.mkdirSync(path.join(HERE, 'new', path.dirname(f)), { recursive: true }); fs.writeFileSync(path.join(HERE, 'new', f), blank(is)); news.push(f); continue; }
  const was = lf(git('show', `refs/layout/rules:${f}`)), lines = was.split('\n'), now = is.split('\n');
  // hunks of whole lines: [start, end) in the old, [start, end) in the new
  const hunks = [];
  for (const m of git('diff', '-U0', '--no-renames', '--ignore-space-at-eol', 'refs/layout/rules', '--', f).matchAll(/^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@/gm)) {
    const n = +(m[2] ?? 1), k = +(m[4] ?? 1), a = n ? +m[1] - 1 : +m[1], b = k ? +m[3] - 1 : +m[3];
    hunks.push([a, a + n, b, b + k]);
  }
  // more lines around a hunk until it stands in the file only once; hunks that then touch are one
  const text = (from, to, ls) => from === to ? '' : ls.slice(from, to).join('\n') + (to < ls.length ? '\n' : '');
  for (let again = true; again;) {
    again = false;
    for (const h of hunks) for (;;) {
      const o = text(h[0], h[1], lines);
      if (h[1] > h[0] && ('\n' + was).split('\n' + o).length === 2) break;
      if (h[0] > 0) { h[0]--; h[2]--; } else { h[1]++; h[3]++; }
    }
    for (let i = 1; i < hunks.length; i++) if (hunks[i][0] < hunks[i - 1][1]) { hunks[i - 1] = [hunks[i - 1][0], Math.max(hunks[i - 1][1], hunks[i][1]), hunks[i - 1][2], Math.max(hunks[i - 1][3], hunks[i][3])]; hunks.splice(i, 1); again = true; break; }
  }
  if (!hunks.length) continue;
  out[f] = hunks.map(([a, b, c, d]) => [blank(text(a, b, lines)), blank(text(c, d, now))]);
  const [got, wrong] = patch(f, was, out[f]);
  if (wrong.length || got !== is) throw new Error(`${f}: the patches do not give what is there\n${wrong[0] ?? ''}`);
}
fs.writeFileSync(path.join(HERE, 'patches.json'), JSON.stringify(out, null, 1) + '\n');
fs.writeFileSync(path.join(HERE, 'was.json'), JSON.stringify(was0, null, 1) + '\n');
console.log(`${Object.keys(out).length} files, ${Object.values(out).reduce((n, h) => n + h.length, 0)} places; new: ${news.join(', ') || 'none'}`);
