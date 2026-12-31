// An outline of a level as a picture (docs/shared-logic.md): how far each place is from its edge, a byte a cell. The rules make it; here it is only read, for each vehicle in each frame.

export type P = readonly [x: number, y: number, ...number[]];
/** The middle of the first cell, metres round the station, how large a cell is, and how many there are. */
export interface Grid {
  low: P;
  cell: number;
  width: number;
  height: number;
}
/** Metres on either side of the edge the picture tells apart. */
export const REACH = 6;

export class Field {
  readonly g: Grid;
  /** One a cell, 128 at the edge: `REACH` metres to either side. */
  readonly bytes: Uint8Array;
  constructor(g: Grid, bytes: Uint8Array) {
    this.g = g;
    this.bytes = bytes;
  }
  /** Its outer corners. */
  get corner(): [number, number] {
    return [this.g.low[0] - this.g.cell / 2, this.g.low[1] - this.g.cell / 2];
  }
  get size(): [number, number] {
    return [this.g.width * this.g.cell, this.g.height * this.g.cell];
  }
  private metres(k: number): number {
    return ((this.bytes[k] - 128) / 127) * REACH;
  }
  /** Between the cells as the graphics chip reads it. */
  at(px: number, py: number): number {
    const { low, cell, width, height } = this.g,
      x = Math.min(Math.max((px - low[0]) / cell, 0), width - 1),
      y = Math.min(Math.max((py - low[1]) / cell, 0), height - 1);
    const i = Math.min(width - 2, Math.floor(x)),
      j = Math.min(height - 2, Math.floor(y)),
      f = x - i,
      k = j * width + i;
    return (
      (this.metres(k) * (1 - f) + this.metres(k + 1) * f) * (1 - y + j) +
      (this.metres(k + width) * (1 - f) + this.metres(k + width + 1) * f) * (y - j)
    );
  }
  /** False also beside the grid. */
  holds(px: number, py: number): boolean {
    const [x, y] = this.corner,
      [w, h] = this.size;
    return px >= x && py >= y && px < x + w && py < y + h && this.at(px, py) > 0;
  }
}
/** All pictures of a station, one after the other. */
export const fieldsOf = (g: Grid, masks: Uint8Array): Field[] => {
  const size = g.width * g.height;
  return Array.from({ length: masks.length / size }, (_, n) => new Field(g, masks.subarray(n * size, (n + 1) * size)));
};
