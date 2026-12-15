// Tests for src/i18n/<lang>.json, the app's own German, French and Italian (src/translate.ts asks them before Google
// Translate). Run: node tools/test_i18n.mts
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
let passed = 0, failed = 0;
function test(name: string, fn: () => void) {
  try { fn(); passed++; console.log(`  ok    ${name}`); }
  catch (e) { failed++; console.log(`  FAIL  ${name}\n        ${(e as Error).message}`); }
}
function assert(cond: unknown, msg?: string): asserts cond { if (!cond) throw new Error(msg || 'assertion failed'); }

const LANGS = ['de', 'fr', 'it'];
const dicts = Object.fromEntries(LANGS.map((l) => [l, JSON.parse(fs.readFileSync(path.join(ROOT, 'src/i18n', l + '.json'), 'utf8')) as Record<string, string>]));
const holes = (s: string) => (s.match(/\{\d+\}/g) || []).sort().join();

for (const l of LANGS) {
  const d = dicts[l];
  test(`${l}: every translation has the numbers of its English ({1}, {2}…), and is not empty`, () => {
    const bad = Object.entries(d).filter(([en, t]) => typeof t !== 'string' || !t.trim() || holes(en) !== holes(t));
    assert(!bad.length, bad.slice(0, 5).map(([en, t]) => `${en} → ${t}`).join('; '));
  });
  test(`${l}: keys are as translate.ts asks (numbers masked, no spaces around)`, () => {
    const bad = Object.keys(d).filter((en) => en !== en.trim() || /(?<![\p{L}\d{])\d+(?![\p{L}\d}])/u.test(en.replace(/\{\d+\}/g, '')));
    assert(!bad.length, bad.slice(0, 5).join('; '));
  });
}
for (const l of LANGS) test(`${l}: a key's numbers are {1}, {2}… in order, as translate.ts masks them (else it is never found)`, () => {
  const bad = Object.keys(dicts[l]).filter((en) => (en.match(/\{\d+\}/g) || []).some((x, i) => x !== `{${i + 1}}`));
  assert(!bad.length, bad.slice(0, 5).join('; '));
});
// What a place's name is written beside, as written (sheet-content.ts, live-line.ts): in the app's own words offline too
for (const l of LANGS) test(`${l}: the words a name is put beside`, () => {
  const want = ['Walk to', 'Change to', 'Arrive at', 'The way to', '{1} m to', '{1} km to'].filter((en) => !dicts[l][en]);
  assert(!want.length, want.join('; '));
});
test('de: Swiss spelling, never ß', () => {
  const bad = Object.values(dicts.de).filter((t) => t.includes('ß'));
  assert(!bad.length, bad.slice(0, 3).join('; '));
});

// The translations the test round found wrong (known bugs M3), and the Swiss transport words
const WANT: Record<string, Record<string, string>> = {
  'Arrive by': { de: 'Ankunft bis', fr: 'Arrivée avant', it: 'Arrivo entro' },
  'Leave now': { de: 'Jetzt', fr: 'Maintenant', it: 'Adesso' },
  '{1} change': { de: '{1} Umstieg', fr: '{1} correspondance', it: '{1} cambio' },
  '{1} changes': { de: '{1} Umstiege', fr: '{1} correspondances', it: '{1} cambi' },
  'Bay': { de: 'Kante', fr: 'Quai', it: 'Corsia' },
  'Change to Bay C': { de: 'Umsteigen auf Kante C', fr: 'Correspondance au quai C', it: 'Cambio alla corsia C' },
  'Maximum walk': { de: 'Maximaler Fussweg', fr: 'Trajet à pied maximal', it: 'Percorso a piedi massimo' },
  'Step-free': { de: 'Stufenlos', fr: 'Sans marches', it: 'Senza gradini' },
  'Ticket': { de: 'Billett', fr: 'Billet', it: 'Biglietto' },
  'Platform': { de: 'Gleis', fr: 'Voie', it: 'Binario' },
};
test('the words of the test round and of the Swiss transport companies', () => {
  const bad: string[] = [];
  for (const [en, by] of Object.entries(WANT)) for (const [l, t] of Object.entries(by)) if (dicts[l][en] !== t) bad.push(`${l} ${en}: ${dicts[l][en]} (want ${t})`);
  assert(!bad.length, bad.join('; '));
});
test('distances stay as written: no "{1} m" to translate ("620 mois")', () => {
  for (const l of LANGS) for (const en of ['{1} m', '{1} km', '{1} min']) assert(!dicts[l][en] || dicts[l][en] === en, `${l} ${en} → ${dicts[l][en]}`);
});

console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
