/**
 * Fluid: lets blobs that come close flow together into one solid shape, and
 * shows the exact shapes of a figure as far as its blobs have arrived.
 *
 * Every blob that is on its way to a shape or from one adds a soft hill of
 * "mass" to a grid laid over the picture. Where the hills add up to more than
 * a fixed level there is fluid, and the edge of the fluid is drawn as a smooth
 * outline. A single blob gives a small drop; many blobs side by side give one
 * solid shape with gently rounded corners.
 *
 * A blob's mass is the area it stands for. If blobs cover a region evenly, the
 * fluid's edge lies near the edge of that region, but only near it: corners
 * get round, joints swell, ends fall short. A figure therefore brings its exact
 * shapes along (its forms, see figures/ink.ts). They are cast onto the same
 * grid once, as a height that crosses the level exactly on their edge. What
 * the blobs still decide is how much of that height is there: at every point,
 * as much as the share of the shape's ink that has arrived around it (`wet`
 * against `soak`). So a shape fills as its blobs land, from where they land,
 * thins out as they leave, and with all of them in place it is the shape itself.
 */

import type { FigureForm } from './figures/ink.ts';
import type { OrbCanvas } from './orb-field.ts';

/** Grid cells along each side of the picture. */
const CELLS = 168;
const POINTS = CELLS + 1;
/** Height of the hills at which fluid begins. Evenly covered regions reach twice this. */
const LEVEL = 1;
/** Across this many cells on either side of a shape's edge, its height runs from nothing to twice the level. */
const EDGE_CELLS = 2;
/** The distance to a shape's edge is told this many cells to either side of it, and no further. */
const BAND_CELLS = 4;
/** No line of a shape is cast thinner than this many cells: it would fall between the grid points. */
const FINEST_CELLS = 1.2;
/**
 * A picture that is moved a little (see `trace`) is moved exactly at every so many columns
 * of each grid row and evenly in between. Along a row, what lies on a straight line then
 * stays on one, so the pieces of the outline still meet without a seam.
 */
const SHIFT_PIECE = 4;
const SHIFT_POINTS = CELLS / SHIFT_PIECE + 1;
/**
 * Loose fluid and an exact shape flow into one another where both nearly reach the level:
 * within this much of each other's height. Less than the level, so that a shape with no
 * fluid near it keeps its edge exactly.
 */
const MERGE = 0.4;
/** Less ink than this at a point counts as none (a hill's peak is about one). */
const NO_INK = 1e-3;
/**
 * A shape is whole where this share of its ink is there. Not quite all of it: the blobs
 * of a settled figure sway a little around their places.
 */
const NEARLY_ALL = 0.97;

/** Exact shapes on the fluid's grid: per layer, how deep each grid point lies inside them (negative outside). */
export interface Cast {
  readonly depth: (Float32Array | null)[];
  /** Per layer, the grid rows and columns the shapes and their edges lie in. */
  readonly box: Int32Array;
}

/** Moves a point of the picture a little: both by how much, in body radii. */
export interface Shift {
  x(x: number, y: number): number;
  y(x: number, y: number): number;
}

/** The higher of two heights, and a little more where they are close: there they flow together. */
function merged(a: number, b: number): number {
  const apart = a > b ? a - b : b - a;
  const higher = a > b ? a : b;
  return apart < MERGE ? higher + ((MERGE - apart) * (MERGE - apart)) / (4 * MERGE) : higher;
}

export class Fluid {
  /** Half the side of the square the grid covers, in body radii. */
  readonly reach: number;
  /** How far outside the edge of an exact shape its height reaches, in body radii. */
  readonly edge: number;
  private readonly cell: number;
  private readonly height: Float32Array[];
  private readonly used: boolean[];
  // Per layer, the rows of grid points that hold any mass, so that empty rows cost nothing.
  private readonly firstRow: Int32Array;
  private readonly lastRow: Int32Array;
  // The exact shapes in the picture: those being left (side 0) and those shown or forming
  // (side 1). Each side has, per layer, the ink of all the blobs that make it up (`whole`,
  // which stays) and of those that are part of it at this moment (`there`, filled anew for
  // every picture), both as hills like those of the loose fluid.
  private readonly casts: (Cast | null)[] = [null, null];
  private readonly whole: (Float32Array | null)[][];
  private readonly there: (Float32Array | null)[][];
  private readonly thereUsed: boolean[][];
  private readonly thereFirst: Int32Array[];
  private readonly thereLast: Int32Array[];
  // The rows the hill added last reaches.
  private hillFirst = 0;
  private hillLast = -1;
  private near: Float32Array | null = null;
  private moves: Float32Array | null = null;
  private moved = false;
  private seen: Float32Array | null = null;

  /** @param layers Number of separate fluids (one per colour). */
  constructor(reach: number, layers: number) {
    this.reach = reach;
    this.cell = (2 * reach) / CELLS;
    this.edge = EDGE_CELLS * this.cell;
    this.height = Array.from({ length: layers }, () => new Float32Array(POINTS * POINTS));
    this.used = new Array<boolean>(layers).fill(false);
    this.firstRow = new Int32Array(layers);
    this.lastRow = new Int32Array(layers);
    const perSide = <T>(make: () => T) => [make(), make()];
    this.whole = perSide(() => new Array<Float32Array | null>(layers).fill(null));
    this.there = perSide(() => new Array<Float32Array | null>(layers).fill(null));
    this.thereUsed = perSide(() => new Array<boolean>(layers).fill(false));
    this.thereFirst = perSide(() => new Int32Array(layers));
    this.thereLast = perSide(() => new Int32Array(layers));
  }

  /** Empties the picture: the loose fluid and what was wetted. The exact shapes that are held stay. */
  clear(): void {
    for (let layer = 0; layer < this.height.length; layer++) {
      if (this.used[layer]) {
        this.height[layer].fill(0);
        this.used[layer] = false;
      }
      for (let side = 0; side < 2; side++) {
        if (!this.thereUsed[side][layer]) continue;
        this.there[side][layer]!.fill(
          0,
          this.thereFirst[side][layer] * POINTS,
          (this.thereLast[side][layer] + 1) * POINTS,
        );
        this.thereUsed[side][layer] = false;
      }
    }
    this.moved = false;
  }

  /**
   * Moves every point of the picture by a little when it is traced (`shift` tells by how
   * much, in body radii), for a picture that sways as one body. What was added to the fluid
   * is to be given where it is before that move. Call it after `blend`.
   */
  sway(shift: Shift): void {
    let first = POINTS,
      last = -1;
    for (let layer = 0; layer < this.height.length; layer++) {
      if (!this.used[layer]) continue;
      first = Math.min(first, this.firstRow[layer] - 1);
      last = Math.max(last, this.lastRow[layer] + 1);
    }
    first = Math.max(0, first);
    last = Math.min(CELLS, last);
    const moves = (this.moves ??= new Float32Array(POINTS * SHIFT_POINTS * 2));
    for (let row = first; row <= last; row++) {
      const y = row * this.cell - this.reach;
      for (let n = 0; n < SHIFT_POINTS; n++) {
        const x = n * SHIFT_PIECE * this.cell - this.reach;
        const at = (row * SHIFT_POINTS + n) * 2;
        moves[at] = shift.x(x, y);
        moves[at + 1] = shift.y(x, y);
      }
    }
    this.moved = true;
  }

  /** True if the layer holds any mass since the last `clear`. */
  has(layer: number): boolean {
    return this.used[layer];
  }

  /**
   * Adds a blob at x, y (body radii) to a layer. `mass` is the area the blob
   * stands for and `spread` how far its hill reaches.
   */
  add(layer: number, x: number, y: number, mass: number, spread: number): void {
    if (!this.hill(this.height[layer], x, y, mass, spread)) return;
    if (!this.used[layer]) {
      this.used[layer] = true;
      this.firstRow[layer] = this.hillFirst;
      this.lastRow[layer] = this.hillLast;
    } else {
      if (this.hillFirst < this.firstRow[layer]) this.firstRow[layer] = this.hillFirst;
      if (this.hillLast > this.lastRow[layer]) this.lastRow[layer] = this.hillLast;
    }
  }

  /** Adds one hill to a grid. False if it has no mass or lies outside. */
  private hill(height: Float32Array, x: number, y: number, mass: number, spread: number): boolean {
    if (!(mass > 0) || !(spread > 0)) return false;
    const { cell, reach } = this;
    const from = Math.max(0, Math.ceil((y - spread + reach) / cell));
    const to = Math.min(CELLS, Math.floor((y + spread + reach) / cell));
    const left = Math.max(0, Math.ceil((x - spread + reach) / cell));
    const right = Math.min(CELLS, Math.floor((x + spread + reach) / cell));
    if (from > to || left > right) return false;
    this.hillFirst = from;
    this.hillLast = to;
    // A hill of the shape (1 - d²)², scaled so that its volume is twice the mass:
    // blobs that cover a region evenly then add up to 2, and LEVEL is met at its edge.
    const peak = (6 * mass) / (Math.PI * spread * spread);
    const inverse = 1 / (spread * spread);
    for (let row = from; row <= to; row++) {
      const dy = row * cell - reach - y;
      for (let column = left; column <= right; column++) {
        const dx = column * cell - reach - x;
        const d = 1 - (dx * dx + dy * dy) * inverse;
        if (d > 0) height[row * POINTS + column] += peak * d * d;
      }
    }
    return true;
  }

  /**
   * Casts exact shapes onto the grid. This is the costly part and does not depend on what
   * the blobs do: cast a figure once and `hold` the result.
   */
  cast(forms: readonly FigureForm[]): Cast {
    const { cell, reach } = this;
    const band = BAND_CELLS * cell;
    const layers = this.height.length;
    const depth = new Array<Float32Array | null>(layers).fill(null);
    // Per layer: first row, last row, first column, last column.
    const box = new Int32Array(layers * 4);
    for (let layer = 0; layer < layers; layer++) {
      box[layer * 4] = box[layer * 4 + 2] = POINTS;
      box[layer * 4 + 1] = box[layer * 4 + 3] = -1;
    }
    const near = (this.near ??= new Float32Array(POINTS * POINTS));
    const rowOf = (y: number, up: boolean) => {
      const row = (y + reach) / cell;
      return Math.min(CELLS, Math.max(0, up ? Math.ceil(row) : Math.floor(row)));
    };
    for (const form of forms) {
      const layer = form.tone;
      if (!(layer >= 0 && layer < layers)) continue;
      const into = (depth[layer] ??= new Float32Array(POINTS * POINTS).fill(-band));
      const grow = (top: number, bottom: number, left: number, right: number) => {
        if (top < box[layer * 4]) box[layer * 4] = top;
        if (bottom > box[layer * 4 + 1]) box[layer * 4 + 1] = bottom;
        if (left < box[layer * 4 + 2]) box[layer * 4 + 2] = left;
        if (right > box[layer * 4 + 3]) box[layer * 4 + 3] = right;
      };
      if (form.kind === 'line') {
        const { points } = form;
        const half = Math.max(form.thickness, FINEST_CELLS * cell) / 2;
        const far = half + band;
        const count = points.length / 2;
        for (let s = 0; s < Math.max(1, count - 1); s++) {
          const ax = points[s * 2],
            ay = points[s * 2 + 1];
          const bx = count > 1 ? points[s * 2 + 2] : ax,
            by = count > 1 ? points[s * 2 + 3] : ay;
          if (!Number.isFinite(ax + ay + bx + by)) continue;
          const dx = bx - ax,
            dy = by - ay;
          const length = dx * dx + dy * dy;
          const top = rowOf(Math.min(ay, by) - far, true),
            bottom = rowOf(Math.max(ay, by) + far, false);
          const left = rowOf(Math.min(ax, bx) - far, true),
            right = rowOf(Math.max(ax, bx) + far, false);
          if (top > bottom || left > right) continue;
          grow(top, bottom, left, right);
          for (let row = top; row <= bottom; row++) {
            const py = row * cell - reach - ay;
            for (let column = left; column <= right; column++) {
              const px = column * cell - reach - ax;
              let along = length > 0 ? (px * dx + py * dy) / length : 0;
              along = along < 0 ? 0 : along > 1 ? 1 : along;
              const ox = px - along * dx,
                oy = py - along * dy;
              const square = ox * ox + oy * oy;
              if (square >= far * far) continue;
              const inside = half - Math.sqrt(square);
              const at = row * POINTS + column;
              if (inside > into[at]) into[at] = inside;
            }
          }
        }
        continue;
      }
      // An area: how near every grid point is to an edge, then which points are inside.
      const { polygons } = form;
      let minX = Infinity,
        minY = Infinity,
        maxX = -Infinity,
        maxY = -Infinity;
      for (const polygon of polygons)
        for (let i = 0; i + 1 < polygon.length; i += 2) {
          if (!Number.isFinite(polygon[i] + polygon[i + 1])) continue;
          minX = Math.min(minX, polygon[i]);
          maxX = Math.max(maxX, polygon[i]);
          minY = Math.min(minY, polygon[i + 1]);
          maxY = Math.max(maxY, polygon[i + 1]);
        }
      if (!(maxX >= minX)) continue;
      const top = rowOf(minY - band, true),
        bottom = rowOf(maxY + band, false);
      const left = rowOf(minX - band, true),
        right = rowOf(maxX + band, false);
      if (top > bottom || left > right) continue;
      grow(top, bottom, left, right);
      for (let row = top; row <= bottom; row++)
        near.fill(band, row * POINTS + left, row * POINTS + right + 1);
      for (const polygon of polygons) {
        const n = polygon.length;
        let ax = polygon[n - 2],
          ay = polygon[n - 1];
        for (let i = 0; i + 1 < n; i += 2) {
          const bx = polygon[i],
            by = polygon[i + 1];
          const dx = bx - ax,
            dy = by - ay;
          const length = dx * dx + dy * dy;
          const first = Math.max(top, rowOf(Math.min(ay, by) - band, true)),
            last = Math.min(bottom, rowOf(Math.max(ay, by) + band, false));
          const from = Math.max(left, rowOf(Math.min(ax, bx) - band, true)),
            to = Math.min(right, rowOf(Math.max(ax, bx) + band, false));
          for (let row = first; row <= last; row++) {
            const py = row * cell - reach - ay;
            for (let column = from; column <= to; column++) {
              const px = column * cell - reach - ax;
              let along = length > 0 ? (px * dx + py * dy) / length : 0;
              along = along < 0 ? 0 : along > 1 ? 1 : along;
              const ox = px - along * dx,
                oy = py - along * dy;
              const square = ox * ox + oy * oy;
              const at = row * POINTS + column;
              if (square < near[at] * near[at]) near[at] = Math.sqrt(square);
            }
          }
          ax = bx;
          ay = by;
        }
      }
      // Row by row: where the outlines cross the row and which way, then every point's
      // winding number from the crossings to its right (the non-zero rule, as in path.ts).
      const crossings: number[] = [];
      for (let row = top; row <= bottom; row++) {
        const y = row * cell - reach;
        crossings.length = 0;
        let winding = 0;
        for (const polygon of polygons) {
          const n = polygon.length;
          let ax = polygon[n - 2],
            ay = polygon[n - 1];
          for (let i = 0; i + 1 < n; i += 2) {
            const bx = polygon[i],
              by = polygon[i + 1];
            if (ay <= y ? by > y : by <= y) {
              const turn = ay <= y ? 1 : -1;
              crossings.push(ax + ((y - ay) * (bx - ax)) / (by - ay), turn);
              winding += turn;
            }
            ax = bx;
            ay = by;
          }
        }
        if (crossings.length > 2) {
          const order = Array.from({ length: crossings.length / 2 }, (_, k) => k).sort(
            (a, b) => crossings[a * 2] - crossings[b * 2],
          );
          const sorted = order.flatMap((k) => [crossings[k * 2], crossings[k * 2 + 1]]);
          for (let k = 0; k < sorted.length; k++) crossings[k] = sorted[k];
        }
        let next = 0;
        for (let column = left; column <= right; column++) {
          const x = column * cell - reach;
          while (next < crossings.length && crossings[next] <= x) {
            winding -= crossings[next + 1];
            next += 2;
          }
          const at = row * POINTS + column;
          const inside = winding !== 0 ? near[at] : -near[at];
          if (inside > into[at]) into[at] = inside;
        }
      }
    }
    return { depth, box };
  }

  /**
   * Puts the exact shapes of a figure into the picture as those shown or forming (side 1),
   * or none with `null`. Then `soak` tells where its blobs will be.
   */
  hold(cast: Cast | null): void {
    this.casts[1] = cast;
    this.whole[1].fill(null);
  }

  /**
   * A blob of the figure just held: where it will be once it is in place, the area it stands
   * for and how far that spreads. All of them together are the ink the figure's shapes are
   * whole with.
   */
  soak(layer: number, x: number, y: number, mass: number, spread: number): void {
    if (!this.casts[1]?.depth[layer]) return;
    this.hill((this.whole[1][layer] ??= new Float32Array(POINTS * POINTS)), x, y, mass, spread);
  }

  /** The shapes shown become those being left (side 0); none are forming until the next `hold`. */
  leave(): void {
    this.casts[0] = this.casts[1];
    for (let layer = 0; layer < this.height.length; layer++)
      this.whole[0][layer] = this.whole[1][layer];
    this.hold(null);
  }

  /** What was being left is gone. */
  forget(): void {
    this.casts[0] = null;
    this.whole[0].fill(null);
  }

  /**
   * A blob that is part of a shape on `side` at this moment, wholly or by a share: where it
   * is, and its ink as for `soak` (a share of it, if it is landing or leaving).
   */
  wet(side: 0 | 1, layer: number, x: number, y: number, mass: number, spread: number): void {
    if (!this.casts[side]?.depth[layer] || !this.whole[side][layer]) return;
    const there = (this.there[side][layer] ??= new Float32Array(POINTS * POINTS));
    if (!this.hill(there, x, y, mass, spread)) return;
    if (!this.thereUsed[side][layer]) {
      this.thereUsed[side][layer] = true;
      this.thereFirst[side][layer] = this.hillFirst;
      this.thereLast[side][layer] = this.hillLast;
    } else {
      if (this.hillFirst < this.thereFirst[side][layer])
        this.thereFirst[side][layer] = this.hillFirst;
      if (this.hillLast > this.thereLast[side][layer]) this.thereLast[side][layer] = this.hillLast;
    }
  }

  /** The rows and columns of a layer in which the given sides have shapes: top, bottom, left, right. */
  private boxOf(layer: number, sides: readonly number[]): [number, number, number, number] {
    let top = POINTS,
      bottom = -1,
      left = POINTS,
      right = -1;
    for (const side of sides) {
      const cast = this.casts[side];
      if (!cast?.depth[layer]) continue;
      top = Math.min(top, cast.box[layer * 4]);
      bottom = Math.max(bottom, cast.box[layer * 4 + 1]);
      left = Math.min(left, cast.box[layer * 4 + 2]);
      right = Math.max(right, cast.box[layer * 4 + 3]);
    }
    return [top, bottom, left, right];
  }

  /**
   * Joins the exact shapes that are held with the hills, which completes the picture: call
   * it after the last `add` and `wet` and before `trace`.
   *
   * With `forming`, the shapes of both sides are as high at every point as the share of
   * their ink that is there. Without, the picture is settled: side 1 shows whole and side 0
   * is not looked at.
   *
   * `swell` moves a shape's edge outward by that much at x, y (inward if negative), by at
   * most `most` either way, so that a figure can breathe.
   */
  blend(forming: boolean, swell?: (x: number, y: number) => number, most = 0): void {
    const { cell, reach, edge } = this;
    const limit = edge + Math.abs(most);
    for (let layer = 0; layer < this.height.length; layer++) {
      const sides = forming ? [0, 1] : [1];
      const [top, bottom, left, right] = this.boxOf(layer, sides);
      if (top > bottom || left > right) continue;
      const height = this.height[layer];
      let any = false;
      // While a figure forms: how high the shapes of both sides are at each point, the
      // higher of the two.
      const seen = forming ? (this.seen ??= new Float32Array(POINTS * POINTS)) : null;
      seen?.fill(0, top * POINTS, (bottom + 1) * POINTS);
      for (const side of sides) {
        const cast = this.casts[side];
        const depths = cast?.depth[layer];
        if (!cast || !depths) continue;
        let first = cast.box[layer * 4],
          last = cast.box[layer * 4 + 1];
        const there = forming ? this.there[side][layer] : null;
        const whole = forming ? this.whole[side][layer] : null;
        if (forming) {
          // Only in the rows where any of its ink is.
          if (!there || !whole || !this.thereUsed[side][layer]) continue;
          first = Math.max(first, this.thereFirst[side][layer]);
          last = Math.min(last, this.thereLast[side][layer]);
        }
        const from = cast.box[layer * 4 + 2],
          to = cast.box[layer * 4 + 3];
        for (let row = first; row <= last; row++) {
          const y = row * cell - reach;
          for (let at = row * POINTS + from, end = row * POINTS + to; at <= end; at++) {
            const depth = depths[at];
            if (depth <= -limit) continue;
            // From nothing a little outside the shape, over the level on its edge, to twice
            // the level well inside.
            let high = 2 * LEVEL;
            if (depth < limit) {
              const inside =
                (depth + (swell ? swell((at - row * POINTS) * cell - reach, y) : 0)) / edge;
              if (inside <= -1) continue;
              if (inside < 1) high = LEVEL * (1 + inside);
            }
            if (!seen) {
              height[at] = merged(height[at], high);
              any = true;
              continue;
            }
            const ink = there![at];
            if (!(ink > 0)) continue;
            const all = whole![at] * NEARLY_ALL;
            if (!(all > NO_INK)) continue;
            if (ink < all) high *= ink / all;
            if (high > seen[at]) seen[at] = high;
            any = true;
          }
        }
      }
      if (!any) continue;
      if (seen)
        for (let row = top; row <= bottom; row++)
          for (let at = row * POINTS + left, end = row * POINTS + right; at <= end; at++)
            if (seen[at] > 0) height[at] = merged(height[at], seen[at]);
      if (!this.used[layer]) {
        this.used[layer] = true;
        this.firstRow[layer] = top;
        this.lastRow[layer] = bottom;
      } else {
        if (top < this.firstRow[layer]) this.firstRow[layer] = top;
        if (bottom > this.lastRow[layer]) this.lastRow[layer] = bottom;
      }
    }
  }

  /**
   * Keeps what shows of the held shapes at this moment (after `add` and `wet`) as the
   * shapes being left, whole with the ink that is there now. A change that is cut short
   * leaves from them: they are what there is. None are forming until the next `hold`.
   */
  freeze(): void {
    const layers = this.height.length;
    const { edge } = this;
    const depth = new Array<Float32Array | null>(layers).fill(null);
    const whole = new Array<Float32Array | null>(layers).fill(null);
    const box = new Int32Array(layers * 4);
    for (let layer = 0; layer < layers; layer++) {
      const [top, bottom, left, right] = this.boxOf(layer, [0, 1]);
      box.set([top, bottom, left, right], layer * 4);
      if (top > bottom || left > right) continue;
      const into = new Float32Array(POINTS * POINTS).fill(-BAND_CELLS * this.cell);
      const ink = new Float32Array(POINTS * POINTS);
      let any = false;
      for (let side = 0; side < 2; side++) {
        const depths = this.casts[side]?.depth[layer];
        const there = this.there[side][layer],
          all = this.whole[side][layer];
        if (!depths || !there || !all || !this.thereUsed[side][layer]) continue;
        for (let row = top; row <= bottom; row++)
          for (let at = row * POINTS + left, end = row * POINTS + right; at <= end; at++) {
            if (!(there[at] > 0)) continue;
            ink[at] += there[at];
            const inside = depths[at] / edge;
            if (inside <= -1 || !(all[at] * NEARLY_ALL > NO_INK)) continue;
            const share = Math.min(1, there[at] / (all[at] * NEARLY_ALL));
            const shown = ((inside < 1 ? 1 + inside : 2) * share - 1) * edge;
            if (shown > into[at]) into[at] = shown;
            any = true;
          }
      }
      if (!any) continue;
      depth[layer] = into;
      whole[layer] = ink;
    }
    this.casts[0] = { depth, box };
    for (let layer = 0; layer < layers; layer++) this.whole[0][layer] = whole[layer];
    this.hold(null);
  }

  /**
   * Adds the outline of a layer's fluid to the current path of `ctx`, as closed
   * pieces that all run clockwise. The caller fills the path.
   */
  trace(layer: number, ctx: OrbCanvas, centreX: number, centreY: number, bodyRadius: number) {
    if (!this.used[layer]) return;
    const height = this.height[layer];
    const size = this.cell * bodyRadius;
    const originX = centreX - this.reach * bodyRadius,
      originY = centreY - this.reach * bodyRadius;
    const firstRow = Math.max(0, this.firstRow[layer] - 1),
      lastRow = Math.min(CELLS - 1, this.lastRow[layer]);
    // A point of the outline, given in the canvas's units as it lies on the grid. If the
    // picture sways, it is moved as its row is at the points before and after it.
    const moves = this.moved ? this.moves : null;
    const perCell = 1 / (size * SHIFT_PIECE),
      perRow = 1 / size;
    const moved = (x: number, y: number, first: boolean) => {
      if (moves) {
        const gx = (x - originX) * perCell,
          gy = (y - originY) * perRow;
        let n = gx | 0,
          row = gy | 0;
        if (n > SHIFT_POINTS - 2) n = SHIFT_POINTS - 2;
        if (row > lastRow) row = lastRow;
        const fx = gx - n,
          fy = gy - row;
        const at = (row * SHIFT_POINTS + n) * 2,
          below = at + SHIFT_POINTS * 2;
        const upperX = moves[at] + (moves[at + 2] - moves[at]) * fx,
          upperY = moves[at + 1] + (moves[at + 3] - moves[at + 1]) * fx;
        if (fy > 0) {
          x +=
            (upperX + (moves[below] + (moves[below + 2] - moves[below]) * fx - upperX) * fy) *
            bodyRadius;
          y +=
            (upperY +
              (moves[below + 1] + (moves[below + 3] - moves[below + 1]) * fx - upperY) * fy) *
            bodyRadius;
        } else {
          x += upperX * bodyRadius;
          y += upperY * bodyRadius;
        }
      }
      if (first) ctx.moveTo(x, y);
      else ctx.lineTo(x, y);
    };
    for (let row = firstRow; row <= lastRow; row++) {
      const top = originY + row * size;
      const upper = row * POINTS,
        lower = upper + POINTS;
      let runFrom = -1; // first column of a run of cells that are full of fluid
      for (let column = 0; column <= CELLS; column++) {
        let a = 0,
          b = 0,
          c = 0,
          d = 0,
          inside = 0;
        if (column < CELLS) {
          // Corners clockwise from the top left.
          a = height[upper + column];
          b = height[upper + column + 1];
          c = height[lower + column + 1];
          d = height[lower + column];
          inside =
            (a >= LEVEL ? 1 : 0) +
            (b >= LEVEL ? 1 : 0) +
            (c >= LEVEL ? 1 : 0) +
            (d >= LEVEL ? 1 : 0);
        }
        if (inside === 4) {
          if (runFrom < 0) runFrom = column;
          continue;
        }
        if (runFrom >= 0) {
          // One rectangle for the whole run.
          const x0 = originX + runFrom * size,
            x1 = originX + column * size;
          if (moves) {
            // A picture that is moved bends where it is moved exactly: corners there keep
            // the run's edges on those of its neighbours.
            moved(x0, top, true);
            for (
              let c = (Math.floor(runFrom / SHIFT_PIECE) + 1) * SHIFT_PIECE;
              c < column;
              c += SHIFT_PIECE
            )
              moved(originX + c * size, top, false);
            moved(x1, top, false);
            moved(x1, top + size, false);
            for (
              let c = (Math.ceil(column / SHIFT_PIECE) - 1) * SHIFT_PIECE;
              c > runFrom;
              c -= SHIFT_PIECE
            )
              moved(originX + c * size, top + size, false);
            moved(x0, top + size, false);
          } else {
            ctx.moveTo(x0, top);
            ctx.lineTo(x1, top);
            ctx.lineTo(x1, top + size);
            ctx.lineTo(x0, top + size);
          }
          ctx.closePath();
          runFrom = -1;
        }
        if (inside === 0) continue;
        // A cell the edge passes through: walk round it and keep the part above the level.
        const x0 = originX + column * size,
          x1 = x0 + size,
          y1 = top + size;
        let started = false;
        const point = (x: number, y: number) => {
          moved(x, y, !started);
          started = true;
        };
        const aIn = a >= LEVEL,
          bIn = b >= LEVEL,
          cIn = c >= LEVEL,
          dIn = d >= LEVEL;
        if (aIn) point(x0, top);
        if (aIn !== bIn) point(x0 + (size * (LEVEL - a)) / (b - a), top);
        if (bIn) point(x1, top);
        if (bIn !== cIn) point(x1, top + (size * (LEVEL - b)) / (c - b));
        if (cIn) point(x1, y1);
        if (cIn !== dIn) point(x1 - (size * (LEVEL - c)) / (d - c), y1);
        if (dIn) point(x0, y1);
        if (dIn !== aIn) point(x0, y1 - (size * (LEVEL - d)) / (a - d));
        ctx.closePath();
      }
    }
  }
}
