// The web draws these on demand. The native builds and journey cards prepare each distinct colour once.
import { LINE_COLOR_DATA } from './operators.mts';

export interface LineColor {
  bg: string;
  fg: string;
  line: string;
  dline: string;
  edge: string;
  dedge: string;
}
export type LineKind = 'sbb' | 'plain' | 'calm';
const WHITE = '#FFFFFF',
  INK = '#14161A',
  NIGHT = '#16191E',
  SBB_RED = '#EB0000',
  PLAIN = '#5B6370';
const channels = (hex: string) => [1, 3, 5].map((i) => parseInt(hex.slice(i, i + 2), 16));
function luminance(hex: string) {
  const [r, g, b] = channels(hex)
    .map((v) => v / 255)
    .map((x) => (x <= 0.03928 ? x / 12.92 : ((x + 0.055) / 1.055) ** 2.4));
  return 0.2126 * r + 0.7152 * g + 0.0722 * b;
}
export function contrast(a: string, b: string) {
  const x = luminance(a),
    y = luminance(b);
  return (Math.max(x, y) + 0.05) / (Math.min(x, y) + 0.05);
}
function mix(a: string, b: string, t: number, divisor = 1) {
  const target = channels(b);
  return (
    '#' +
    channels(a)
      .map((v, i) =>
        Math.round(v + ((target[i] - v) * t) / divisor)
          .toString(16)
          .padStart(2, '0'),
      )
      .join('')
      .toUpperCase()
  );
}
function onGround(
  colour: string,
  fg: string,
  ground: string,
  to: string,
  enough: number,
  target: number,
  android: boolean,
) {
  if (contrast(colour, ground) >= enough) return colour;
  const rgb = channels(colour);
  if (Math.max(...rgb) - Math.min(...rgb) < 30) return contrast(fg, ground) >= 3 ? fg : to;
  // Keep the original rounding at half-channel boundaries on each platform.
  for (let i = 1, t = 0.1; i < 10; i++, t += 0.1) {
    const c = mix(colour, to, android ? i : t, android ? 10 : 1);
    if (contrast(c, ground) >= target) return c;
  }
  return to;
}
export function colorsOf(bg: string, text?: string | null, android = false): LineColor {
  const minimum = android ? 3 : 4.5,
    fg =
      text && contrast(bg, text) >= minimum
        ? text
        : contrast(bg, WHITE) >= minimum
          ? WHITE
          : android || contrast(bg, INK) >= minimum
            ? INK
            : '#000000';
  return {
    bg,
    fg,
    line: onGround(bg, fg, WHITE, INK, 1.25, 1.45, android),
    dline: onGround(bg, fg, NIGHT, '#F2F3F5', 2, 2.6, android),
    edge: contrast(bg, WHITE) < 1.25 ? mix(bg, fg, 0.45) : '',
    dedge: contrast(bg, NIGHT) < 1.6 ? mix(bg, fg, 0.45) : '',
  };
}
/** The new look's, as in the iPhone app: one calm petrol for every line without a colour of its own. */
const PETROL: LineColor = { bg: '#176B87', fg: WHITE, line: '#176B87', dline: '#65B5CE', edge: '', dedge: '' };
export const FALLBACK: Record<LineKind, LineColor> = { sbb: colorsOf(SBB_RED), plain: colorsOf(PLAIN), calm: PETROL };

const VBZ = 'verkehrsbetriebe zürich',
  VBZ_INFO = 'verkehrsbetriebe zürich info+',
  VBG = 'verkehrsbetriebe glattal';

// An operator can run a bus and a tram with the same number. Keep the tram aliases separate.
// Glattal runs the 12. INFO+ supplies today's colours under the other name and vice versa.
export const trams: Record<string, Record<string, string>> = { [VBZ]: {}, [VBG]: {}, [VBZ_INFO]: {} };
for (const op of [VBZ, VBG, VBZ_INFO]) {
  for (const [n, colour] of Object.entries(LINE_COLOR_DATA[op] ?? {})) {
    const current = n === '12' ? VBG : VBZ;
    if (op === VBZ_INFO) trams[current][n] = colour;
    else if (op === current) trams[VBZ_INFO][n] = colour;
  }
}
trams[VBZ]['6'] = trams[VBZ_INFO]['6'] = 'D89D3E';

// Keep the order of alternatives. When a train splits, two destinations can match.
export function choices(entry: string) {
  return entry.split('|').map((row) => {
    const [color, ends] = row.split('@');
    return { color, ends: ends?.split(';') };
  });
}
