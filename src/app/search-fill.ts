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
