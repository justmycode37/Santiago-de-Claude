// Audit: which static English UI strings in the native Kotlin app have no German / French / Italian text?
//
//   node apps/android/tools/audit-native-i18n.mjs            report, grouped by screen (common screens first)
//   node apps/android/tools/audit-native-i18n.mjs --strict   exit 1 if any literal has no entry, or a native row is malformed,
//                                                       loses a placeholder or differs from the web dictionary
//   node apps/android/tools/audit-native-i18n.mjs --json     machine-readable output
//
// Sources of translations, in the order the app applies them (first match wins in the app; here: covered if any has it):
//   1. shared/i18n/{de,fr,it}.json                         web dictionaries (the APK ships these and they take precedence)
//   2. i18n/TranslationAssets.kt SUPPLEMENTARY_OFFLINE_WORDS hand-written supplement
//   3. i18n/NativeStrings*.kt                            `English || de || fr || it` lines (this audit also checks them)
// Literals come from the same extractor that builds assets/translation-keys.json, so the audit and the allowlist agree.
// Local, deterministic, no network.
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { extractKotlinLiteralsFromSources } from './translation-keys.mjs';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../../..');
const kotlinRoot = path.join(root, 'apps/android/app/src/main/kotlin');
const i18nDir = path.join(kotlinRoot, 'app/omniroute/santiago/i18n');
const LANGS = ['de', 'fr', 'it'];
const args = new Set(process.argv.slice(2));

// Screens users meet first; everything else follows alphabetically.
const PRIORITY = [
  'ui/',
  'Santiago.kt',
  'Planner.kt',
  'SystemActions.kt',
  'NativeActivity.kt',
  'search/',
  'journeys/',
  'board/',
  'tracking/',
  'stations/',
  'indoor/',
  'camera/',
  'fares/',
  'community/',
  'hiking/',
  'sports/',
];

const walk = (dir, out = []) => {
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) walk(full, out);
    else if (entry.name.endsWith('.kt')) out.push(full);
  }
  return out;
};
// Names that `tr(...)` passes through but that read the same in every language: operators, stops and lines in the
// demo. They are never added to a native table (no translation noise); the audit does not count them as missing.
const KEEP_AS_IS = new Set(['OeBB', 'RhB', 'Bern, Bahnhof', 'Hirschengraben', 'Tram 9', 'Santiago']);

const rel = (file) => path.relative(path.join(kotlinRoot, 'app/omniroute/santiago'), file).replaceAll('\\', '/');
const placeholders = (text) => (text.match(/\{\d+\}/g) || []).sort().join('');

// 1. Web dictionaries.
const dictionaries = Object.fromEntries(LANGS.map((lang) => [lang, new Map()]));
for (const lang of LANGS) {
  const file = path.join(root, 'shared/i18n', lang + '.json');
  if (!fs.existsSync(file)) continue;
  for (const [key, value] of Object.entries(JSON.parse(fs.readFileSync(file, 'utf8'))))
    dictionaries[lang].set(key, String(value));
}

// 2. Supplement: `"English" to "Text"` pairs inside each language block of SUPPLEMENTARY_OFFLINE_WORDS.
const assetsSource = fs.readFileSync(path.join(i18nDir, 'TranslationAssets.kt'), 'utf8');
const supplementStart = assetsSource.indexOf('SUPPLEMENTARY_OFFLINE_WORDS');
if (supplementStart >= 0) {
  const body = assetsSource.slice(supplementStart);
  const blocks = [...body.matchAll(/"(de|fr|it)"\s+to\s+mapOf\(/g)];
  blocks.forEach((match, index) => {
    const end = index + 1 < blocks.length ? blocks[index + 1].index : body.indexOf('internal object TranslationAssets');
    const block = body.slice(match.index, end > 0 ? end : undefined);
    for (const pair of block.matchAll(/"((?:[^"\\]|\\.)*)"\s+to\s*\n?\s*"((?:[^"\\]|\\.)*)"/g)) {
      dictionaries[match[1]].set(pair[1].replaceAll('\\"', '"'), pair[2].replaceAll('\\"', '"'));
    }
  });
}

// 3. Native tables, with their own consistency checks.
const problems = [];
const nativeKeys = new Set();
for (const file of fs.readdirSync(i18nDir).filter((name) => /^NativeStrings.*\.kt$/.test(name))) {
  const lines = fs.readFileSync(path.join(i18nDir, file), 'utf8').split(/\r?\n/);
  let table = false;
  lines.forEach((raw, index) => {
    const line = raw.trim();
    if (raw.split('"""').length % 2 === 0) table = !table;
    if (!line.includes(' || ') || line.startsWith('*')) return;
    if (!table) {
      problems.push(file + ':' + (index + 1) + ' outside the tables: ' + line.slice(0, 80));
      return;
    }
    const cells = line.split(' || ').map((cell) => cell.trim());
    const where = file + ':' + (index + 1);
    if (cells.length !== 4 || cells.some((cell) => !cell)) {
      problems.push(where + ' malformed: ' + line.slice(0, 80));
      return;
    }
    const [english, ...translated] = cells;
    if (/(?<![\p{L}\d{])\d+(?![\p{L}\d}])/u.test(english))
      problems.push(where + ' use a numbered placeholder instead of a literal number: ' + english);
    if (nativeKeys.has(english)) problems.push(where + ' duplicate key: ' + english);
    nativeKeys.add(english);
    LANGS.forEach((lang, i) => {
      if (placeholders(english) !== placeholders(translated[i]))
        problems.push(where + ' placeholder mismatch (' + lang + '): ' + english);
      if (lang === 'de' && /ß/.test(translated[i]))
        problems.push(where + ' uses ß (Swiss German writes ss): ' + english);
      // The web dictionary replaces a native entry once it has loaded: a different text would change on screen.
      if (dictionaries[lang].has(english) && dictionaries[lang].get(english) !== translated[i]) {
        problems.push(where + ' differs from the web dictionary (' + lang + '): ' + english);
      }
      if (!dictionaries[lang].has(english)) dictionaries[lang].set(english, translated[i]);
    });
  });
}

// Literals from the Kotlin sources (everything but the i18n package itself).
// Wrappers (`DockItem(icon, "Resume")`) and translated enum fields are derived across all sources, as for the allowlist.
const literalFiles = new Map();
const sourceFiles = walk(kotlinRoot).filter((file) => !file.startsWith(i18nDir));
const perFile = extractKotlinLiteralsFromSources(sourceFiles.map((file) => fs.readFileSync(file, 'utf8')));
sourceFiles.forEach((file, index) => {
  for (const literal of perFile[index]) {
    if (KEEP_AS_IS.has(literal)) continue;
    if (!literalFiles.has(literal)) literalFiles.set(literal, new Set());
    literalFiles.get(literal).add(rel(file));
  }
});

// A literal is covered by an exact entry or by its number-masked template (`In 40 m` -> `In {1} m`).
// Numbered like TranslateRules.maskNumbers: `Step 2 of 7` -> `Step {1} of {2}`.
const mask = (text) => {
  let n = 0;
  return text.replace(/(?<![\p{L}\d{])\d+(?:[.,:'’]\d+)*(?![\p{L}\d}])/gu, () => '{' + ++n + '}');
};
const covered = (lang, key) => dictionaries[lang].has(key) || dictionaries[lang].has(mask(key));

const priorityOf = (file) => {
  const index = PRIORITY.findIndex((prefix) => file.startsWith(prefix));
  return index < 0 ? PRIORITY.length : index;
};
const missing = Object.fromEntries(LANGS.map((lang) => [lang, []]));
for (const [literal, files] of literalFiles) {
  const first = [...files].sort((a, b) => priorityOf(a) - priorityOf(b) || a.localeCompare(b))[0];
  for (const lang of LANGS) if (!covered(lang, literal)) missing[lang].push({ literal, file: first });
}

const total = literalFiles.size;
const summary = {
  literals: total,
  nativeEntries: nativeKeys.size,
  covered: Object.fromEntries(LANGS.map((lang) => [lang, total - missing[lang].length])),
  coveragePercent: Object.fromEntries(
    LANGS.map((lang) => [lang, Math.round((1000 * (total - missing[lang].length)) / total) / 10]),
  ),
  problems,
};

if (args.has('--json')) {
  console.log(JSON.stringify({ summary, missing }, null, 2));
} else {
  console.log('Native static UI literals: ' + total + ', native table entries: ' + nativeKeys.size);
  for (const lang of LANGS)
    console.log(
      '  ' +
        lang +
        ': ' +
        summary.covered[lang] +
        '/' +
        total +
        ' covered (' +
        summary.coveragePercent[lang] +
        '%), ' +
        missing[lang].length +
        ' missing',
    );
  const byFile = new Map();
  for (const { literal, file } of missing.de) {
    if (!byFile.has(file)) byFile.set(file, []);
    byFile.get(file).push(literal);
  }
  const files = [...byFile.keys()].sort((a, b) => priorityOf(a) - priorityOf(b) || a.localeCompare(b));
  if (files.length) console.log('\nMissing in German (common screens first):');
  for (const file of files) {
    console.log('\n## ' + file + ' (' + byFile.get(file).length + ')');
    for (const literal of byFile.get(file)) console.log('  ' + JSON.stringify(literal));
  }
  if (problems.length) console.log('\nProblems:\n  ' + problems.join('\n  '));
}
if (args.has('--strict') && (problems.length || LANGS.some((lang) => missing[lang].length))) process.exit(1);
