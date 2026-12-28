// Takes the move of the folders into a branch from before it: node layout/carry.mjs <checkout of the branch, everything committed>
// First the last `next` before the move is merged as any other; then every file the branch changed is moved, its paths are rewritten and it is merged
// with what the move made of it; everything else is taken as `next` has it. The commit is a merge with the move, so what follows is an ordinary `git merge origin/next`.
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { execFileSync, spawnSync } from 'node:child_process';
import { moved } from './map.mjs';
import { rewriter } from './rewrite.mjs';
import { TEXT, isGenerated } from './patches.mjs';
const [target = '.', ...opts] = process.argv.slice(2), ROOT = path.resolve(target), opt = (n) => (opts.includes(n) ? opts[opts.indexOf(n) + 1] : '');
const git = (...a) => execFileSync('git', ['-c', 'core.longpaths=true', '-c', 'core.safecrlf=false', ...a], { cwd: ROOT, maxBuffer: 1 << 28 });
const out = (...a) => git(...a).toString().trim(), stop = (s) => { console.error(s); process.exit(1); };
const next = opt('--next') || 'origin/next', find = (n) => out('log', next, '-1', '--format=%H', `--grep=^New folder layout, ${n} of 4`);
const last = find(4), first = find(1);
if (!last || !first) stop(`${next} has not moved yet (git fetch origin?)`);
const before = out('rev-parse', `${first}^`);
if (out('status', '--porcelain')) stop('Commit everything first.');
if (spawnSync('git', ['merge-base', '--is-ancestor', last, 'HEAD'], { cwd: ROOT }).status === 0) stop('This branch has the new layout already.');
if (spawnSync('git', ['-c', 'core.longpaths=true', 'merge', '--no-edit', before], { cwd: ROOT, stdio: 'inherit' }).status !== 0)
  stop('\nThese conflicts are the ordinary ones, with `next` as it was before the move. Solve and commit them, then run this again.');

const list = (ref) => out('ls-tree', '-r', '-z', '--name-only', ref).split('\0').filter(Boolean);
const rw = rewriter([...new Set([...list(before), ...list('HEAD')])]), there = new Set(list(last));
const read = (ref, f) => { try { return git('show', `${ref}:${f}`); } catch { return null; } };
const changes = out('diff', '--no-renames', '--name-status', '-z', before, 'HEAD', '--', ':!layout').split('\0').filter(Boolean), conflicts = [], unknown = [], work = [];
for (let i = 0; i < changes.length; i += 2) {
  const [how, f] = [changes[i], changes[i + 1]];
  let to;
  try { to = moved(f); } catch { to = f; unknown.push(f); }
  if (to === null) { unknown.push(`${f} (the archive is out of the tree)`); continue; }
  const isText = TEXT.test(f) && !isGenerated(to), say = (b) => (isText ? Buffer.from(rw.text(f, b.toString('utf8').replaceAll('\r\n', '\n'))) : b);
  work.push({ how, f, to, isText, say, mine: how === 'D' ? null : read('HEAD', f), base: how === 'A' ? null : read(before, f), mode: how === 'D' ? '' : out('ls-tree', 'HEAD', '--', f).slice(0, 6) });
}
const head = out('rev-parse', 'HEAD'), tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'carry-'));
git('read-tree', '-u', '--reset', last);
for (const { how, f, to, isText, say, mine, base } of work) {
  const file = path.join(ROOT, to);
  if (how === 'D') { if (there.has(to)) fs.rmSync(file, { force: true }); continue; }
  fs.mkdirSync(path.dirname(file), { recursive: true });
  const theirs = there.has(to) ? read(last, to) : null;
  let made = say(mine);
  if (theirs && base && !say(base).equals(theirs)) {
    if (!isText) conflicts.push(`${to} (not a text: the branch's is there now)`);
    else {
      const [a, b, c] = [['branch', made], ['base', say(base)], ['next', theirs]].map(([n, s]) => { const p = path.join(tmp, n); fs.writeFileSync(p, s); return p; });
      const m = spawnSync('git', ['merge-file', '-p', '-L', 'this branch', '-L', 'before', '-L', 'the new layout', a, b, c], { maxBuffer: 1 << 28 });
      if (m.status !== 0) conflicts.push(to);
      made = m.stdout;
    }
  } else if (theirs && !base && !theirs.equals(made)) conflicts.push(`${to} (both have made it: the branch's is there now)`);
  fs.writeFileSync(file, made);
}
fs.rmSync(tmp, { recursive: true, force: true });
git('add', '-A');
for (const { to, mode } of work) if (mode === '100755') git('update-index', '--chmod=+x', '--', to);
if (unknown.length) console.log(`No place is known for these; they stay where they were (docs/repository.md):\n  ${unknown.join('\n  ')}`);
git('update-ref', '--no-deref', 'HEAD', head);
fs.writeFileSync(path.resolve(ROOT, out('rev-parse', '--git-path', 'MERGE_HEAD')), last + '\n');
fs.writeFileSync(path.resolve(ROOT, out('rev-parse', '--git-path', 'MERGE_MSG')), 'Take in the new folder layout\n');
if (conflicts.length) stop(`Moved, but these need a look (search for <<<<<<<), then git add and git commit:\n  ${conflicts.join('\n  ')}`);
git('commit', '-q', '--no-edit', '--no-verify');
console.log(`${work.length} files of this branch are in their new places: ${out('log', '-1', '--format=%h %s')}\nNow: npm run check && npm test, and git merge ${next}.`);
