// Pure bridge structural geometry helpers (spans, arches, towers, cables).
export const CABLE_LOW = 1.5;
type CableKind = 'suspension' | 'cable-stayed';
export function nodesOf(fixed: number[], every: number, min = 1): number[] {
  const out = fixed.slice(0, 1);
  for (let i = 1; i < fixed.length; i++) {
    const a = fixed[i - 1], b = fixed[i], n = Math.max(min, Math.round((b - a) / every));
    for (let j = 1; j <= n; j++) out.push(j === n ? b : a + ((b - a) * j) / n);
  }
  return out;
}
export const archRise = (c: number, room: number, r = Math.min(c / 2, room)): number | null => (c > 0 && r >= 2 && r >= c / 5 ? r : null);
export function archCurve(c: number, r: number, k: number): [number, number][] {
  const R = ((c * c) / 4 + r * r) / (2 * r), a = Math.atan2(c / 2, R - r);
  return Array.from({ length: k + 1 }, (_, i): [number, number] =>
    !i ? [0, 0] : i === k ? [c, 0] : [c / 2 + R * Math.sin(-a + (2 * a * i) / k), r - R + R * Math.cos(-a + (2 * a * i) / k)]);
}
export const towersOf = (s: CableKind, len: number): number[] => (s === 'suspension' ? [len / 5, (4 * len) / 5] : len < 150 ? [len / 2] : [len / 4, (3 * len) / 4]);
export const towerHeight = (s: CableKind, len: number, towers: number[]): number => s === 'suspension'
  ? (towers.at(-1)! - towers[0]) / 8 + CABLE_LOW
  : Math.max(6, 0.4 * Math.max(towers[0], len - towers.at(-1)!, ...towers.slice(1).map((t, i) => (t - towers[i]) / 2)));
export function cableZ(s: number, len: number, [a, b]: number[], top: number): number {
  if (s <= a) return a > 0 ? top * (Math.max(0, s) / a) ** 2 : top;
  if (s >= b) return len > b ? top * (Math.max(0, len - s) / (len - b)) ** 2 : top;
  return CABLE_LOW + (top - CABLE_LOW) * ((2 * (s - a)) / (b - a) - 1) ** 2;
}
