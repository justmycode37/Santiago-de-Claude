import { LINE_COLOR_DATA } from './line-color-data.ts';
import { Mode } from './kante-api.ts';
export interface LineColor {
  bg: string;
  fg: string;
  line: string;
  dline: string;
  edge: string;
  dedge: string;
}
type LineKind = 'sbb' | 'plain' | 'calm';
const WHITE = '#FFFFFF',
  INK = '#14161A',
  NIGHT = '#16191E',
  SBB_RED = '#EB0000',
  PLAIN = '#5B6370';
const VBZ = 'verkehrsbetriebe zürich',
  VBZ_INFO = 'verkehrsbetriebe zürich info+',
  VBG = 'verkehrsbetriebe glattal';
const channels = (hex: string) => [1, 3, 5].map((i) => parseInt(hex.slice(i, i + 2), 16));
const luminance = (hex: string) =>
  ((r, g, b) => 0.2126 * r + 0.7152 * g + 0.0722 * b)(
    ...(channels(hex).map((v) => (v / 255 <= 0.03928 ? v / 255 / 12.92 : ((v / 255 + 0.055) / 1.055) ** 2.4)) as [
      number,
      number,
      number,
    ]),
  );
const mix = (a: string, b: string, t: number) =>
  ((ca, cb) =>
    '#' +
    ca
      .map((v, i) =>
        Math.round(v + (cb[i] - v) * t)
          .toString(16)
          .padStart(2, '0'),
      )
      .join('')
      .toUpperCase())(channels(a), channels(b));
const grey = (hex: string) => ((c) => Math.max(...c) - Math.min(...c) < 30)(channels(hex));
function onGround(colour: string, fg: string, ground: string, to: string, enough: number, target: number) {
  if (contrast(colour, ground) >= enough) return colour;
  if (grey(colour)) return contrast(fg, ground) >= 3 ? fg : to;
  for (let t = 0.1; t < 1; t += 0.1) {
    const c = mix(colour, to, t);
    if (contrast(c, ground) >= target) return c;
  }
  return to;
}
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
export const contrast = (a: string, b: string) =>
  ((la, lb) => (Math.max(la, lb) + 0.05) / (Math.min(la, lb) + 0.05))(luminance(a), luminance(b));
export const routeColors = (color: string) => ({
  color,
  edge: contrast(color, WHITE) >= 3 ? WHITE : '#151C26',
  dedge: contrast(color, '#10151E') >= 3 ? '#10151E' : '#F5F7FC',
});
export function colorsOf(bg: string, text?: string | null): LineColor {
  const fg =
    text && contrast(bg, text) >= 4.5
      ? text
      : contrast(bg, WHITE) >= 4.5
        ? WHITE
        : contrast(bg, INK) >= 4.5
          ? INK
          : '#000000';
  return {
    bg,
    fg,
    line: onGround(bg, fg, WHITE, INK, 1.25, 1.45),
    dline: onGround(bg, fg, NIGHT, '#F2F3F5', 2, 2.6),
    edge: contrast(bg, WHITE) < 1.25 ? mix(bg, fg, 0.45) : '',
    dedge: contrast(bg, NIGHT) < 1.6 ? mix(bg, fg, 0.45) : '',
  };
}
/** The new look's, as in the iPhone app: one calm petrol for every line without a colour of its own. */
const PETROL: LineColor = { bg: '#176B87', fg: WHITE, line: '#176B87', dline: '#65B5CE', edge: '', dedge: '' };
const FALLBACK: Record<LineKind, LineColor> = { sbb: colorsOf(SBB_RED), plain: colorsOf(PLAIN), calm: PETROL };
const refOf = (s: string) =>
  s
    .replace(/\s+/g, '')
    .toUpperCase()
    .replace(/^0+(?=\d)/, '');
const known = new Map<string, LineColor>();
function zurichTramColor(operator: string, ref: string) {
  if (operator !== VBZ && operator !== VBZ_INFO && operator !== VBG) return;
  const num = /^(?:T(?:RAM)?|M)(\d+)$/.exec(refOf(ref))?.[1];
  if (!num) return;
  const n = refOf(num),
    current = n === '12' ? VBG : VBZ;
  if (n === '6' && (operator === VBZ || operator === VBZ_INFO)) return 'D89D3E';
  return operator === current
    ? LINE_COLOR_DATA[VBZ_INFO]?.[n]
    : operator === VBZ_INFO
      ? LINE_COLOR_DATA[current]?.[n]
      : undefined;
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
