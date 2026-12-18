// The names of a station's places and ways out (stations3d/*.solid.js) are names off the map ("Bahnhofshalle",
// "Rue du Simplon") with, often, our own English words to tell them apart ("RBS station", "Main underpass",
// "Bahnhof Süd (south underpass)"). The page's translation (src/translate.ts) may have those words, never the names.

/** Our words in these names (tools/build_station3d.py): said in the app's language. */
const OURS = new Set(('underpass overpass footbridge bridge tunnel passage gallery concourse hall forecourt promenade plaza '
  + 'terrace deck island portal ramp stairs steps lift lifts escalator exit entrance doors door path footpath '
  + 'sidewalk crossing access building station stop stops terminal bus tram ferry pier bay bays platform '
  + 'platforms tracks railway parking car cycle foot main central middle lower upper sunken underground '
  + 'provisional harbour lake village town centre tower top end side hillside north south east west '
  + 'north-east north-west south-east south-west northbound southbound to and the from of under along towards '
  + 'across road former eastbound westbound east-bound west-bound zebra wing unnumbered southeast south-bound '
  + 'north-bound skybridge public passages mouth lakeside hub historic gondola elevator edges edge cycleway '
  + 'canopy boats atrium arcade viaduct park breezeway riverbank canopies street streets underpasses').split(' '));
/** Also names, spelled with a capital (Passage des Grottes, Promenade de Castellane, Tunnel Pedonale di Besso, Bahnhof-Park). */
const NAMES_TOO = new Set(['Passage', 'Promenade', 'Plaza', 'Tunnel', 'Terminal', 'Gallery', 'Park']);
/** Neither: a bay's letter, a number, a range ("A–D", "49/50"). */
const NEUTRAL = /^(?:[A-Z]|[\d/.]+|[A-Z\d]{1,2}[–-][A-Z\d]{1,2})$/;

const ours = (w: string) => OURS.has(w.toLowerCase()) && !NAMES_TOO.has(w);
const lower = (w: string) => w === w.toLowerCase();

/** `text` in parts: our words as strings, the names `{ name }`. Inside brackets each word is ours or a name; outside,
 *  a name is all a name unless every word is ours ("Main underpass"), but for our words in small letters after it
 *  ("RBS station"). */
export function placeWords(text: string): (string | { name: string })[] {
  const out: (string | { name: string })[] = [];
  const put = (s: string, name: boolean) => {
    const last = out[out.length - 1];
    if (last != null && (typeof last !== 'string') === name) {
      if (typeof last === 'string') out[out.length - 1] = last + s; else last.name += s;
    } else out.push(name ? { name: s } : s);
  };
  // (bracketed words, and the parts of "Bahnhofplatz / Main underpass", each on its own)
  for (const seg of (text.match(/\([^()]*\)?|[^()]+|\)/g) || []).flatMap((s) => (s.startsWith('(') ? [s] : s.split(/(?<= \/ )/)))) {
    const toks = seg.split(/([\s,&/()]+)/).filter(Boolean);
    const words = toks.filter((t) => !/^[\s,&/()]+$/.test(t) && !NEUTRAL.test(t));
    let name: boolean[];
    if (seg.startsWith('(') || words.every(ours)) name = toks.map((t) => !ours(t));
    else {
      // our words in small letters at its end
      let from = toks.length;
      for (let k = toks.length - 1; k >= 0; k--) {
        const t = toks[k];
        if (/^[\s,&/()]+$/.test(t) || NEUTRAL.test(t)) continue;
        if (ours(t) && lower(t)) from = k; else break;
      }
      name = toks.map((_, k) => k < from);
    }
    // separators and neutral words go with what is before them (at the start: after them)
    let prev: boolean | null = null;
    toks.forEach((t, k) => {
      const glue = /^[\s,&/()]+$/.test(t) || NEUTRAL.test(t);
      const n = glue ? (prev ?? name.slice(k).find((_, j) => !/^[\s,&/()]+$/.test(toks[k + j]) && !NEUTRAL.test(toks[k + j])) ?? false) : name[k];
      put(t, n);
      if (!glue) prev = name[k];
    });
  }
  return out;
}
