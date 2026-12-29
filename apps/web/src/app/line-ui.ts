// Lightweight line formatting & color helpers shared by shell/now & app (keeps journey-steps.ts out of frame.ts).
import { categories } from '../../../../shared/lines/categories.mts';
import { categoryMode as modeOf, lineColorOf, type LineColor } from '../line-colors.ts';
import type { StopCall } from '../kante-api.ts';
import { lookIs13 } from '../shell/look.ts';

export type LineMode = 'train' | 'tram' | 'bus' | 'boat' | 'cable';
export interface LineLike {
  category?: string | null;
  number?: string | null;
  operator?: string | null;
  to?: string | null;
}
export { modeOf };

export { kDur } from '../util.ts';
export const nounOf = (mode: LineMode) =>
  mode === 'train' || mode === 'cable' ? 'Platform' : mode === 'boat' ? 'Pier' : 'Bay';
export const platformWord = (j: LineLike) => nounOf(modeOf(j.category));
const COMPASS8 = ['north', 'north-east', 'east', 'south-east', 'south', 'south-west', 'west', 'north-west'];
export const platformOf = (stop: StopCall) => (stop.quay?.label || '') + (stop.quay?.sectors || '') || '–';
export const compassWord = (deg: number) => COMPASS8[Math.round((((deg % 360) + 360) % 360) / 45) % 8];
export const cap = (s: string) => s.charAt(0).toUpperCase() + s.slice(1),
  levelShort = (l: number) => (l < 0 ? `−${-l}` : String(l));
export function splitPlatform(p: string | null | undefined): { num: string; sectors: string } {
  const m = /^(\d+)\s*([A-Z](?:\s*-\s*[A-Z])?|[A-Z]{2,})$/i.exec(p || ''),
    s = m ? m[2].toUpperCase().replace(/\s*-\s*/, '–') : '';
  return m
    ? { num: m[1], sectors: !s.includes('–') && s.length > 1 ? `${s[0]}–${s[s.length - 1]}` : s }
    : { num: p || '', sectors: '' };
}

export function lineColor(j: LineLike): LineColor {
  const cat = (j.category || '').toUpperCase(),
    num = String(j.number || ''),
    numbered = /[A-Za-z0-9]/.test(num),
    long = categories.longDistance.includes(cat),
    red = long || categories.fastRegional.includes(cat) || (!numbered && modeOf(cat) === 'train');
  return lineColorOf(
    j.operator,
    long || !numbered ? [] : [cat + num, num],
    lookIs13() ? 'calm' : red ? 'sbb' : 'plain',
    j.to,
  );
}

export function lineVars<E extends HTMLElement>(el: E, j: LineLike, c = lineColor(j)) {
  (
    [
      ['--lc', c.bg],
      ['--lf', c.fg],
      ['--ll', c.line],
      ['--ldl', c.dline],
      ['--le', c.edge],
      ['--lde', c.dedge],
    ] as const
  ).forEach(([k, v]) => (v ? el.style.setProperty(k, v) : el.style.removeProperty(k)));
  return el;
}

export const lineLabel = (
  j: LineLike,
  c = (j.category || '').toUpperCase(),
  n = /[A-Za-z0-9]/.test(j.number || '') ? String(j.number).replace(/^0+(?=\d)/, '') : '',
) =>
  !n || (lookIs13() && n.toUpperCase() === c)
    ? c
    : categories.joined.includes(c)
      ? c + n
      : categories.spaced.includes(c)
        ? `${c} ${n}`
        : categories.unprefixed.includes(c)
          ? n
          : `${c} ${n}`.trim();
