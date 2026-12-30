import { rulesNow } from './rules.ts';
import type { Line } from './kante-api.ts';
export interface LineColor {
  bg: string;
  fg: string;
  line: string;
  dline: string;
  edge: string;
  dedge: string;
}
type LineKind = 'sbb' | 'plain' | 'calm';
import type { Shown, Palette, RouteEdges } from './types/rule-name.d.ts';

function query<T>(cache: Map<string, T>, request: object) {
  const key = JSON.stringify(request);
  const known = cache.get(key);
  if (known !== undefined) return known;
  const answer = rulesNow()!<T>('line', request);
  if (cache.size >= 2000) cache.clear();
  cache.set(key, answer);
  return answer;
}
const shown = new Map<string, Shown>(),
  colours = new Map<string, Palette>(),
  byValue = new Map<string, LineColor>();
/** An engine line, before separating its category from the name. */
export const showLine = (line: Partial<Line> | null | undefined, board?: string) =>
  query(shown, {
    show: {
      mode: line?.mode ?? 0,
      category: line?.category ?? '',
      name: line?.name ?? '',
      operator: line?.operator ?? '',
      board,
    },
  });
/** An already separated number, e.g. from a saved ride. */
export const lineBadge = (category?: string | null, number?: string | null) =>
  query(shown, { show: { category: category ?? '', number: number ?? '' } });
export const categoryMode = (category: string | null | undefined) => lineBadge(category).mode;

const rgb = (hex: string) => Number.parseInt(hex.slice(1), 16);
const hex = (value: number | null | undefined) =>
  value == null ? '' : '#' + value.toString(16).padStart(6, '0').toUpperCase();
const ratios = new Map<string, number>();
export const contrast = (a: string, b: string) => query(ratios, { contrast: [rgb(a), rgb(b)] });
const routes = new Map<string, RouteEdges>();
const rims = new Map<string, number>();
export function routeColors(color: string, subtle = false) {
  const edges = query(routes, { route: { color: rgb(color), subtle } });
  return { color, edge: hex(edges.light) || '#00000000', dedge: hex(edges.dark) || '#00000000' };
}
export const rimColor = (bg: string, fg: string, extra: boolean, dark: boolean) =>
  hex(query(rims, { rim: { bg: rgb(bg), fg: rgb(fg), extra, dark } }));

function palette(paint: object): LineColor {
  const p = query(colours, { paint });
  const k = JSON.stringify(p);
  let known = byValue.get(k);
  if (!known) {
    known = {
      bg: hex(p.bg),
      fg: hex(p.fg),
      line: hex(p.line),
      dline: hex(p.darkLine),
      edge: hex(p.edge),
      dedge: hex(p.darkEdge),
    };
    if (byValue.size >= 2000) byValue.clear();
    byValue.set(k, known);
  }
  return known;
}
export const colorsOf = (bg: string, text?: string | null) =>
  palette({ bg: rgb(bg), text: text ? rgb(text) : undefined });
export const lineColorOf = (operator: string | null | undefined, refs: string[], kind: LineKind, to?: string | null) =>
  palette({ operator: operator ?? '', refs, kind, to: to ?? '' });
export function badgeColor(
  j: { category?: string | null; number?: string | null; operator?: string | null; to?: string | null },
  calm: boolean,
) {
  return palette({
    category: j.category ?? '',
    number: j.number ?? '',
    operator: j.operator ?? '',
    to: j.to ?? '',
    kind: calm ? 'calm' : '',
  });
}
