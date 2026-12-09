// ---- The ↖ beside a suggestion: its name goes into the search box, and you type on from there (search-pins.ts
//      fillButton()). Nothing is picked and the keyboard stays: "Kramg" → ↖ on "Kramgasse 12" → "Kramgasse ", then
//      the house number you want. Most useful when setting Home, whose number is rarely the one suggested first.
//      No imports: tools/test_search_fill.mts runs it in Node. ----

// A house number at the end of an address: "12", "12a", "12bis", "12.1", "3/5", "7-9"
const HOUSE_NUMBER = /^(.*?\D)\s+\d+\s*[a-z]{0,3}(?:\s*[./-]\s*\d+\s*[a-z]?)?$/iu;

/** What ↖ puts in the box for a suggestion called `title` of `kind`, while `typed` is in the box. An address
 *  without its house number while no number has been typed yet (so the one you want can follow); else the whole
 *  name. Always with a space after it, ready for the next word. */
export function fillText(title: string, kind: string, typed: string): string {
  const name = title.replace(/\s+/g, ' ').trim();
  if (!name) return typed;
  if (kind === 'address' && !/\d/.test(typed)) {
    const m = HOUSE_NUMBER.exec(name);
    if (m && m[1].trim().length >= 2) return `${m[1].trim()} `;
  }
  return `${name} `;
}
