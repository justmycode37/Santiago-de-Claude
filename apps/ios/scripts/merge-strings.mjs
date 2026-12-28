// Settles a merge conflict in the app's texts, which every branch with a new screen has: a text is kept if either side has
// it, unless one side took it out and the other left it as it was; each language of a text likewise (both sides wrote it
// differently: ours). Run it while the merge stands, then `git add` is done for the files it settled:
//
//   git merge origin/native-ios-dev ; node apps/ios/scripts/merge-strings.mjs
//
// Afterwards `scripts/dev.sh build && node scripts/build-string-catalog.mjs` takes out what the merged code no longer has.
import { execFileSync } from 'node:child_process';
import { writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = join(dirname(fileURLToPath(import.meta.url)), '../../..');
const git = (...a) =>
  execFileSync('git', a, { cwd: root, encoding: 'utf8', maxBuffer: 1 << 28, stdio: ['ignore', 'pipe', 'ignore'] });
const stage = (n, file) => {
  try {
    return JSON.parse(git('show', `:${n}:${file}`));
  } catch {
    return null;
  }
};
const isObject = (x) => x && typeof x === 'object' && !Array.isArray(x),
  eq = (a, b) => JSON.stringify(a) === JSON.stringify(b);
let both = 0;

/** What a value becomes from the common one and both sides; `undefined`: it is not there. */
function merge(base, ours, theirs, path) {
  if (eq(ours, theirs) || eq(theirs, base)) return ours;
  if (eq(ours, base)) return theirs;
  if (ours === undefined || theirs === undefined) return ours ?? theirs; // taken out here, changed there: kept
  // (a translation is taken whole: a text and its forms for one and many are not mixed)
  if (!isObject(ours) || !isObject(theirs) || path.at(-2) === 'localizations') {
    both++;
    console.log(`both changed, ours kept: ${path.join(' › ')}`);
    return ours;
  }
  const out = {};
  for (const k of new Set([...Object.keys(ours), ...Object.keys(theirs)])) {
    const v = merge(isObject(base) ? base[k] : undefined, ours[k], theirs[k], [...path, k]);
    if (v !== undefined) out[k] = v;
  }
  return out;
}
const sorted = (o) => Object.entries(o).sort(([a], [b]) => (a < b ? -1 : 1));
const byKey = (list) => Object.fromEntries((list ?? []).map((e) => [e.key, e]));

for (const [file, read, write] of [
  [
    'apps/ios/Santiago/Resources/Localizable.xcstrings',
    (d) => d?.strings ?? {},
    (s) =>
      JSON.stringify({ sourceLanguage: 'en', strings: Object.fromEntries(sorted(s)), version: '1.0' }, null, 2) + '\n',
  ],
  [
    'apps/ios/Santiago/Resources/Data/Strings/app-strings.json',
    byKey,
    (s) =>
      '[\n' +
      sorted(s)
        .map(([, e]) => JSON.stringify(e))
        .join(',\n') +
      '\n]\n',
  ],
]) {
  if (!git('ls-files', '-u', '--', file).trim()) continue;
  const [base, ours, theirs] = [1, 2, 3].map((n) => read(stage(n, file)));
  const merged = merge(base, ours, theirs, []);
  writeFileSync(join(root, file), write(merged));
  git('add', '--', file);
  console.log(
    `${file}: ${Object.keys(ours).length} here, ${Object.keys(theirs).length} there, ${Object.keys(merged).length} together`,
  );
}
if (both) console.log(`${both} to look at`);
