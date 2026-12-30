// Lightweight line formatting & color helpers shared by shell/now & app (keeps journey-steps.ts out of frame.ts).
import { categoryMode as modeOf, badgeColor, lineBadge } from '../line-colors.ts';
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
export { splitPlatform } from '../station-identity.ts';

export const lineColor = (j: LineLike) => badgeColor(j, lookIs13());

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

export const lineLabel = (j: LineLike) => lineBadge(j.category, j.number).label;
