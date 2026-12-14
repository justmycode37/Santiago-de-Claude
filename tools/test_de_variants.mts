// Tests for src/i18n/de-variants.ts: German for Germany and Austria as a table of differences over the app's Swiss
// German. Offline. `--dump de-DE` prints every string of de.json the variant changes (to read the table's effect).
//
//   node tools/test_de_variants.mts [--dump de-DE|de-AT]
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { germanFor, germanOfTag, stopWord, stopWordsIn, GOOGLE_FIXES } from '../src/i18n/de-variants.ts';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const de = JSON.parse(fs.readFileSync(path.join(ROOT, 'src/i18n/de.json'), 'utf8')) as Record<string, string>;
const dump = process.argv.indexOf('--dump');
if (dump > 0) {
  const v = process.argv[dump + 1] as 'de-DE' | 'de-AT';
  for (const t of Object.values(de)) { const o = germanFor(t, v); if (o !== t) console.log(`${t}\n  → ${o}`); }
  process.exit(0);
}

let n = 0;
const test = (name: string, fn: () => void) => { fn(); n++; console.log(`  ok    ${name}`); };

test('Swiss German stays as written', () => {
  for (const t of Object.values(de)) assert.equal(germanFor(t, 'de-CH'), t);
});

test('ss → ß only where standard German writes it', () => {
  const ss = new Set<string>();
  for (const t of Object.values(de)) for (const w of t.match(/\p{L}*ss\p{L}*/gu) || []) ss.add(w);
  const sharp = [...ss].filter((w) => germanFor(w, 'de-DE').includes('ß')).sort();
  assert.deepEqual(sharp, ['aussen', 'ausserhalb', 'draussen', 'ermässigte', 'Ermässigte', 'Ferienschliessungen', 'Fuss', 'Fussweg',
    'Fusswege', 'Fusswegkarte', 'Fusswegs', 'gleichmässig', 'Gruppengrösse', 'heisst', 'planmässig', 'schliessen', 'Schliessen',
    'Schliessfächer', 'Schliesst', 'Schliessungen', 'Strasse', 'Strassenniveau', 'Strassenseite'].sort());
  for (const keep of ['Klasse', 'geschlossen', 'dass', 'Anschluss', 'lassen', 'Adresse', 'Kompass', 'passieren', 'Fluss', 'muss',
    'wissen', 'Schlüssel', 'unzuverlässig', 'verpasst', 'Essen', 'Hindernisse']) assert.equal(germanFor(keep, 'de-DE'), keep, keep);
  assert.equal(germanFor('Grosse Strasse, grösser, Grüsse, bloss, Spass, gemäss, Massnahme', 'de-AT'), 'Große Straße, größer, Grüße, bloß, Spaß, gemäß, Maßnahme');
});

test('the Swiss words become Germany\'s and Austria\'s', () => {
  assert.equal(germanFor(de['Ticket'], 'de-DE'), 'Ticket');
  assert.equal(germanFor(de['Get ticket'], 'de-DE'), 'Ticket kaufen');
  assert.equal(germanFor('Velo', 'de-DE'), 'Fahrrad');
  assert.equal(germanFor('Velo', 'de-AT'), 'Rad');
  assert.equal(germanFor('Perronkanten in schematischer Breite', 'de-DE'), 'Bahnsteigkanten in schematischer Breite');
  assert.equal(germanFor('Trottoir', 'de-AT'), 'Gehsteig');
  assert.equal(germanFor('Trottoir', 'de-DE'), 'Gehweg');
  assert.equal(germanFor('Umsteigen auf Kante A', 'de-DE'), 'Umsteigen auf Steig A');
  assert.equal(germanFor('Gleis oder Kante unbekannt.', 'de-AT'), 'Gleis oder Steig unbekannt.');
  assert.equal(germanFor('Halbtax', 'de-DE'), 'Halbtax', 'a product\'s name');
  assert.equal(germanFor('Migrationsämter zuoberst in der Suche', 'de-DE'), 'Migrationsämter ganz oben in der Suche');
  assert.equal(germanFor('Rollstuhlgängig, rollstuhlgängigen', 'de-AT'), 'Rollstuhlgerecht, rollstuhlgerechten');
  assert.equal(germanFor('Rückgängig', 'de-AT'), 'Rückgängig');
  assert.equal(germanFor('Die Kante-Engine antwortet nicht', 'de-DE'), 'Die Kante-Engine antwortet nicht', 'the engine\'s name');
  assert.equal(germanFor('Die Wände sind aus den Kanten der Ebenen gezeichnet', 'de-DE'), 'Die Wände sind aus den Kanten der Ebenen gezeichnet', 'edges');
});

test('every variant keeps the numbers of its text ({1}…)', () => {
  const holes = (s: string) => (s.match(/\{\d+\}/g) || []).sort().join();
  for (const v of ['de-DE', 'de-AT'] as const) for (const t of Object.values(de)) assert.equal(holes(germanFor(t, v)), holes(t), t);
});

test('a stop\'s word follows the stop\'s country', () => {
  // (the country as src/station-id.ts's countryOf() gives it)
  assert.equal(stopWord('Platform {1}', 'de'), 'Gleis {1}');
  assert.equal(stopWord('Platform {1}', 'at'), 'Bahnsteig {1}');
  assert.equal(stopWord('Platform {1}', 'ch'), 'Gleis {1}');
  assert.equal(stopWord('Pl.', 'at'), 'Bstg.');
  assert.equal(stopWord('Bay', 'ch'), 'Kante');
  assert.equal(stopWord('Bay', 'de'), 'Steig');
  assert.equal(stopWord('Platform', null), undefined);
  assert.equal(stopWord('Platform', 'it'), undefined);
  assert.equal(stopWord('Leave now', 'de'), undefined);
  // the Swiss words are de.json's own
  for (const k of ['Platform', 'Pl.', 'Bay', 'Pier', 'Platform {1}']) assert.equal(stopWord(k, 'ch'), de[k], k);
});

test('the browser\'s language chooses the variant', () => {
  assert.equal(germanOfTag('de-DE'), 'de-DE');
  assert.equal(germanOfTag('de-AT'), 'de-AT');
  assert.equal(germanOfTag('de-CH'), 'de-CH');
  assert.equal(germanOfTag('de-LI'), 'de-CH');
  assert.equal(germanOfTag('de'), 'de-CH');
  assert.equal(germanOfTag('de-LU'), 'de-DE');
  assert.equal(germanOfTag('fr-CH'), null);
});

test('Google\'s German: Swiss words for Switzerland, ß kept for Germany and Austria', () => {
  const fix = (t: string, v: 'de-CH' | 'de-DE' | 'de-AT') => GOOGLE_FIXES[v].reduce((s, [re, to]) => s.replace(re, to), t);
  assert.equal(fix('Die Straße zur Bucht', 'de-CH'), 'Die Strasse zur Kante');
  assert.equal(fix('Die Straße zur Bucht', 'de-DE'), 'Die Straße zur Steig');
  assert.equal(fix('Fahrkarte', 'de-AT'), 'Fahrkarte');
});

test('a stop\'s word inside a sentence: as the stop\'s country says it', () => {
  assert.equal(stopWordsIn('Der IC 8 fährt jetzt ab Gleis {2}.', 'de-DE', 'at'), 'Der IC 8 fährt jetzt ab Bahnsteig {2}.');
  assert.equal(stopWordsIn('Zu Kante {1} gehen', 'de-CH', 'de'), 'Zu Steig {1} gehen');
  assert.equal(stopWordsIn('Zu Steig {1} gehen', 'de-AT', 'ch'), 'Zu Kante {1} gehen');
  assert.equal(stopWordsIn('Ab Gleis {1}', 'de-CH', 'li'), 'Ab Gleis {1}', 'Liechtenstein reads as Switzerland');
  assert.equal(stopWordsIn('Gleisbau {1}, Gleis 3', 'de-DE', 'at'), 'Gleisbau {1}, Gleis 3', 'only the word before a masked number');
  assert.equal(stopWordsIn('Ab Gleis {1}', 'de-DE', null), 'Ab Gleis {1}', 'no country: as translated');
});

console.log(`\n${n} passed`);
