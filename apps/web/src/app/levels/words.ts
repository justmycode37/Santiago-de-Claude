// The names of the levels, as the stations' models have them in English: which words in them are ours, to be translated (shared/i18n), and which are names.

/** As they are in the dictionaries. The same in other letters ("Cable Car") is written like this. */
const OURS = [
  ...['Underpass', 'Underpasses', 'underpass', 'underpasses', 'Main underpass', 'West underpass', 'East underpass'],
  ...['North underpass', 'South underpass', 'Central underpass', 'NW underpass', 'Underground passage', 'Passages'],
  ...['Lower passages', 'Footbridge', 'Footbridges', 'South footbridge', 'East footbridge', 'West overpass'],
  ...['East Passerelle', 'bridge', 'Street level', 'Lower level', 'Upper level', 'level', 'Hall', 'Gallery'],
  ...['North lower gallery', 'plaza', 'lower plaza', 'Car park', 'upper deck', 'Bus', 'Tram', 'Bus terminal'],
  ...['Coach terminal', 'Ferry pier', 'Cable car', 'South exit', 'North access', 'North side', 'East'],
];
const KEYS = new Map([...OURS.map((k) => [k.toLowerCase(), k] as const), ...OURS.map((k) => [k, k] as const)]);
const keyOf = (t: string) => KEYS.get(t) ?? KEYS.get(t.toLowerCase());

/** As the engine tells it: `platform`, `platforms` and `level` go with a word of ours, a `place` is a name. */
export interface Said {
  kind: string;
  text: string;
}
export const nameOf = ({ kind, text }: Said) =>
  ({ platform: 'Platform ', platforms: 'Platforms ', level: 'Level ' })[kind]
    ? `${kind[0].toUpperCase()}${kind.slice(1)} ${text}`
    : text;

export type Part = string | { name: string };
/** A part of a name: one of ours, or a name with one of ours at its end ("Seestrasse underpass"), or before a letter ("Bus A/B"). */
function part(t: string): Part[] {
  const letter = /^(Bus|Tram) ([A-Z](?:\/[A-Z])*)$/.exec(t);
  if (letter) return [letter[1], ' ', { name: letter[2] }];
  const words = t.split(' ');
  for (let k = 0; k < words.length; k++) {
    const key = keyOf(words.slice(k).join(' '));
    if (key) return k ? [{ name: words.slice(0, k).join(' ') }, ' ', key] : [key];
  }
  return [{ name: t }];
}
/** Ours, each as it is looked up; the names; and what stands between them. */
export function wordsIn(name: string): Part[] {
  if (/^(Platforms? [\d–, ]+|Level [-−]?\d+|North & South underpasses)$/.test(name)) return [name];
  // (not between two letters: "Bus A/B")
  return name
    .split(/(\s*[,&()]\s*|\s+\/\s+|(?<=\p{Ll})\/(?=\p{L}))/u)
    .flatMap((t, i) => (!t ? [] : i % 2 ? [t] : part(t)));
}
