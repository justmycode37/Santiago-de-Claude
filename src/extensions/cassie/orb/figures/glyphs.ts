/**
 * Numbers and short words for the orb to write, such as "CHF 300" or "10 %".
 *
 * A plain alphabet of single strokes: digits, capital letters and the signs an
 * amount needs. Each sign is the middle line of its strokes; the orb's blobs
 * line up along them and flow together into even, round-ended strokes.
 * Lower-case letters are written as capitals, and accents other than Ä, Ö and
 * Ü are dropped (É becomes E).
 */

import { pathLines } from './path.ts';

/** Height of a capital letter in the units the signs are drawn in. */
export const SIGN_HEIGHT = 7;

// Each sign as SVG path data: 0 is the top of a capital letter, 7 its foot.
// "M x y l 0 0" is a single point.
const ROUND = 'M2 0C.4 0 0 1.6 0 3.5C0 5.4.4 7 2 7C3.6 7 4 5.4 4 3.5C4 1.6 3.6 0 2 0';
const BOWL = 'M0 7V0H2.1C3.3 0 4 .8 4 1.9C4 3 3.3 3.8 2.1 3.8H0';
const SIGNS: Record<string, string> = {
  '0': ROUND,
  '1': 'M.2 1.7L2 0V7',
  '2': 'M.2 1.8C.2.7 1 0 2 0C3.1 0 3.8.7 3.8 1.8C3.8 3 3 3.9.2 7H4',
  '3': 'M.3 1.2C.7.4 1.3 0 2 0C3 0 3.7.7 3.7 1.7C3.7 2.7 3 3.3 1.8 3.3C3.1 3.3 3.9 4 3.9 5.1C3.9 6.2 3.1 7 2 7C1.1 7 .4 6.5.1 5.7',
  '4': 'M3.1 7V0L.1 4.9H4.1',
  '5': 'M3.6 0H.8L.5 3.1C1 2.7 1.5 2.5 2.1 2.5C3.2 2.5 3.9 3.4 3.9 4.7C3.9 6 3.1 7 2 7C1.1 7 .4 6.5.1 5.7',
  '6': 'M3.5.9C3.2.3 2.7 0 2.1 0C.8 0 .1 1.5.1 3.9C.1 5.9.8 7 2 7C3.1 7 3.9 6.1 3.9 4.8C3.9 3.6 3.1 2.8 2.1 2.8C1.1 2.8.3 3.5.1 4.4',
  '7': 'M.1 0H3.9L1.6 7',
  '8': 'M2 3.3C1 3.3.4 2.6.4 1.7C.4.7 1 0 2 0C3 0 3.6.7 3.6 1.7C3.6 2.6 3 3.3 2 3.3C.9 3.3.1 4 .1 5.1C.1 6.2.9 7 2 7C3.1 7 3.9 6.2 3.9 5.1C3.9 4 3.1 3.3 2 3.3',
  '9': 'M.5 6.1C.8 6.7 1.3 7 1.9 7C3.2 7 3.9 5.5 3.9 3.1C3.9 1.1 3.2 0 2 0C.9 0 .1.9.1 2.2C.1 3.4.9 4.2 1.9 4.2C2.9 4.2 3.7 3.5 3.9 2.6',
  A: 'M0 7L2.1 0L4.2 7M.8 4.7H3.4',
  B: 'M0 0V7H2.3C3.4 7 4 6.2 4 5.1C4 4 3.3 3.3 2.3 3.3H0M2.3 3.3C3.1 3.3 3.7 2.6 3.7 1.7C3.7.7 3.1 0 2.1 0H0',
  C: 'M3.8 1.4C3.4.5 2.8 0 2 0C.7 0 0 1.4 0 3.5C0 5.6.7 7 2 7C2.8 7 3.4 6.5 3.8 5.6',
  D: 'M0 0V7H1.6C3.2 7 4 5.6 4 3.5C4 1.4 3.2 0 1.6 0H0',
  E: 'M3.7 0H0V7H3.7M0 3.3H3.1',
  F: 'M0 7V0H3.7M0 3.3H3.1',
  G: 'M3.8 1.4C3.4.5 2.8 0 2 0C.7 0 0 1.4 0 3.5C0 5.6.7 7 2 7C3.2 7 3.9 6 3.9 4H2.2',
  H: 'M0 0V7M4 0V7M0 3.4H4',
  I: 'M0 0V7',
  J: 'M2.6 0V5.2C2.6 6.3 2.1 7 1.3 7C.6 7 .1 6.5 0 5.8',
  K: 'M0 0V7M3.8 0L0 4.2M1.4 2.9L4 7',
  L: 'M0 0V7H3.6',
  M: 'M0 7V0L2.4 4.6L4.8 0V7',
  N: 'M0 7V0L4 7V0',
  O: ROUND,
  P: BOWL,
  Q: `${ROUND}M2.6 5.4L4.2 7.4`,
  R: `${BOWL}M2 3.8L4 7`,
  S: 'M3.7 1.3C3.4.5 2.8 0 2 0C1 0 .3.7.3 1.7C.3 2.7 1 3.1 2 3.5C3.1 3.9 3.9 4.3 3.9 5.3C3.9 6.3 3.1 7 2 7C1.1 7 .4 6.5.1 5.6',
  T: 'M0 0H4M2 0V7',
  U: 'M0 0V4.9C0 6.2.8 7 2 7C3.2 7 4 6.2 4 4.9V0',
  V: 'M0 0L2 7L4 0',
  W: 'M0 0L1.3 7L2.7 1.5L4.1 7L5.4 0',
  X: 'M0 0L4 7M4 0L0 7',
  Y: 'M0 0L2 3.6L4 0M2 3.6V7',
  Z: 'M0 0H4L0 7H4',
  '.': 'M0 6.9l0 0',
  ',': 'M.5 6.7L0 8',
  ':': 'M0 2.6l0 0M0 6.9l0 0',
  "'": 'M.2 -.2V1.1',
  '%': 'M1 7L4.4 0M2.3 1.4A1.15 1.4 0 1 0 0 1.4A1.15 1.4 0 1 0 2.3 1.4M5.4 5.6A1.15 1.4 0 1 0 3.1 5.6A1.15 1.4 0 1 0 5.4 5.6',
  '+': 'M1.8 1.7V5.3M0 3.5H3.6',
  '-': 'M0 3.6H2.6',
  '=': 'M0 2.5H3.4M0 4.5H3.4',
  '/': 'M0 7L3 0',
  '!': 'M0 0V4.6M0 6.9l0 0',
  '?': 'M.1 1.6C.2.6 1 0 1.9 0C2.9 0 3.6.7 3.6 1.7C3.6 3 1.8 3.2 1.8 4.7M1.8 6.9l0 0',
  '<': 'M3 .8L0 3.5L3 6.2',
  '>': 'M0 .8L3 3.5L0 6.2',
  '(': 'M1.3 -.3C.3 1.6.3 5.4 1.3 7.3',
  ')': 'M0 -.3C1 1.6 1 5.4 0 7.3',
  x: 'M0 2L3 5.2M3 2L0 5.2',
};
// Letters with two dots: the letter itself and where its dots go.
const DOTTED: Record<string, readonly [string, number, number]> = {
  Ä: ['A', 1.1, 3.1],
  Ö: ['O', 1, 3],
  Ü: ['U', 1, 3],
};
// Other ways of writing the same sign.
const SAME: Record<string, string> = {
  '’': "'",
  '‘': "'",
  '`': "'",
  '–': '-',
  '—': '-',
  '−': '-',
  '×': 'x',
  '*': 'x',
};
/** Width of a blank between words and of the space between two signs, in the signs' units. */
const BLANK = 2.4,
  GAP = 2.1;

const isSign = (char: string) => Object.hasOwn(SIGNS, char) || Object.hasOwn(DOTTED, char);

/** The text as it will be written: capitals, only signs the alphabet has, blanks tidied. */
export function writtenText(text: string): string {
  let shown = '';
  for (const raw of text.normalize('NFC').toUpperCase()) {
    const char = Object.hasOwn(SAME, raw) ? SAME[raw] : raw;
    // Blanks, including the non-breaking ones often written inside amounts.
    if (/\s/.test(char)) shown += ' ';
    else if (isSign(char)) shown += char;
    else {
      // Drop an accent the alphabet does not have and keep the letter (É becomes E).
      const plain = char.normalize('NFD')[0];
      if (isSign(plain)) shown += plain;
    }
  }
  return shown.replace(/ +/g, ' ').trim();
}

/** Whether the alphabet can write this text as it stands, without leaving a sign out. */
export function canWrite(text: string): boolean {
  let signs = 0;
  for (const char of text.normalize('NFC')) if (!/\s/.test(char)) signs++;
  return signs > 0 && writtenText(text).replace(/ /g, '').length === signs;
}

interface Sign {
  lines: number[][];
  width: number;
}
const signCache = new Map<string, Sign>();

function sign(char: string): Sign {
  let found = signCache.get(char);
  if (!found) {
    const dotted = Object.hasOwn(DOTTED, char) ? DOTTED[char] : undefined;
    const lines = pathLines(dotted ? SIGNS[dotted[0]] : SIGNS[char], 0.35);
    // The two dots sit above the letter.
    if (dotted) lines.push([dotted[1], -1.3, dotted[1], -1.3], [dotted[2], -1.3, dotted[2], -1.3]);
    let width = 0;
    for (const line of lines)
      for (let i = 0; i < line.length; i += 2) width = Math.max(width, line[i]);
    found = { lines, width };
    signCache.set(char, found);
  }
  return found;
}

/**
 * The strokes of a text, laid out on one line from x = 0, in the signs' units
 * (a capital letter is SIGN_HEIGHT high, y runs down from its top).
 */
export function textLines(text: string): { lines: number[][]; width: number } {
  const lines: number[][] = [];
  let x = 0;
  let first = true;
  for (const char of writtenText(text)) {
    if (char === ' ') {
      x += BLANK;
      continue;
    }
    if (!first) x += GAP;
    first = false;
    const { lines: own, width } = sign(char);
    for (const line of own) lines.push(line.map((value, i) => (i % 2 ? value : value + x)));
    x += width;
  }
  return { lines, width: x };
}
