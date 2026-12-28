// Texts put together from the app's own words: "Change to Platform 7, 3 min, 90 m. Show on map" part by part, and the engine's walking directions, which it writes in
// English by a small grammar (WalkWords.swift of the iPhone app). What is not understood stays null, never half translated. Used by src/translate.ts in the new look.
export type Words = (key: string) => string | undefined;
export const NUM = /(?<![\p{L}\d{])\d+(?:[.,:'’]\d+)*(?![\p{L}\d])/gu,
  UNITS = /(?<![\p{L}])(?:m|km|min|h|s|CHF|kg|kWh|km\/h)(?![\p{L}])/gu;
/** Nothing to translate: numbers with their units, or a code ("IC 8", "A–C"). */
export const unitsOnly = (m: string) =>
  !/\p{L}/u.test(m.replace(/\{\d+\}/g, '').replace(UNITS, '')) || /^[\p{Lu}\d{}\s·/–-]{1,8}$/u.test(m);
const fill = (t: string, slots: string[]) => t.replace(/\{(\d+)\}/g, (m, i) => slots[i - 1] ?? m),
  low = (t: string) => t.charAt(0).toLowerCase() + t.slice(1),
  up = (t: string) => t.charAt(0).toUpperCase() + t.slice(1);
/** The words of the app for `text`, its numbers put back where they belong. */
function exact(text: string, words: Words): string | null {
  const nums: string[] = [],
    t = words(text.replace(NUM, (n) => `{${nums.push(n)}}`)) ?? words(text);
  return t === undefined ? null : fill(t, nums);
}

/** A direction that has a name or a distance in it: how the engine writes it, and the key of the words for it. */
const FAR = '([\\d.]+ k?m)';
const WAYS: [RegExp, string][] = [
  [/^Head ([a-z-]+)$/, 'Head {1}'],
  [/^Start on level ([^\s,]+), heading ([a-z-]+)$/, 'Start on level {1}, heading {2}'],
  [/^Start on level ([^\s,]+)$/, 'Start on level {1}'],
  [new RegExp(`^Continue for ${FAR}$`), 'Continue for {1}'],
  [new RegExp(`^Take the moving walkway \\(${FAR}\\)$`), 'Take the moving walkway ({1})'],
  [
    new RegExp(
      `^Walk ${FAR} (along the platform|along the road|through the underpass|through the tunnel|across the bridge|through the passage|across the square|across the hall|across the footbridge|under the arcades)$`,
    ),
    'Walk {1} *',
  ],
  [new RegExp(`^Walk ${FAR} (under the arcades along|along|through|across) (?!the |platform )(.+)$`), 'Walk {1} * {2}'],
  [new RegExp(`^Walk ${FAR}$`), 'Go {1} on foot'],
  [/^Cross (?!the )(.+) at the (zebra crossing|traffic lights)$/, 'Cross {1} at the *'],
  [/^Cross (?!the )(.+)$/, 'Cross {1}'],
];
const COMPASS = /^(?:north|south)(?:-east|-west)?$|^east$|^west$/;
function way(text: string, words: Words): string | null {
  const onLevel = /^(Walk .+) on level (\S+)$/.exec(text),
    said = onLevel && way(onLevel[1], words),
    level = words('{1} on level {2}');
  if (onLevel) return said && level ? fill(level, [said, onLevel[2]]) : null;
  for (const [re, name] of WAYS) {
    const m = re.exec(text)?.slice(1);
    if (!m) continue;
    // (the kind of way is part of the key: "Walk {1} across {2}")
    const kind = name.includes('*') ? m.splice(1, 1)[0] : '',
      t = words(name.replace('*', kind)),
      slots = m.map((s) => (COMPASS.test(s) ? (words(s) ?? null) : s));
    return t && slots.every((s) => s !== null) ? fill(t, slots as string[]) : null;
  }
  return along(text, words) ?? climb(text, words);
}
/** A place in a station: one the app has a word for, a platform, else its own name. */
function place(p: string, words: Words): string {
  const m = /^(platform|platforms|level) (\S+)$/i.exec(p),
    word = m && words(up(m[1])),
    bare = p.replace(/^the /, '');
  return word ? `${word} ${m[2]}` : (words(up(bare)) ?? words(bare) ?? bare);
}
/** Inside a station: "Keep straight on for 60 m through the main underpass", "Walk 40 m along platform 7 to sector B". */
function along(text: string, words: Words): string | null {
  const m = new RegExp(
      `^(Walk|Keep straight on for) ${FAR}(?: (along|across|through) (.+?)(?: to (sectors?) (\\S+))?)?$`,
    ).exec(text),
    t = m && words(`${m[1]} {1}${m[3] ? ' {2}' : ''}`);
  if (!m || !t) return null;
  const by = m[3] && words(`${m[3]} {1}${m[5] ? ' to {2}' : ''}`),
    sector = m[5] && words(up(m[5]));
  return m[3] && !(by && (!m[5] || sector))
    ? null
    : fill(t, [m[2], by ? fill(by, [place(m[4], words), `${sector} ${m[6]}`]) : '']);
}
/** "Take the stairs up to level 1 (24 steps)", "Take the lift", "Take the stairs down to Christoffelunterführung". */
function climb(text: string, words: Words): string | null {
  const m =
    /^(Take the (?:stairs|escalator|ramp beside the stairs|ramp|lift)|Go)( up| down)?(?: to (.+?))?(?: \((.+)\))?$/.exec(
      text,
    );
  if (!m) return null;
  const by = m[1] + (m[2] ?? ''),
    to = m[3],
    level = /^level (\S+)$/.exec(to ?? '')?.[1],
    more = m[4],
    extra = !more ? '' : /^[\d.]+ k?m$/.test(more) ? more : exact(more, words);
  const way = words(by),
    key = !to ? null : level ? '{1} to level {2}' : to === 'ground level' ? '{1} to ground level' : null,
    t = key && words(key),
    there = to && !key ? words(`${low(by)} to {1}`) : null;
  const said = !to ? way : t && way ? fill(t, [way, level ?? '']) : there ? up(fill(there, [place(to, words)])) : null;
  return said && extra !== null ? said + (extra && ` (${extra})`) : null;
}
function direction(text: string, words: Words): string | null {
  const m = /^((?:Turn|Bear)(?: sharp)? (?:left|right)|Turn around) and (.+)$/.exec(text),
    join = words('{1} and {2}'),
    turn = m && words(m[1]);
  if (!m) return way(text, words);
  const act = up(m[2]),
    then = exact(act, words) ?? way(act, words);
  return join && turn && then ? fill(join, [turn, low(then)]) : null;
}

/** A word and the number or letter of a thing: "Platform 10/11", "Bay E", "Coach 7", "Bus BN M73". */
const NAMED =
  /^(Platforms?|Bay|Pier|Sectors?|Level|Class|Coach|Train|Tram|Bus|Boat|Metro|Funicular|Cable car|platform|bay|pier) ((?:\p{Lu}|\d)[\p{Lu}\d]*(?:[ /–,-]+(?:\p{Lu}|\d)[\p{Lu}\d]*)*)$/u;
const DAY = /^(Mon|Tue|Wed|Thu|Fri|Sat|Sun|Today|Tomorrow|today|tomorrow) (\d.*)$/,
  YEAR = /^(\d+ \p{Lu}\p{Ll}{2}) (\d{4})$/u;
/** A place and its canton: "Zweisimmen, Bern". */
const CANTONS =
    'Aargau|Appenzell [IA]\\.Rh\\.|Basel-(?:Stadt|Landschaft)|Bern|Fribourg|Geneva|Genève|Glarus|Graubünden|Jura|Lucerne|Luzern|Neuchâtel|Nidwalden|Obwalden|St\\. Gallen|Schaffhausen|Solothurn|Schwyz|Thurgau|Ticino|Uri|Vaud|Valais|Zug|Zürich|Zurich',
  CANTON = new RegExp(`^([^·:]+), (${CANTONS})$`),
  JUST_CANTON = new RegExp(`^(?:${CANTONS})$`);
/** Between the parts: the longest first, as in "Class 1, Sector B · Show on map". Names hold ". " and ", " too ("St. Gallen"), so what stands around a name comes before the comma. */
const PARTS = [/( · )/, /(\. )(?=\p{Lu})/u],
  LISTS = [/(: )/, /(, )/];
/** A key whose slots are letters says what stands around something with words of its own or a name: "Change to {a}", "{a} by bus". */
function around(keys: Iterable<string>): [RegExp, string][] {
  const literal = (k: string) => k.replace(/\{[a-g]\}/g, '').length;
  return [...keys]
    .filter((k) => /\{[a-g]\}/.test(k))
    .sort((a, b) => literal(b) - literal(a))
    .map((k) => [
      new RegExp(
        `^${k
          .split(/\{[a-g]\}/)
          .map((t) => t.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'))
          .join('(.{1,90}?)')}$`,
      ),
      k,
    ]);
}

/** What says a text in the words of `own` (English → a language), or null where one of its parts has none. */
export function phrases(own: ReadonlyMap<string, string>, lang: string): (text: string) => string | null {
  const words: Words = (k) => own.get(k),
    frames = around(own.keys());
  const split = (text: string, by: RegExp[]): string | null => {
    for (const re of by) {
      const parts = text.split(re),
        said = parts.length < 3 ? [null] : parts.map((p, i) => (i % 2 || !p ? p : say(p)));
      if (!said.includes(null)) return said.join('');
    }
    return null;
  };
  /** (a thing without words is a name, and stays as it is; only German writes nouns in a sentence with a capital) */
  const thing = (t: string, at: number) =>
    ((said) =>
      !said || JUST_CANTON.test(t)
        ? t
        : at && lang !== 'de' && /^\p{Lu}\p{Ll}/u.test(said) && said !== t
          ? low(said)
          : said)(say(t) ?? (/^\p{Ll}+$/u.test(t) ? say(up(t)) : null));
  function say(text: string): string | null {
    if (text.startsWith('· ')) return ((t) => t && `· ${t}`)(say(text.slice(2)));
    const own = exact(text, words);
    if (own !== null) return own;
    if (unitsOnly(text.replace(NUM, '{1}'))) return text;
    const named = NAMED.exec(text),
      word = named && words(up(named[1])),
      day = DAY.exec(text) ?? YEAR.exec(text),
      first = day && say(day[1]);
    if (word) return `${word} ${named[2]}`;
    if (first) return `${first} ${day[2]}`;
    const town = CANTON.exec(text),
      canton = town && (words(town[2]) ?? town[2]);
    if (canton) return `${town[1]}, ${canton}`;
    const said = direction(text, words) ?? split(text, PARTS);
    if (said !== null) return said;
    for (const [re, key] of frames) {
      const m = re.exec(text);
      if (m)
        return words(key)!.replace(/\{([a-g])\}(\.?)/g, (_, c: string, dot: string, at: number) =>
          ((t) => (t.endsWith('.') ? t : t + dot))(thing(m[c.charCodeAt(0) - 96], at)),
        );
    }
    return split(text, LISTS);
  }
  return say;
}
