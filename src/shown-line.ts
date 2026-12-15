// Maps an engine Line ({ name, category, mode }) to badge parts and formatted label without repeating category.
import { Mode } from './gen/kante/v1/engine_api.js';
import { categoryMode } from './line-colors.ts';
import { kindOfMode, type VehicleKind } from './vehicle-kind.ts';

const PLAIN_CATEGORY: Record<VehicleKind, string> = { train: 'R', tram: 'T', bus: 'B', boat: 'BAT', cable: 'FUN' };
export interface LineParts { category: string; number: string; label?: string }

export function lineParts(line: { name?: string; category?: string; mode?: Mode } | null | undefined): LineParts {
  const mode = kindOfMode(line?.mode), name = line?.name || '', category = (line?.category || '').toUpperCase();
  if (categoryMode(category) !== mode) return name ? { category: PLAIN_CATEGORY[mode], number: name, label: name } : { category: PLAIN_CATEGORY[mode], number: '' };
  if (line?.mode === Mode.BUS || line?.mode === Mode.TRAM) return { category, number: name };
  return { category, number: category && name.toUpperCase().startsWith(category) ? name.slice(category.length).trim() : name };
}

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
