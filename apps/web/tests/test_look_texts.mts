// The words of the new look (?look=13): the dictionaries of shared/i18n, and what apps/web/src/phrases.ts puts together from them.
import { readdirSync, readFileSync } from 'node:fs';
import { phrases } from '../src/phrases.ts';

let passed = 0,
  failed = 0;
const ok = (what: string, good: boolean, more: unknown = '') => {
  good ? passed++ : failed++;
  if (!good) console.log(`  FAIL  ${what} ${typeof more === 'string' ? more : JSON.stringify(more)}`);
};
const LANGS = ['de', 'fr', 'it'] as const,
  raw = LANGS.map((l) => readFileSync(new URL(`../../../shared/i18n/${l}.json`, import.meta.url), 'utf8'));
const own = raw.map((r) => JSON.parse(r) as Record<string, string>);
const slots = (t: string) => [...new Set(t.match(/\{[a-g\d]+\}/g) ?? [])].sort().join('');

console.log('1. The dictionaries');
LANGS.forEach((l, i) => {
  const keys = [...raw[i].matchAll(/^\s*("(?:[^"\\]|\\.)*"):/gm)].map((m) => m[1]),
    twice = keys.filter((k, n) => keys.indexOf(k) !== n);
  ok(`${l}: every key once`, twice.length === 0, twice);
  const alone = Object.keys(own[i]).filter((k) => k.startsWith('look:') && !(k.slice(5) in own[i]));
  ok(`${l}: a word of the new look only ("look:") has one for the old look too`, alone.length === 0, alone);
  const lost = Object.entries(own[i])
    .filter(([k, t]) => /\{[a-g]\}/.test(k) && slots(k) !== slots(t))
    .map(([k]) => k);
  ok(`${l}: what stands around a name keeps the name`, lost.length === 0, lost);
});
const framed = own.map((o) =>
  Object.keys(o)
    .filter((k) => /\{[a-g]\}/.test(k))
    .sort(),
);
ok(
  'what stands around a name is there in all three languages',
  framed.every((f) => f.join('\n') === framed[0].join('\n')),
  framed[0].filter((k) => !framed.every((f) => f.includes(k))),
);

console.log('2. Put together from parts');
const say = LANGS.map((l, i) =>
  phrases(
    new Map(
      Object.entries(own[i])
        .sort(([a]) => (a.startsWith('look:') ? 1 : -1))
        .map(([k, t]) => [k.replace(/^look:/, ''), t]),
    ),
    l,
  ),
);
const says = (en: string, ...want: (string | null)[]) =>
  ((got) => ok(en, JSON.stringify(got) === JSON.stringify(want), got))(say.map((s) => s(en)));
says(
  'Change to Platform 7, 3 min, 90 m, 12 steps down. Show on map',
  'Umsteigen auf Gleis 7, 3 min, 90 m, 12 Stufen hinunter. Auf Karte zeigen',
  'Correspondance : voie 7, 3 min, 90 m, 12 marches à descendre. Afficher sur la carte',
  'Cambio: binario 7, 3 min, 90 m, 12 gradini in discesa. Mostra sulla mappa',
);
says('Walk to Platform 3 A–C', 'Zu Gleis 3 A–C gehen', 'Aller à la voie 3 A–C', 'Andare al binario 3 A–C');
says('Arrive at St. Gallen', 'Ankunft: St. Gallen', 'Arrivée : St. Gallen', 'Arrivo: St. Gallen'); // (the stop keeps its name)
says('Zweisimmen, Bern', 'Zweisimmen, Bern', 'Zweisimmen, Berne', 'Zweisimmen, Berna');
says('Remove Ski areas', 'Skigebiete entfernen', 'Supprimer domaines skiables', 'Rimuovi comprensori sciistici');
says(
  'IC 8 is 5 min late, leaves at 12:05.',
  'IC 8 hat 5 min Verspätung, Abfahrt um 12:05.',
  'IC 8 a 5 min de retard, départ à 12:05.',
  'IC 8 è in ritardo di 5 min, partenza alle 12:05.',
);
says('· Opens Tue 08:00', '· Öffnet Di 08:00', '· Ouverture mar 08:00', '· Apertura ma 08:00');
says(
  '3 Jan 2027 · 14:00–16:00',
  '3. Jan. 2027 · 14:00–16:00',
  '3 janv. 2027 · 14:00–16:00',
  '3 gen 2027 · 14:00–16:00',
);
says(
  'Turn left and take the stairs up to level 1 (24 steps)',
  'Links abbiegen und die Treppe hinaufgehen bis Ebene 1 (24 Stufen)',
  'Tourner à gauche et monter l’escalier jusqu’au niveau 1 (24 marches)',
  'Svoltare a sinistra e salire le scale fino al livello 1 (24 gradini)',
);
says('IC 8', 'IC 8', 'IC 8', 'IC 8');
says('your destination', 'Ihr Ziel', 'votre destination', own[2]['your destination']);
says('Nobody wrote words for this', null, null, null);
says('Change at the corner of nowhere, 3 min', null, null, null); // (never half translated)

console.log('3. Readable');
const css = (f: string) => readFileSync(new URL(`../styles/${f}.css`, import.meta.url), 'utf8'),
  shell = css('shell');
/** What a grey with some see-through gives on a ground, against that ground (WCAG). */
const contrast = (ink: number[], ground: string) => {
  const g = [1, 3, 5].map((i) => parseInt(ground.slice(i, i + 2), 16)),
    f = g.map((v, i) => ink[i] * ink[3] + v * (1 - ink[3]));
  const light = (c: number[]) =>
    ((l) => 0.2126 * l[0] + 0.7152 * l[1] + 0.0722 * l[2])(
      c.map((v) => (v / 255 <= 0.03928 ? v / 255 / 12.92 : ((v / 255 + 0.055) / 1.055) ** 2.4)),
    );
  const [a, b] = [light(g), light(f)].sort((x, y) => y - x);
  return (a + 0.05) / (b + 0.05);
};
const small = [...shell.matchAll(/--l-small: rgba\(([\d., ]+)\)/g)].map((m) => m[1].split(',').map(Number));
ok('the second text in both appearances', small.length === 2, small);
[
  ['#FFFFFF', '#F6F6F6', '#EBEBEB'],
  ['#151515', '#212121', '#383838'],
].forEach((grounds, i) =>
  grounds.forEach((g) => ok(`4.5:1 on ${g}`, contrast(small[i], g) >= 4.5, contrast(small[i], g))),
);
for (const f of ['shell', 'now', 'search13', 'explore', 'trip', 'map13']) {
  const px = [...css(f).matchAll(/([^{}]*data-look[^{}]*)\{([^{}]*)\}/g)]
    .filter((m) => /font(-size)?:[^;]*\dpx/.test(m[2]))
    .map((m) => m[1].trim());
  ok(`${f}.css: letters grow with the browser's own size (rem, not px)`, px.length === 0, px);
}

console.log('4. No text of apps/web/src/shell without words');
/** A sentence or a word in quotes; a beginning ("As of ") counts when a key begins so. The names on the keys of a keyboard stay. */
const KEYS = /^(?:Del|Esc|Backspace|Enter|Tab|Home|End|Space|Escape|(?:Arrow|Page)\w*)$/;
const wordless = (src: string) =>
  [
    ...src
      .replace(/^\s*(?:\/\/|\/?\*|import ).*$/gm, '')
      .replace(/\s\/\/ .*$/gm, '')
      .replace(/console\.\w+\([^)]*\)/g, '')
      .matchAll(/'((?:[^'\\\n]|\\.)*)'/g),
  ]
    .map((m) => m[1].replace(/\\'/g, "'"))
    .filter((t) => /^[A-Z][a-z’]+(?:[ ,.’?…-]|$)/.test(t) && !KEYS.test(t))
    .filter(
      (t) =>
        !own.every(
          (o) =>
            t in o || Object.keys(o).some((k) => k.startsWith(t.trim()) && / $| as of$|departures$|^As of$/.test(t)),
        ),
    );
ok('the search finds one', wordless("h('b', null, 'Nobody wrote this')").length === 1);
const shellDir = new URL('../src/shell/', import.meta.url),
  files = readdirSync(shellDir).filter((f) => f.endsWith('.ts'));
const none = files.flatMap((f) => wordless(readFileSync(new URL(f, shellDir), 'utf8')).map((t) => `${f}: ${t}`));
ok(`${files.length} files`, none.length === 0, none);

console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
