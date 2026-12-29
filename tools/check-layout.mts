// Is every file where docs/repository.md says? node tools/check-layout.mts (a part of `npm run check`).
// A branch from before the new folder layout brings its new files to the old places without a word from git: here it is said.
import fs from 'node:fs';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
const ROOT = path.dirname(import.meta.dirname),
  PAGE = 'docs/repository.md';
const files = execFileSync('git', ['ls-files', '-z'], { cwd: ROOT, maxBuffer: 1 << 26 })
  .toString()
  .split('\0')
  .filter((f) => f && fs.existsSync(path.join(ROOT, f)));
const read = (f: string) => fs.readFileSync(path.join(ROOT, f), 'utf8'),
  wrong: string[] = [];
const isThere = new Set(files.flatMap((f) => f.split('/').map((_, i, all) => all.slice(0, i + 1).join('/'))));

// 1. Nothing at the top, nor right under apps/, data/ and shared/, that the page does not name.
// (what the first column of its tables names, and the line about the top; the rest of the page speaks of old places too)
const page = read(PAGE).split(/\r?\n/),
  names = [
    ...page.filter((l) => l.startsWith('| `')).map((l) => l.split('|')[1]),
    ...page.filter((l) => l.startsWith('At the top are only')),
  ].join(' ');
const told = new Set([...names.matchAll(/`([\w./-]+?)\/?`/g)].flatMap((m) => [m[1], m[1].split('/')[0]]));
for (const f of isThere) {
  const parts = f.split('/');
  if (
    (parts.length === 1 || (parts.length === 2 && /^(apps|data|shared)$/.test(parts[0]))) &&
    !told.has(f) &&
    parts.at(-1) !== 'README.md'
  )
    wrong.push(
      `${f}: not a place of this repository (${PAGE}). From an older branch? That page says how to carry it over. New? Say there what it is.`,
    );
}
// 2. What would be left out without a word: a test nobody runs, a stylesheet nobody publishes.
for (const f of files) {
  if (/^tools\/test_[^/]*\.mts$/.test(f)) wrong.push(`${f}: npm test runs those in apps/web/tests/`);
  if (/^apps\/web\/[^/]*\.css$/.test(f)) wrong.push(`${f}: the website's stylesheets are in apps/web/styles/`);
}
// 3. The files that GitHub's checks wait for, and those .gitattributes speaks of, are there.
const matches = (glob: string) => {
  const re = new RegExp(
    `^${glob.replace(/[.+^${}()|[\]\\]/g, '\\$&').replace(/\*\*\/|\*\*|\*|\?/g, (s) => ({ '**/': '(?:.*/)?', '**': '.*', '*': '[^/]*' })[s] ?? '[^/]')}$`,
  );
  return files.some((f) => re.test(f));
};
for (const f of files.filter((f) => /^\.github\/workflows\/.*\.yml$/.test(f)))
  for (const [, inline, block] of read(f).matchAll(
    /^ +paths: *(?:&[\w-]+ *)?(?:\[(.*)\]|((?:\r?\n +(?:- .*|#.*))+))/gm,
  ))
    for (const [, , p] of (inline ?? block).matchAll(/(["'])([^"'\n]+)\1/g))
      if (!matches(p.replace(/^!/, ''))) wrong.push(`${f}: no file matches the path "${p}"`);
for (const line of read('.gitattributes').split(/\r?\n/)) {
  const p = /^([^#\s]*\/\S*)\s/.exec(line)?.[1];
  if (p && !matches(p)) wrong.push(`.gitattributes: no file matches ${p}`);
}
// 4. The links between the pages lead somewhere.
for (const f of files.filter((f) => f.endsWith('.md')))
  for (const [, to] of read(f)
    .replace(/^(`{3,})[\s\S]*?^\1/gm, '')
    .matchAll(/\]\((?![a-z][a-z0-9+.-]*:|#|<)([^)\s]+)\)/gi)) {
    const at = path.posix.join(path.posix.dirname(f), decodeURI(to.replace(/[?#].*$/, ''))).replace(/\/$/, '');
    if (at !== '.' && !isThere.has(at)) wrong.push(`${f}: a link to ${to}, which is not there`);
  }
if (wrong.length) {
  console.error(wrong.join('\n'));
  process.exit(1);
}
console.log(`${files.length} files, each where it belongs`);
