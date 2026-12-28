// After the move, in a checkout that was there before it: what git does not know (built programs, the engine's data, node_modules) still lies in the
// old folders. This moves it beside the files it belongs to: node layout/local.mjs <checkout> [--dry]. Nothing is overwritten or deleted.
import fs from 'node:fs';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { MOVES } from './map.mjs';
const ROOT = path.resolve(process.argv[2] ?? '.'), dry = process.argv.includes('--dry'), at = (f) => path.join(ROOT, f);
if (!fs.existsSync(at('apps/web/src'))) { console.error('This checkout does not have the new layout.'); process.exit(1); }
const tracked = new Set(execFileSync('git', ['ls-files', '-z'], { cwd: ROOT, maxBuffer: 1 << 28 }).toString().split('\0').flatMap((f) => f.split('/').map((_, i, all) => all.slice(0, i + 1).join('/'))));
const table = [['dist/', 'apps/web/dist/'], ['config.js', 'apps/web/config.js'], ...MOVES.filter(([a, b]) => typeof a === 'string' && b && a !== b && !/^(tools|scripts|data)\//.test(a))];
const goal = (f) => { const hit = table.find(([a]) => (a.endsWith('/') ? (f + '/').startsWith(a) : a === f)); return hit && (hit[1] + f.slice(hit[0].length)).replace(/\/$/, ''); };
let n = 0, left = 0;
function take(f) {
  const to = goal(f), isDir = fs.lstatSync(at(f)).isDirectory();
  // (a linked folder at the goal, such as node_modules of another checkout, is not ours to fill)
  if (to && fs.lstatSync(at(to), { throwIfNoEntry: false })?.isSymbolicLink()) { console.log(`stays: ${f} (${to} is a link)`); left++; return; }
  // (a folder that holds folders with other goals is gone through: kante/engine in kante)
  if (to && !tracked.has(f) && !fs.existsSync(at(to)) && !table.some(([a]) => a.startsWith(f + '/') && a !== f + '/')) {
    console.log(`${f} → ${to}`);
    n++;
    if (!dry) { fs.mkdirSync(path.dirname(at(to)), { recursive: true }); fs.renameSync(at(f), at(to)); }
  } else if (isDir) {
    for (const e of fs.readdirSync(at(f))) take(`${f}/${e}`);
    if (!dry && !tracked.has(f) && !fs.readdirSync(at(f)).length) fs.rmdirSync(at(f));
  } else if (!tracked.has(f)) { console.log(`stays: ${f}${to ? ` (${to} is there already)` : ''}`); left++; }
}
for (const top of new Set(table.map(([a]) => a.split('/')[0]))) if (fs.existsSync(at(top)) && !tracked.has(top)) take(top);
console.log(`${n} moved${dry ? ' (only said, --dry)' : ''}${left ? `, ${left} left where they were` : ''}`);
