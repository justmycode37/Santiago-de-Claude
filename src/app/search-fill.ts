// ---- The ↖ beside a suggestion: its name goes into the search box, and you type on from there (search-pins.ts
//      fillButton()). Nothing is picked and the keyboard stays: "Kramg" → ↖ on "Kramgasse 12" → "Kramgasse ", then
//      the house number you want. Most useful when setting Home, whose number is rarely the one suggested first.
//      No imports: tools/test_search_fill.mts runs it in Node. ----

// A house number at the end of an address: "12", "12a", "12 bis", "12quater", "3.1", "3/5", "7-9", "29,31", "12a-c",
// "12/14/16". Only a letter or bis/ter/quater may follow the digits, so a street whose name ends in a number and a
// word ("Rue du 1 Mai", "Route 12 Sud", "Avenue du 1er") is not taken for one.
const HOUSE_NUMBER = /^(.*\S)\s+(\d+(?:\s?(?:bis|ter|quater)|[a-z])?(?:\s*[./,-]\s*\d*[a-z]?)*)$/iu;
const numbers = (s: string) => s.match(/\d+/g) ?? [];

/** What ↖ puts in the box for a suggestion called `title` of `kind`, while `typed` is in the box. An address
 *  without its house number while no number of your own has been typed yet (so the one you want can follow); else
 *  the whole name. A number that is part of the street's name ("Rue du 31-Décembre") is not one of your own. Always
 *  with a space after it, ready for the next word. */
export function fillText(title: string, kind: string, typed: string): string {
  const name = title.replace(/\s+/g, ' ').trim();
  if (!name) return typed;
  const m = kind === 'address' ? HOUSE_NUMBER.exec(name) : null;
  if (m && m[1].length >= 2 && /\p{L}/u.test(m[1])) {
    // the numbers typed are the street's own while they are, in order, (the start of) the street's numbers; one
    // more, or another, is a house number of your own
    const inStreet = numbers(m[1]), mine = numbers(typed);
    const ownNumber = mine.length > inStreet.length || mine.some((n, i) => !inStreet[i].startsWith(n));
    if (!ownNumber) return `${m[1]} `;
  }
  return `${name} `;
}

/** Where an address lies, from its row's grey line ("8001 Zürich": a postcode and a town), for withPlace(); null for
 *  any other line or kind. */
export function placeOf(kind: string, subtitle: string | undefined): string | null {
  const t = (subtitle || '').replace(/\s+/g, ' ').trim();
  return kind === 'address' && /^\d{4} \S/.test(t) ? t : null;
}

/** What is searched for `text` after ↖ put `street` in the box from an address in `place`: while only a house number
 *  follows the street, the number in that town ("Bahnhofstrasse 10" → "Bahnhofstrasse 10 8001 Zürich"; away from
 *  it, another town's street of that name came first, and a tap saved the wrong Home). Anything else typed, or the
 *  street changed: the text as it is. */
export function withPlace(text: string, street: string, place: string): string {
  const t = text.replace(/\s+/g, ' ').trim(), st = street.replace(/\s+/g, ' ').trim();
  if (!st || t.length <= st.length || !onStreet(t, st)) return text;
  return /^ ?\d+ ?[a-z]?$/iu.test(t.slice(st.length)) ? `${t} ${place}` : text;
}
/** Whether `text` still begins with the filled `street` (else the town it came with is forgotten: the box was
 *  cleared or the street typed over, and a street typed again later is your own). */
export function onStreet(text: string, street: string): boolean {
  const t = text.replace(/\s+/g, ' ').trim(), st = street.replace(/\s+/g, ' ').trim();
  return !!st && t.slice(0, st.length).toLocaleLowerCase() === st.toLocaleLowerCase();
}
