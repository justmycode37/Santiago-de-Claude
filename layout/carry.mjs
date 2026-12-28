// Takes the move of the folders into a branch from before it: node layout/carry.mjs <checkout of the branch, everything committed>
// First the last `next` before the move is merged as any other; then every file the branch changed is moved, its paths are rewritten and it is merged
// with what the move made of it; everything else is taken as `next` has it. The commit is a merge with the move, so what follows is an ordinary `git merge origin/next`.
// All of it is worked out before anything is written, and only files that are in the branch are committed: never what merely lies there.
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { execFileSync, spawnSync } from 'node:child_process';
import { moved } from './map.mjs';
import { rewriter } from './rewrite.mjs';
import { TEXT, isGenerated } from './patches.mjs';
const [target = '.', ...opts] = process.argv.slice(2), ROOT = path.resolve(target), opt = (n) => (opts.includes(n) ? opts[opts.indexOf(n) + 1] : '');
const run = (input, ...a) => execFileSync('git', ['-c', 'core.longpaths=true', '-c', 'core.safecrlf=false', ...a], { cwd: ROOT, input, maxBuffer: 1 << 28, stdio: ['pipe', 'pipe', input === undefined ? 'ignore' : 'inherit'] });
const git = (...a) => run(undefined, ...a), out = (...a) => git(...a).toString().trim(), stop = (s) => { console.error(s); process.exit(1); };
const next = opt('--next') || 'origin/next', find = (n) => out('log', next, '-1', '--format=%H', `--grep=^New folder layout, ${n} of 4`);
const last = find(4), first = find(1);
if (!last || !first) stop(`${next} has not moved yet (git fetch origin?)`);
const before = out('rev-parse', `${first}^`);
if (out('status', '--porcelain')) stop('Commit everything first.');
if (spawnSync('git', ['merge-base', '--is-ancestor', last, 'HEAD'], { cwd: ROOT }).status === 0) stop('This branch has the new layout already.');
if (spawnSync('git', ['-c', 'core.longpaths=true', 'merge', '--no-edit', before], { cwd: ROOT, stdio: 'inherit' }).status !== 0)
  stop('\nThese conflicts are the ordinary ones, with `next` as it was before the move. Solve and commit them, then run this again.');

// ---- what is to be done, file by file ----
const list = (ref) => out('ls-tree', '-r', '-z', '--name-only', ref).split('\0').filter(Boolean);
const rw = rewriter([...new Set([...list(before), ...list('HEAD')])], before), there = new Set(list(last));
const read = (ref, f) => { try { return git('show', `${ref}:${f}`); } catch { return null; } };
const changes = out('diff', '--no-renames', '--name-status', '-z', before, 'HEAD', '--', ':!layout').split('\0').filter(Boolean), unknown = [], archive = [], work = [];
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'carry-'));
for (let i = 0; i < changes.length; i += 2) {
  const [how, f] = [changes[i], changes[i + 1]];
  let to;
  try { to = moved(f); } catch { to = f; unknown.push(f); }
  if (to === null) { archive.push(f); continue; }
  const isText = TEXT.test(f) && !isGenerated(to), say = (b) => b && (isText ? Buffer.from(rw.text(f, b.toString('utf8').replaceAll('\r\n', '\n'))) : b);
  const base = how === 'A' ? null : say(read(before, f)), mine = how === 'D' ? null : say(read('HEAD', f)), theirs = there.has(to) ? read(last, to) : null;
  if (how !== 'A' && !base) stop(`${f}: cannot be read as it was before`);
  if (how !== 'D' && !mine) stop(`${f}: cannot be read`);
  const w = { to, base, mine, theirs, made: mine, conflict: '', x: how !== 'D' && out('ls-tree', 'HEAD', '--', f).startsWith('100755') };
  if (!mine) { if (theirs && !base.equals(theirs)) Object.assign(w, { made: theirs, conflict: 'deleted in this branch, changed by the move: it is there again' }); }
  else if (base && theirs && !base.equals(theirs)) {
    if (!isText) w.conflict = "not a text: the branch's is there now";
    else {
      const [a, b, c] = [['branch', mine], ['base', base], ['next', theirs]].map(([n, s]) => { const p = path.join(tmp, n); fs.writeFileSync(p, s); return p; });
      const m = spawnSync('git', ['merge-file', '-p', '-L', 'this branch', '-L', 'before', '-L', 'the new layout', a, b, c], { maxBuffer: 1 << 28 });
      if (m.error || m.status === null || m.status < 0 || m.status > 127) stop(`${to}: git merge-file failed: ${m.error ?? m.stderr}`);
      w.made = m.stdout;
      if (m.status) w.conflict = 'search for <<<<<<<';
    }
  } else if (theirs && !base && !theirs.equals(mine)) w.conflict = "both have made it: the branch's is there now";
  work.push(w);
}
fs.rmSync(tmp, { recursive: true, force: true });
const twice = work.filter((w, i) => w.made && work.some((o, j) => j !== i && o.made && o.to === w.to)).map((w) => w.to);
if (twice.length) stop(`Nothing moved yet. Two files of this branch would land in one place; rename one of them first:\n  ${[...new Set(twice)].join('\n  ')}`);
if (archive.length && !opts.includes('--leave-archive'))
  stop(`Nothing moved yet. This branch changes files of the archive, which is not in the tree any more:\n  ${archive.join('\n  ')}\nNeeded? Put them in another folder first and commit that. Otherwise --leave-archive: they stay in the history of this branch only (${out('rev-parse', '--short', 'HEAD')}).`);

// ---- done ----
const at = (f) => path.join(ROOT, f), conflicts = work.filter((w) => w.conflict);
const known = new Set(list('HEAD')), inTheWay = [...new Set([...there, ...work.filter((w) => w.made).map((w) => w.to)])].filter((f) => !known.has(f) && fs.existsSync(at(f)));
if (inTheWay.length) stop(`Nothing moved yet. Files that git does not know lie where the new layout has its own; move them away:\n  ${inTheWay.slice(0, 20).join('\n  ')}`);
git('read-tree', '-u', '--reset', last);
for (const { to, made } of work) {
  if (!made) { fs.rmSync(at(to), { force: true }); continue; }
  fs.mkdirSync(path.dirname(at(to)), { recursive: true });
  fs.writeFileSync(at(to), made);
}
run(work.map((w) => w.to + '\0').join(''), 'update-index', '--add', '--remove', '-z', '--stdin');
for (const { to, x } of work) if (x) git('update-index', '--chmod=+x', '--', to);
// (a file that needs a look is unmerged for git too, as after any merge: it is not committed before someone said git add)
const blob = (b) => run(b, 'hash-object', '-w', '--stdin').toString().trim();
if (conflicts.length) run(conflicts.flatMap(({ to, base, mine, theirs, x }) => [`0 ${'0'.repeat(40)}\t${to}\0`,
  ...[base, mine, theirs].map((b, i) => (b ? `${x ? 100755 : 100644} ${blob(b)} ${i + 1}\t${to}\0` : ''))]).join(''), 'update-index', '-z', '--index-info');
if (unknown.length) console.log(`No place is known for these; they stay where they were (docs/repository.md):\n  ${unknown.join('\n  ')}`);
fs.writeFileSync(path.resolve(ROOT, out('rev-parse', '--git-path', 'MERGE_HEAD')), last + '\n');
fs.writeFileSync(path.resolve(ROOT, out('rev-parse', '--git-path', 'MERGE_MSG')), 'Take in the new folder layout\n');
if (conflicts.length) stop(`Moved, but these need a look, then git add and git commit:\n  ${conflicts.map((w) => `${w.to} (${w.conflict})`).join('\n  ')}`);
git('commit', '-q', '--no-edit', '--no-verify');
console.log(`${work.length} files of this branch are in their new places: ${out('log', '-1', '--format=%h %s')}\nNow: node <…>/layout/local.mjs . (moves what git does not know), npm run check && npm test, and git merge ${next}.`);
