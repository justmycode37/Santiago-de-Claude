// Verifies that every localized UI key referenced via `.t("...")` in apps/ios/Santiago/
// exists in shared/i18n/{de,fr,it}.json with matching {1}/{2} placeholders.
import { readFileSync, readdirSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = join(dirname(fileURLToPath(import.meta.url)), '../../..');
const swiftRoot = join(root, 'apps/ios/Santiago');
const langs = ['de', 'fr', 'it'];
const catalogs = Object.fromEntries(
  langs.map((l) => [l, JSON.parse(readFileSync(join(root, 'shared/i18n', `${l}.json`), 'utf8'))]),
);

const placeholders = (text) =>
  [...text.matchAll(/\{\d+\}/g)]
    .map((m) => m[0])
    .sort()
    .join(',');

const files = readdirSync(swiftRoot, { recursive: true, encoding: 'utf8' })
  .filter((f) => f.endsWith('.swift') && !f.includes('Generated'))
  .sort();

const keys = new Map();
const callPattern = /\bt\(\s*"((?:[^"\\]|\\.)*)"/g;
for (const rel of files) {
  const src = readFileSync(join(swiftRoot, rel), 'utf8').replaceAll('\r\n', '\n');
  for (const match of src.matchAll(callPattern)) {
    const key = match[1].replaceAll('\\"', '"');
    const line = src.slice(0, match.index).split('\n').length;
    if (!keys.has(key)) keys.set(key, `${rel.replaceAll('\\', '/')}:${line}`);
  }
}

const errors = [];
for (const [key, loc] of keys) {
  const expected = placeholders(key);
  for (const lang of langs) {
    const translated = catalogs[lang][key];
    if (!translated) {
      errors.push(`${lang} missing: ${JSON.stringify(key)} (${loc})`);
    } else if (placeholders(translated) !== expected) {
      errors.push(`${lang} placeholders mismatch: ${JSON.stringify(key)} -> ${JSON.stringify(translated)} (${loc})`);
    }
  }
}

for (const err of errors) console.error(err);
console.log(`Checked ${keys.size} iOS UI keys across ${files.length} Swift files: ${errors.length} errors`);
if (errors.length > 0) process.exit(1);
