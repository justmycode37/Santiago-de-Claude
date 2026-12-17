// Pure bridge structural geometry helpers (spans, arches, towers, cables).
export const CABLE_LOW = 1.5;

export function nodesOf(fixed: number[], every: number, min = 1): number[] {
  const out = fixed.length ? [fixed[0]] : [];
  for (let i = 1; i < fixed.length; i++) {
    const a = fixed[i - 1], b = fixed[i], n = Math.max(min, Math.round((b - a) / every));
    for (let j = 1; j <= n; j++) out.push(j === n ? b : a + ((b - a) * j) / n);
  }
  return out;
}

export const archRise = (c: number, room: number): number | null => {
  const r = Math.min(c / 2, room);
  return c > 0 && r >= 2 && r >= c / 5 ? r : null;
};

export function archCurve(c: number, r: number, k: number): [number, number][] {
  const R = ((c * c) / 4 + r * r) / (2 * r), a = Math.atan2(c / 2, R - r), out: [number, number][] = [];
  for (let i = 0; i <= k; i++) {
    const f = -a + (2 * a * i) / k;
    out.push(i === 0 ? [0, 0] : i === k ? [c, 0] : [c / 2 + R * Math.sin(f), r - R + R * Math.cos(f)]);
  }
  return out;
}

export const towersOf = (structure: 'suspension' | 'cable-stayed', len: number): number[] =>
  structure === 'suspension' ? [len / 5, (4 * len) / 5] : len < 150 ? [len / 2] : [len / 4, (3 * len) / 4];

export function towerHeight(structure: 'suspension' | 'cable-stayed', len: number, towers: number[]): number {
  if (structure === 'suspension') return (towers[towers.length - 1] - towers[0]) / 8 + CABLE_LOW;
  let reach = Math.max(towers[0], len - towers[towers.length - 1]);
  for (let i = 1; i < towers.length; i++) reach = Math.max(reach, (towers[i] - towers[i - 1]) / 2);
  return Math.max(6, reach * 0.4);
}

export function cableZ(s: number, len: number, towers: number[], top: number): number {
  const [a, b] = towers;
  if (s <= a) return a > 0 ? top * (Math.max(0, s) / a) ** 2 : top;
  if (s >= b) return len > b ? top * (Math.max(0, len - s) / (len - b)) ** 2 : top;
  const u = (2 * (s - a)) / (b - a) - 1;
  return CABLE_LOW + (top - CABLE_LOW) * u * u;
}
