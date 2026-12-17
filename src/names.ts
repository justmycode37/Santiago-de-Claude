// Names inside the app's sentences, and what of a text may go to the translator (src/translate.ts).
// The app writes its sentences in English and App language sends them to Google Translate. A name in one (a place,
// a stop, a street, an address, what you typed) is nobody's business there and is wrong when translated ("Brigg" →
// "Brick"), so the code that writes the sentence marks it: `Walk to ${named(title)}`. The two marks are Unicode's own
// for a name set into a sentence (FIRST STRONG ISOLATE … POP DIRECTIONAL ISOLATE): they show nothing, and keep a name
// the right way round in a language written right to left. The translator sends "Walk to {1}" and puts the name back.
// An element that is all name takes translate="no" instead (nameEl() in src/dom.ts), or a place in translate.ts's NAMES.
const OPEN = '\u2068', CLOSE = '\u2069';
const MARKS = /[\u2068\u2069]/g;

/** `name` as a sentence takes it: `Arrive at ${named(stop)}`. Never translated, never sent to the translator. */
export const named = (name: string): string => (name ? OPEN + name.replace(MARKS, '') + CLOSE : name);

/** `text` with every one of `names` in it marked as named() does: for a sentence that comes written, with its names
 *  beside it (the engine's "Turn left and walk 40 m along Marktgasse", and "Marktgasse"). */
export function namedIn(text: string, names: readonly (string | null | undefined)[]): string {
  // ("Bahnhofstrasse" before "Bahnhof"; a name that has a mark in it is looked for as the text has it: without)
  const found = [...new Set(names.map((n) => (n || '').replace(MARKS, '')).filter(Boolean))].sort((a, b) => b.length - a.length);
  if (!found.length) return text;
  // (whole words: a street called "Turn" is not the "Turn" of "Turn left", and a name is never marked in part)
  const any = found.map((n) => n.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')).join('|');
  return text.replace(MARKS, '').replace(new RegExp(String.raw`(?<![\p{L}\d])(?:${any})(?![\p{L}\d])`, 'gu'), named);
}

const NUM = String.raw`(?<![\p{L}\d])\d+(?:[.,:'’]\d+)*(?![\p{L}\d])`; // "4", "12:40", "4.7", "1'000"; not the 1 of "S1"
const HOLE = new RegExp(`${OPEN}[^${CLOSE}]*${CLOSE}|${NUM}`, 'gu');

/** What of `text` the translator is asked: its names and numbers as {1}, {2}… ("In 3 min" and "In 4 min" are one
 *  translation). `held`: what they stand for; `names`: one of them is a name, so the text is never sent as it is. */
export function mask(text: string): { masked: string; held: string[]; names: boolean } {
  const held: string[] = [];
  const masked = text.replace(HOLE, (m) => `{${held.push(m)}}`);
  // (a mark left without its pair is a name cut short: nothing of that text is asked)
  if (masked.includes(OPEN) || masked.includes(CLOSE)) return { masked: '', held: [], names: true };
  return { masked, held, names: held.some((m) => m.startsWith(OPEN)) };
}

/** `text` through the translator `ask` (asked, it answers later): asked with its names and numbers masked. When the
 *  answer lost one of them, a text without names is asked as it is; one with a name stays as it was: a name is never
 *  in what `ask` gets. `skip`: masked texts that need no translation. */
export function translateMasked(text: string, ask: (text: string, cb: (t: string) => void) => void, done: (t: string) => void, skip: (masked: string) => boolean = () => false): void {
  const { masked, held, names } = mask(text);
  if (!masked || skip(masked)) return;
  ask(masked, (t) => {
    const out = held.length ? unmask(t, held) : t;
    if (out != null) done(out);
    else if (!names) ask(text, done);
  });
}

/** The translation with what mask() held put back; null when it lost one of them, or has one twice. */
export function unmask(t: string, held: readonly string[]): string | null {
  for (let i = 1; i <= held.length; i++) if (t.split(`{${i}}`).length !== 2) return null;
  return t.replace(/\{(\d+)\}/g, (m, i) => held[i - 1] ?? m);
}
