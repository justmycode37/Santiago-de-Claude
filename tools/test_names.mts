// What of the app's text may go to Google Translate (src/names.ts, asked by src/translate.ts): a name inside a sentence
// (a place, a stop, a street, an address, what was typed) is never in it, and the words around it still are. Offline;
// exit code 1 on any failure.
//
//   node tools/test_names.mts
import { mask, named, namedIn, translateMasked, unmask } from '../src/names.ts';

let passed = 0, failed = 0;
const check = (ok: unknown, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };
/** What translate.ts would send for `text`, or '' when it sends nothing. */
const sent = (text: string) => mask(text).masked;

console.log('a name inside a sentence');
{
  const walk = `Walk to ${named('Bahnhofstrasse 12, 3011 Bern')}`;
  check(sent(walk) === 'Walk to {1}', `the address is not sent, the words are (${sent(walk)})`);
  check(mask(walk).names, '…and it is known to hold a name: never sent as it is');
  const back = unmask('Zu Fuss nach {1}', mask(walk).held);
  check(back === `Zu Fuss nach ${named('Bahnhofstrasse 12, 3011 Bern')}`, `the translation gets the address back (${back})`);
  const two = `${named('Bern, Bahnhof')} → ${named('Zytglogge')} · 4 min`;
  check(sent(two) === '{1} → {2} · {3} min', `two names and a number (${sent(two)})`);
  check(sent(`In 3 min`) === 'In {1} min' && !mask('In 3 min').names, 'a text without a name: its numbers only, as before');
  check(named('') === '' && sent(named('Köniz')) === '{1}', 'no name: nothing; a name alone: nothing to translate');
  check(unmask('Zu Fuss', mask(walk).held) === null && unmask('{1} {1}', mask(walk).held) === null, 'a translation that lost the name, or has it twice: none');
  check(sent(`Walk to ${named('A')}`.slice(0, -1)) === '', 'a name cut short (one mark without the other): nothing of the text is sent');
  check(named(named('Marktgasse')) === named('Marktgasse'), 'marked twice is marked once');
}

console.log('through the translator');
{
  /** A translator that answers each text with `answer(text)`; `asked`: every text it was given. */
  const run = (text: string, answer: (t: string) => string, skip?: (masked: string) => boolean) => {
    const asked: string[] = [];
    let out: string | null = null;
    translateMasked(text, (t, cb) => { asked.push(t); cb(answer(t)); }, (t) => { out = t; }, skip);
    return { asked, out: out as string | null };
  };
  const walk = `Walk to ${named('Kramgasse 12')}`;
  const good = run(walk, (t) => t.replace('Walk to', 'Zu Fuss nach'));
  check(good.asked.join('|') === 'Walk to {1}' && good.out === `Zu Fuss nach ${named('Kramgasse 12')}`, `asked without the address, answered with it (${good.asked.join('|')})`);
  const broken = run(walk, () => 'Zu Fuss');
  check(broken.asked.join('|') === 'Walk to {1}' && broken.out === null, `an answer that lost the name: not asked again with the name in it, the text stays (${broken.asked.join('|')})`);
  const plain = run('In 3 min', (t) => (t.includes('{1}') ? 'Dans min' : 'Dans 3 min'));
  check(plain.asked.join('|') === 'In {1} min|In 3 min' && plain.out === 'Dans 3 min', 'a text without a name whose number was lost: asked as it is, as before');
  check(run(named('Zytglogge'), (t) => t, (m) => m === '{1}').asked.length === 0 && run(walk.slice(0, -1), (t) => t).asked.length === 0, 'a name alone, or one cut short: not asked');
}

console.log('a sentence that comes written, with its names beside it');
{
  const turn = namedIn('Turn left and walk 40 m along Marktgasse', ['Marktgasse', '', null]);
  check(sent(turn) === 'Turn left and walk {1} m along {2}', `the engine's street name (${sent(turn)})`);
  const both = namedIn('Walk 20 m along Bahnhofstrasse to Bahnhof', ['Bahnhof', 'Bahnhofstrasse']);
  check(sent(both) === 'Walk {1} m along {2} to {3}', `a name that starts another is not cut in two (${sent(both)})`);
  check(sent(namedIn('north side of St. Alban-Graben (A+B)', ['St. Alban-Graben (A+B)'])) === 'north side of {1}', 'a name with signs of its own');
  check(namedIn('Head north', ['Marktgasse']) === 'Head north' && namedIn('Head north', []) === 'Head north', 'a sentence without the name stays as it is');
  check(sent(namedIn('Walk along Neuengasse', [named('Neuengasse')])) === 'Walk along {1}', 'a name given with its marks is found all the same');
  check(namedIn('Take the lift to Bahnhofplatz', ['Bahnhof']) === 'Take the lift to Bahnhofplatz', 'never part of a longer word: "Bahnhof" is not marked inside "Bahnhofplatz"');
  check(sent(namedIn('Walk about 390 m to Kramgasse 12, Bern', [null, 'Kramgasse 12, Bern'])) === 'Walk about {1} m to {2}', 'a walk without a path, to an address');
}

console.log('a search row\'s grey line');
{
  (globalThis as Record<string, unknown>).document = { createElement: () => ({}) };
  // (imported by a URL tsc does not follow: the page's module is checked with the DOM's types, not Node's)
  const { subtitleNodes }: { subtitleNodes(sub: string, kind?: string): (string | { textContent: string })[] } = await import(new URL('../src/dom.ts', import.meta.url).href);
  const text = (nodes: (string | { textContent: string })[]) => nodes.map((n) => (typeof n === 'string' ? n : `<${n.textContent}>`)).join('');
  check(text(subtitleNodes('Train, Bus · 300 m')) === '<Train>, <Bus> · 300 m', 'what it is, in spans for the translator; the rest as written');
  check(text(subtitleNodes('Kramgasse 12, 3011 Bern')) === 'Kramgasse 12, 3011 Bern', 'an address where the kind would be: as written, no span');
  check(text(subtitleNodes('Kramgasse 12 · Bern', 'address')) === 'Kramgasse 12 · Bern', 'an address\'s line');
  check(text(subtitleNodes('Postcode 3011 · Bern', 'postcode')) === '<Postcode 3011> · Bern', 'a postcode\'s line keeps its word for the translator');
  const kept = named('West, Central, East'); // (an address kept in the history without the distance before it)
  check(text(subtitleNodes(kept)) === kept && text(subtitleNodes(`Restaurant · ${kept}`)) === `<Restaurant> · ${kept}`, 'a part marked a name is never cut into spans for the translator');
}

console.log(`${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
