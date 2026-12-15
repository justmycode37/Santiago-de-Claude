// ---------- How a bridge is built, as bridge-3d.ts draws it by its structure (docs/map-terrain.md) ----------
// The few shapes a bridge's structure is drawn with: where its supports, panels, hangers and towers are along it, an
// arch's curve under the deck, a main cable's sag. Lengths in metres along the bridge, heights in metres. A map, not
// CAD: simple rules, the look of the thing. Pure: Node tests use it (tools/test_bridge_shapes.mts).

/** The points along a bridge between and at `fixed` ones (its ends, piers, towers: sorted), each stretch between two
 *  of them cut in equal parts about `every` m long (at least `min` of them). */
export function nodesOf(fixed: number[], every: number, min = 1): number[] {
  const out = fixed.length ? [fixed[0]] : [];
  for (let i = 1; i < fixed.length; i++) {
    const a = fixed[i - 1], b = fixed[i], n = Math.max(min, Math.round((b - a) / every));
    for (let j = 1; j <= n; j++) out.push(j === n ? b : a + ((b - a) * j) / n);
  }
  return out;
}

/** An arch's rise (m) over a clear span `c` (m), with `room` m from its crown down to the ground under it:
 *  a half circle where there is room, else a flatter segment down to the ground; null where that would be lower than
 *  2 m or flatter than a fifth of its span (drawn on beams there). */
export function archRise(c: number, room: number): number | null {
  const r = Math.min(c / 2, room);
  return c > 0 && r >= 2 && r >= c / 5 ? r : null;
}

/** A circular arch over a span `c` (m) rising `r` (m): k + 1 points [m along, m over its springing] from one springing
 *  to the other. */
export function archCurve(c: number, r: number, k: number): [number, number][] {
  const R = (c * c / 4 + r * r) / (2 * r), a = Math.atan2(c / 2, R - r), out: [number, number][] = [];
  for (let i = 0; i <= k; i++) {
    const f = -a + (2 * a * i) / k;
    out.push(i === 0 ? [0, 0] : i === k ? [c, 0] : [c / 2 + R * Math.sin(f), r - R + R * Math.cos(f)]);
  }
  return out;
}

/** Where a cable bridge `len` m long has its towers (m along it): a suspension bridge's two at a fifth and four fifths
 *  (its main span between them); a cable-stayed one's one in the middle, or from 150 m two at a quarter and three
 *  quarters. */
export function towersOf(structure: 'suspension' | 'cable-stayed', len: number): number[] {
  if (structure === 'suspension') return [len / 5, (4 * len) / 5];
  return len < 150 ? [len / 2] : [len / 4, (3 * len) / 4];
}

/** How high (m over the deck) a cable bridge's towers stand: a suspension bridge's main cable sags an eighth of its
 *  main span to CABLE_LOW over the deck; a cable-stayed bridge's stays reach out 2.5 times its towers' height. */
export function towerHeight(structure: 'suspension' | 'cable-stayed', len: number, towers: number[]): number {
  if (structure === 'suspension') return (towers[towers.length - 1] - towers[0]) / 8 + CABLE_LOW;
  // (a stay's reach: to the bridge's end, or halfway to the next tower)
  let reach = Math.max(towers[0], len - towers[towers.length - 1]);
  for (let i = 1; i < towers.length; i++) reach = Math.max(reach, (towers[i] - towers[i - 1]) / 2);
  return Math.max(6, reach * 0.4);
}
/** How low (m over the deck) a suspension bridge's main cable hangs in the middle of its main span. */
export const CABLE_LOW = 1.5;

/** A suspension bridge's main cable's height (m over the deck) at `s` m along it (`len` m long, its two towers
 *  `top` m high): a parabola between the towers, down to CABLE_LOW in the middle, and from each tower to the deck at
 *  the bridge's end. */
export function cableZ(s: number, len: number, towers: number[], top: number): number {
  const [a, b] = towers;
  if (s <= a) return a > 0 ? top * (Math.max(0, s) / a) ** 2 : top;
  if (s >= b) return len > b ? top * (Math.max(0, len - s) / (len - b)) ** 2 : top;
  const u = (2 * (s - a)) / (b - a) - 1; // −1 at a tower, 0 in the middle, 1 at the other
  return CABLE_LOW + (top - CABLE_LOW) * u * u;
}
