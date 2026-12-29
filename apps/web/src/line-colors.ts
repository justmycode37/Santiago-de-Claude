import { LINE_COLOR_DATA } from '../../../shared/lines/operators.mts';
import { colorsOf, contrast, FALLBACK, trams, type LineColor, type LineKind } from '../../../shared/lines/palette.mts';
import { Mode } from './kante-api.ts';
export { colorsOf, contrast, type LineColor };
export const categoryMode = (category: string | null | undefined): 'train' | 'tram' | 'bus' | 'boat' | 'cable' =>
  ((c) =>
    /^(IC|ICE|ICN|IR|IRE|EC|EN|EXT|NJ|RE|R|RB|S|SN|PE|TGV|RJ|RJX|GEX|BEX|VAE|TER)$/.test(c)
      ? 'train'
      : /^(T|TRAM|M)$/.test(c)
        ? 'tram'
        : /^(BAT|FAE|BAV)$/.test(c)
          ? 'boat'
          : /^(FUN|PB|GB|SL|LB|ASC)$/.test(c)
            ? 'cable'
            : 'bus')((category || '').toUpperCase());
const APP_MODE: Partial<Record<Mode, ReturnType<typeof categoryMode>>> = {
  [Mode.RAIL]: 'train',
  [Mode.RACK]: 'train',
  [Mode.TRAM]: 'tram',
  [Mode.METRO]: 'tram',
  [Mode.BOAT]: 'boat',
  [Mode.FUNICULAR]: 'cable',
  [Mode.CABLEWAY]: 'cable',
  [Mode.LIFT]: 'cable',
};
const PLAIN_CATEGORY = { train: 'R', tram: 'T', bus: 'B', boat: 'BAT', cable: 'FUN' };
/** The category to show a line by: its own, or its mode's plain one where its own says another mode (the Rigi's "CC", a rack railway: "R"). */
export const shownCategory = (mode: Mode | null | undefined, category: string | null | undefined): string =>
  ((m) => (m && categoryMode(category) !== m ? PLAIN_CATEGORY[m] : category || ''))(
    mode ? APP_MODE[mode] || 'bus' : null,
  );
export const routeColors = (color: string) => ({
  color,
  edge: contrast(color, '#FFFFFF') >= 3 ? '#FFFFFF' : '#151C26',
  dedge: contrast(color, '#10151E') >= 3 ? '#10151E' : '#F5F7FC',
});
const refOf = (s: string) =>
  s
    .replace(/\s+/g, '')
    .toUpperCase()
    .replace(/^0+(?=\d)/, '');
const known = new Map<string, LineColor>();
function zurichTramColor(operator: string, ref: string) {
  const tram = trams[operator];
  const num = tram && /^(?:T(?:RAM)?|M)(\d+)$/.exec(refOf(ref))?.[1];
  return num ? tram[refOf(num)] : undefined;
}
const lineTo = (entry: string, to: string | null | undefined) =>
  ((ends) =>
    entry
      .split('|')
      .map((l) => l.split('@'))
      .find(([, places]) => places.split(';').some((p) => ends.includes(p)))?.[0] || '')((to || '').split(' | '));
export function lineColorOf(
  operator: string | null | undefined,
  refs: string[],
  kind: LineKind,
  to?: string | null,
): LineColor {
  const op = (operator || '').trim().toLowerCase(),
    of = LINE_COLOR_DATA[op];
  let entry = (refs.length && zurichTramColor(op, refs[0])) || (of && refs.map((r) => of[refOf(r)]).find(Boolean));
  if (entry?.includes('@')) entry = lineTo(entry, to);
  entry ||= of?.['*'];
  if (!entry) return FALLBACK[kind];
  const [bg, text] = entry.split(' ');
  return known.get(entry) ?? known.set(entry, colorsOf('#' + bg, text ? '#' + text : null)).get(entry)!;
}
