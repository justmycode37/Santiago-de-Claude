import { LINE_COLOR_DATA } from './line-color-data.ts';

export function categoryMode(category: string | null | undefined): 'train' | 'tram' | 'bus' | 'boat' | 'cable' {
  const c = (category || '').toUpperCase();
  if (/^(IC|ICE|ICN|IR|IRE|EC|EN|EXT|NJ|RE|R|RB|S|SN|PE|TGV|RJ|RJX|GEX|BEX|VAE|TER)$/.test(c)) return 'train';
  if (/^(T|TRAM|M)$/.test(c)) return 'tram';
  if (/^(BAT|FAE|BAV)$/.test(c)) return 'boat';
  if (/^(FUN|PB|GB|SL|LB|ASC)$/.test(c)) return 'cable';
  return 'bus';
}

export interface LineColor {
  bg: string;
  fg: string;
  line: string;
  dline: string;
  edge: string;
  dedge: string;
}

type LineKind = 'sbb' | 'plain';

const WHITE = '#FFFFFF', INK = '#14161A', NIGHT = '#16191E', SBB_RED = '#EB0000', PLAIN = '#5B6370';
const channels = (hex: string) => [1, 3, 5].map((i) => parseInt(hex.slice(i, i + 2), 16));

function luminance(hex: string) {
  const [r, g, b] = channels(hex).map((v) => (v / 255 <= 0.03928 ? v / 255 / 12.92 : ((v / 255 + 0.055) / 1.055) ** 2.4));
  return 0.2126 * r + 0.7152 * g + 0.0722 * b;
}

export function contrast(a: string, b: string) {
  const la = luminance(a), lb = luminance(b);
  return (Math.max(la, lb) + 0.05) / (Math.min(la, lb) + 0.05);
}

function mix(a: string, b: string, t: number) {
  const ca = channels(a), cb = channels(b);
  return '#' + ca.map((v, i) => Math.round(v + (cb[i] - v) * t).toString(16).padStart(2, '0')).join('').toUpperCase();
}

const grey = (hex: string) => { const c = channels(hex); return Math.max(...c) - Math.min(...c) < 30; };

function onGround(colour: string, fg: string, ground: string, to: string, enough: number, target: number) {
  if (contrast(colour, ground) >= enough) return colour;
  if (grey(colour)) return contrast(fg, ground) >= 3 ? fg : to;
  for (let t = 0.1; t < 1; t += 0.1) { const c = mix(colour, to, t); if (contrast(c, ground) >= target) return c; }
  return to;
}

export function colorsOf(bg: string, text?: string | null): LineColor {
  const fg = text && contrast(bg, text) >= 3 ? text : contrast(bg, WHITE) >= 3 ? WHITE : INK;
  return {
    bg, fg,
    line: onGround(bg, fg, WHITE, INK, 1.25, 1.45),
    dline: onGround(bg, fg, NIGHT, '#F2F3F5', 2, 2.6),
    edge: contrast(bg, WHITE) < 1.25 ? mix(bg, fg, 0.45) : '',
    dedge: contrast(bg, NIGHT) < 1.6 ? mix(bg, fg, 0.45) : '',
  };
}

const FALLBACK: Record<LineKind, LineColor> = { sbb: colorsOf(SBB_RED), plain: colorsOf(PLAIN) };
const refOf = (s: string) => s.replace(/\s+/g, '').toUpperCase().replace(/^0+(?=\d)/, '');
const known = new Map<string, LineColor>();

function lineTo(entry: string, to: string | null | undefined) {
  const ends = (to || '').split(' | ');
  for (const line of entry.split('|')) {
    const [colour, places] = line.split('@');
    if (places.split(';').some((p) => ends.includes(p))) return colour;
  }
  return '';
}

export function lineColorOf(operator: string | null | undefined, refs: string[], kind: LineKind, to?: string | null): LineColor {
  const of = LINE_COLOR_DATA[(operator || '').trim().toLowerCase()];
  let entry = of && refs.map((r) => of[refOf(r)]).find(Boolean);
  if (entry?.includes('@')) entry = lineTo(entry, to);
  entry = entry || of?.['*'];
  if (!entry) return FALLBACK[kind];
  let c = known.get(entry);
  if (!c) {
    const [bg, text] = entry.split(' ');
    known.set(entry, c = colorsOf('#' + bg, text ? '#' + text : null));
  }
  return c;
}
