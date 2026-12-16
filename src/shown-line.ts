// Shared engine-line -> UI { category, number, label? } & label formatter for rides, departures, and live vehicles.
// Uses engine `mode` as ground truth so non-Swiss categories (e.g. "FEX", "M41") keep the right vehicle icon and text.
import { Mode } from './gen/kante/v1/engine_api.js';
import { categoryMode } from './line-colors.ts';
import { kindOfMode, type VehicleKind } from './vehicle-kind.ts';

const PLAIN_CATEGORY: Record<VehicleKind, string> = { train: 'R', tram: 'T', bus: 'B', boat: 'BAT', cable: 'FUN' };
export interface LineParts { category: string; number: string; label?: string }

/** Map engine line to UI category/number (with `label` override if category disagrees with engine mode). */
export function lineParts(line: { name?: string; category?: string; mode?: Mode } | null | undefined): LineParts {
  const mode = kindOfMode(line?.mode), name = line?.name || '', category = (line?.category || '').toUpperCase();
  if (categoryMode(category) !== mode) return name ? { category: PLAIN_CATEGORY[mode], number: name, label: name } : { category: PLAIN_CATEGORY[mode], number: '' };
  if (line?.mode === Mode.BUS || line?.mode === Mode.TRAM) return { category, number: name };
  return { category, number: category && name.toUpperCase().startsWith(category) ? name.slice(category.length).trim() : name };
}
/** Format display label (e.g. "IC 8", "S7", "U2", "31"), stripping leading zeros and avoiding duplicate category prefixes. */
export function lineLabel(j: { category?: string | null; number?: string | null; label?: string | null }): string {
  if (j.label) return j.label;
  const c = (j.category || '').toUpperCase();
  const n = /[A-Za-z0-9]/.test(j.number || '') ? String(j.number).replace(/^0+(?=\d)/, '') : '';
  if (!n) return c;
  if (c && n.toUpperCase().startsWith(c) && !/[A-Za-z]/.test(n.charAt(c.length))) return n;
  if (/^(S|SN|U|R|RE|IR|IC|EC|ICE)$/.test(c)) return /^(S|SN|U)$/.test(c) ? c + n : `${c} ${n}`;
  if (c === 'B' || c === 'T' || c === 'BUS' || c === 'TRAM' || c === 'STR') return n;
  return `${c} ${n}`.trim();
}
