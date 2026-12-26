// The words of the new look (?look=13): the dictionaries of src/i18n, and what src/phrases.ts puts together from them.
import { readFileSync } from 'node:fs';
import { phrases } from '../src/phrases.ts';

let passed = 0, failed = 0;
const ok = (what: string, good: boolean, more: unknown = '') => { good ? passed++ : failed++; if (!good) console.log(`  FAIL  ${what} ${typeof more === 'string' ? more : JSON.stringify(more)}`); };
const LANGS = ['de', 'fr', 'it'] as const, raw = LANGS.map((l) => readFileSync(new URL(`../src/i18n/${l}.json`, import.meta.url), 'utf8'));
const own = raw.map((r) => JSON.parse(r) as Record<string, string>);
const slots = (t: string) => [...new Set(t.match(/\{[a-g\d]+\}/g) ?? [])].sort().join('');

console.log('1. The dictionaries');
LANGS.forEach((l, i) => {
  const keys = [...raw[i].matchAll(/^\s*("(?:[^"\\]|\\.)*"):/gm)].map((m) => m[1]), twice = keys.filter((k, n) => keys.indexOf(k) !== n);
  ok(`${l}: every key once`, twice.length === 0, twice);
  const alone = Object.keys(own[i]).filter((k) => k.startsWith('look:') && !(k.slice(5) in own[i]));
  ok(`${l}: a word of the new look only ("look:") has one for the old look too`, alone.length === 0, alone);
  const lost = Object.entries(own[i]).filter(([k, t]) => /\{[a-g]\}/.test(k) && slots(k) !== slots(t)).map(([k]) => k);
  ok(`${l}: what stands around a name keeps the name`, lost.length === 0, lost);
});
const framed = own.map((o) => Object.keys(o).filter((k) => /\{[a-g]\}/.test(k)).sort());
ok('what stands around a name is there in all three languages', framed.every((f) => f.join('\n') === framed[0].join('\n')), framed[0].filter((k) => !framed.every((f) => f.includes(k))));

console.log('2. Put together from parts');
const say = LANGS.map((l, i) => phrases(new Map(Object.entries(own[i]).sort(([a]) => (a.startsWith('look:') ? 1 : -1)).map(([k, t]) => [k.replace(/^look:/, ''), t])), l));
const says = (en: string, ...want: (string | null)[]) => ((got) => ok(en, JSON.stringify(got) === JSON.stringify(want), got))(say.map((s) => s(en)));
says('Change to Platform 7, 3 min, 90 m, 12 steps down. Show on map', 'Umsteigen auf Gleis 7, 3 min, 90 m, 12 Stufen hinunter. Auf Karte zeigen', 'Correspondance : voie 7, 3 min, 90 m, 12 marches à descendre. Afficher sur la carte', 'Cambio: binario 7, 3 min, 90 m, 12 gradini in discesa. Mostra sulla mappa');
says('Walk to Platform 3 A–C', 'Zu Gleis 3 A–C gehen', 'Aller à la voie 3 A–C', 'Andare al binario 3 A–C');
says('Arrive at St. Gallen', 'Ankunft: St. Gallen', 'Arrivée : St. Gallen', 'Arrivo: St. Gallen'); // (the stop keeps its name)
says('Zweisimmen, Bern', 'Zweisimmen, Bern', 'Zweisimmen, Berne', 'Zweisimmen, Berna');
says('Remove Ski areas', 'Skigebiete entfernen', 'Supprimer domaines skiables', 'Rimuovi comprensori sciistici');
says('IC 8 is 5 min late, leaves at 12:05.', 'IC 8 hat 5 min Verspätung, Abfahrt um 12:05.', 'IC 8 a 5 min de retard, départ à 12:05.', 'IC 8 è in ritardo di 5 min, partenza alle 12:05.');
says('· Opens Tue 08:00', '· Öffnet Di 08:00', '· Ouverture mar 08:00', '· Apertura ma 08:00');
says('3 Jan 2027 · 14:00–16:00', '3. Jan. 2027 · 14:00–16:00', '3 janv. 2027 · 14:00–16:00', '3 gen 2027 · 14:00–16:00');
says('Turn left and take the stairs up to level 1 (24 steps)', 'Links abbiegen und die Treppe hinaufgehen bis Ebene 1 (24 Stufen)', 'Tourner à gauche et monter l’escalier jusqu’au niveau 1 (24 marches)', 'Svoltare a sinistra e salire le scale fino al livello 1 (24 gradini)');
says('IC 8', 'IC 8', 'IC 8', 'IC 8');
says('your destination', 'Ihr Ziel', 'votre destination', own[2]['your destination']);
says('Nobody wrote words for this', null, null, null);
says('Change at the corner of nowhere, 3 min', null, null, null); // (never half translated)

console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
