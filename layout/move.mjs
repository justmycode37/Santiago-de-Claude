// The new folder layout, as a script that can be run again on any newer `next`:
//   node layout/move.mjs <a clean checkout of next, on a branch of its own> [--no-commit] [--practice] [--report file]
// Four commits: the moves alone (so that git sees every rename), the paths written in files, the archive out of the tree, the README and docs/repository.md.
// It stops when something is new that it does not know: a file the table (map.mjs) has no place for, or a text a patch (patches.mjs) no longer finds.
import fs from 'node:fs';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { moved } from './map.mjs';
import { ARCHIVE_AT, rewriter } from './rewrite.mjs';
import { NEWS, PATCHES, TEXT, WAS, hash, isDoc, isGenerated, newText, patch } from './patches.mjs';
const [target, ...opts] = process.argv.slice(2);
if (!target) { console.error('node layout/move.mjs <checkout of next> [--no-commit] [--report file]'); process.exit(2); }
const HERE = path.dirname(import.meta.dirname), ROOT = path.resolve(target), at = (f) => path.join(ROOT, f), noCommit = opts.includes('--no-commit'), practice = opts.includes('--practice'), report = opts.includes('--report') ? opts[opts.indexOf('--report') + 1] : '';
const git = (...a) => execFileSync('git', ['-c', 'core.longpaths=true', '-c', 'core.safecrlf=false', ...a], { cwd: ROOT, maxBuffer: 1 << 28 }).toString();
const list = () => git('ls-files', '-z').split('\0').filter(Boolean);
const say = (s) => console.log(s);
// (only what git knows, and the files this script writes: never what merely lies in the checkout, such as the engine's data and its keys)
const stage = () => { git('add', '-u'); const made = NEWS.filter((t) => fs.existsSync(at(t)) && !now0.has(t)); if (made.length) git('add', '--', ...made); };
let now0 = new Set();
const commit = (title, body) => {
  if (noCommit) return;
  stage();
  if (!git('diff', '--cached', '--name-only').trim()) return;
  git('commit', '-q', '--no-verify', '-m', title, '-m', `${body}\n\nCo-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>`);
  say(`committed: ${git('log', '-1', '--format=%h %s').trim()}`);
};
if (fs.realpathSync(ROOT) === fs.realpathSync(HERE)) throw new Error('not in the checkout this script is in: it takes layout/ out of the tree. Use another worktree');
if (git('status', '--porcelain').trim()) throw new Error('the checkout is not clean');
/** Whether it stays in the tree. */
const moved0 = (f) => !/^(archive|layout)\//.test(f);
const old = list(), start = git('rev-parse', 'HEAD').trim();
if (!old.some((f) => f.startsWith('kante/'))) throw new Error('this tree has moved already');
if (git('diff', '--name-only', ARCHIVE_AT, start, '--', 'archive').trim()) throw new Error(`archive/ has changed since ${ARCHIVE_AT.slice(0, 9)}, the commit the pages name for it: put a newer one in rewrite.mjs and new/docs/repository.md`);

// (an open branch is carried over with the script of that commit: it has to be this one)
if (!practice && execFileSync('git', ['status', '--porcelain', '--', 'layout'], { cwd: HERE }).toString().trim() + git('rev-parse', `${start}:layout`).trim() !== execFileSync('git', ['rev-parse', 'HEAD:layout'], { cwd: HERE }).toString().trim())
  throw new Error('the layout/ in that checkout is not this one: commit it here and merge it there first');

// ---- 1. the moves ----
const plan = old.map((f) => [f, moved(f)]), goal = new Set(plan.map(([, t]) => t).filter(Boolean));
if (goal.size !== plan.filter(([, t]) => t).length) throw new Error('two files would land in one place');
// Whole folders in one go where all of a folder goes to one place; what git does not track in it (node_modules, builds) comes along.
const byDir = new Map();
for (const [f, t] of plan) for (let d = path.posix.dirname(f); d !== '.'; d = path.posix.dirname(d)) {
  const rest = f.slice(d.length), to = t?.endsWith(rest) ? t.slice(0, -rest.length) : undefined;
  byDir.set(d, byDir.has(d) && byDir.get(d) !== to ? undefined : to);
}
const steps = [], done = (f) => steps.some(([d]) => f === d || f.startsWith(d + '/'));
for (const d of [...byDir.keys()].sort((a, b) => a.length - b.length)) if (byDir.get(d) && byDir.get(d) !== d && !done(d)) steps.push([d, byDir.get(d)]);
for (const [f, t] of plan) if (t && t !== f && !done(f)) steps.push([f, t]);
// (a folder that takes the name of one that is still there waits for it: data/bridges is not in the way of data/)
for (const [from, to] of steps) {
  fs.mkdirSync(path.dirname(at(to)), { recursive: true });
  if (fs.existsSync(at(to))) for (const e of git('ls-files', '-z', '--', from).split('\0').filter(Boolean)) {
    const t = to + e.slice(from.length);
    fs.mkdirSync(path.dirname(at(t)), { recursive: true });
    git('mv', e, t);
  } else git('mv', from, to);
}
const now = new Set(list().filter((f) => moved0(f)));
const lost = [...goal].filter((f) => !now.has(f)), extra = [...now].filter((f) => !goal.has(f));
if (lost.length || extra.length) throw new Error(`the moves are not the table's: ${[...lost, ...extra].slice(0, 5)}`);
now0 = now;
say(`${steps.length} moves, ${plan.filter(([f, t]) => t && t !== f).length} files in a new place`);
// (what git has to do with a file's line ends goes with the file: without it the moved files would count as changed on Windows)
const rw = rewriter(old), attributes = fs.readFileSync(at('.gitattributes'), 'utf8');
fs.writeFileSync(at('.gitattributes'), rw.text('.gitattributes', attributes));
commit('New folder layout, 1 of 4: the moves alone', `Every file in its new place, nothing inside any of them changed (but the paths in .gitattributes, which says what git does with their line ends), so that git follows the history across the move (git log --follow, git blame).\nMade by layout/move.mjs from ${start.slice(0, 9)}; this commit alone does not build: the paths follow in the next one.`);

// ---- 2. the paths ----
const changed = new Set(), notes = [];
/** Changes a file's text, with the line ends it has. */
const edit = (t, change) => {
  const raw = fs.readFileSync(at(t), 'utf8');
  if (raw.includes('\0') || raw.includes('\ufffd')) return;
  const crlf = raw.includes('\r\n'), was = crlf ? raw.replaceAll('\r\n', '\n') : raw, is = change(was);
  if (is !== was) { fs.writeFileSync(at(t), crlf ? is.replaceAll('\n', '\r\n') : is); changed.add(t); }
};
// (a heading with a path in it has another anchor afterwards: the links to it follow)
const slug = (h) => h.replace(/`/g, '').replace(/\[([^\]]*)\]\([^)]*\)/g, '$1').trim().toLowerCase().replace(/[^\p{L}\p{N}\s_-]/gu, '').replace(/ /g, '-');
const heads = (s) => [...s.matchAll(/^#{1,6} (.*)$/gm)].map((h) => slug(h[1])), anchors = new Map(), texts = plan.filter(([f, t]) => t && t !== '.gitattributes' && TEXT.test(f) && !isGenerated(t));
for (const [f, t] of texts) edit(t, (s) => {
  const is = rw.text(f, s, (a, b) => notes.push(`${t}\t${a}\t${b}`));
  if (t.endsWith('.md')) { const now = heads(is); heads(s).forEach((h, i) => { if (h !== now[i]) anchors.set(`${path.posix.basename(t)}#${h}`, now[i]); }); }
  return is;
});
for (const [, t] of texts) edit(t, (s) => s.replace(/([\w-]+\.md)?#([\w-]{8,})/g, (all, file, h) => { const now = anchors.get(`${file ?? path.posix.basename(t)}#${h}`); return now ? `${file ?? ''}#${now}` : all; }));
if (practice) { // (for keep.mjs: what the rules alone make)
  stage();
  git('update-ref', 'refs/layout/rules', git('commit-tree', git('write-tree').trim(), '-m', 'rules').trim());
}
const wrong = [], handMade = new Set();
const handWork = (docs) => {
  for (const t of Object.keys(PATCHES)) if (isDoc(t) === docs) {
    if (!fs.existsSync(at(t))) { wrong.push(`${t} is not there any more`); continue; }
    edit(t, (s) => { const [is, bad] = patch(t, s); wrong.push(...bad); return is; });
  }
  for (const t of NEWS) if (isDoc(t) === docs) {
    if (!WAS[t] && fs.existsSync(at(t)) && !handMade.has(t)) { wrong.push(`${t} is there already: bring the two together`); continue; }
    handMade.add(t);
    if (WAS[t] && WAS[t] !== hash(fs.readFileSync(at(t), 'utf8'))) wrong.push(`${t} is written anew as a whole, but what it was has changed: bring that over`);
    fs.mkdirSync(path.dirname(at(t)), { recursive: true }); fs.writeFileSync(at(t), newText(t).replaceAll('@BEFORE@', start.slice(0, 9))); }
  if (wrong.length && !practice) throw new Error(`${wrong.join('\n\n')}\n(look at what changed there, edit it in a practice tree, then keep.mjs)`);
};
handWork(false);
if (report) fs.writeFileSync(report, notes.join('\n'));
say(`${changed.size} files changed, ${notes.length} paths by rule, ${Object.values(PATCHES).flat().length} places by hand, ${NEWS.length} new files`);
commit('New folder layout, 2 of 4: the paths', 'What names a file or folder of the repository names it where it is now. The website is built from the new folders and publishes the same files under the same addresses.');

// ---- 3. the archive ----
if (old.some((f) => !moved0(f))) {
  git('rm', '-r', '-q', '--ignore-unmatch', 'archive', 'layout');
  commit('New folder layout, 3 of 4: the archive out of the tree', `Nothing reads it. It stays in the history: git show ${ARCHIVE_AT.slice(0, 9)}:archive/README.md. The script that made this move goes with it, for the same reason: an open branch still needs it once. docs/repository.md says how to get both.`);
}
// ---- 4. README and the page about the layout ----
handWork(true);
commit('New folder layout, 4 of 4: a short README, and one page about what lives where', 'The lists of features and of data builders move from the README to docs/features.md and data/README.md.');

if (wrong.length) { console.error(`\n${wrong.length} places by hand no longer fit:\n\n${wrong.join('\n\n')}`); process.exitCode = 1; }
