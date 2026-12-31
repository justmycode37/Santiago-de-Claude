// What of the vehicles is seen while one looks at a level of a station: the rules decide (docs/shared-logic.md, "The level map"), here they are asked and what they say is read.
import { InvalidScene, sceneBatch } from '../../rules-door.ts';
import type { Scene } from './scene.ts';

/** A level that is open, or closes: how far it is open, 0…1. */
export interface Open {
  floor: number;
  share: number;
}
export interface Look {
  scene: Scene;
  /** That which is looked at first, then the one that closes. */
  levels: readonly Open[];
  /** None is looked at any more: the first one closes. */
  isLeaving: boolean;
  /** Metres above the sea of the station's level 0. */
  sea: number;
  /** Where the eye is, metres round the station and over its level 0; null: the map lies flat. */
  eye: readonly [number, number, number] | null;
}
/** From the metres places are given in to the station's: how much longer they are, and where their zero is there. */
export interface Round {
  k: number;
  at: readonly [number, number];
}
export interface Part {
  ax: number;
  ay: number;
  az: number;
  bx: number;
  by: number;
  bz: number;
  isUnder: boolean;
  /** What a cabin hangs on. */
  isBar: boolean;
}
/** How a part is seen: how high its ends are, how clear (1: as above the ground, 0: as it was), and how much of it is there. */
export interface Seen {
  za: number;
  zb: number;
  clear: readonly [number, number];
  there: number;
}
export interface Vehicle {
  /** How far it counts as being on the level that is looked at, 0…1, to be handed back in the next frame. */
  on: number;
  /** How much of its badge is there. */
  badge: number;
  /** It is on its way from one level to the other: the next frame is another one. */
  isComing: boolean;
  parts: Seen[];
}

const text = new TextEncoder(),
  numbers = new WeakMap<Scene, number>();
/** The station's number at the rules. They keep the last few only. */
function open(s: Scene, again = false): number {
  const had = again ? undefined : numbers.get(s);
  if (had !== undefined) return had;
  const said = text.encode(s.sight),
    padding = new Uint8Array(-said.length & 3),
    size = s.grid.width * s.grid.height,
    outlines = s.floors.map((f) => s.masks.subarray(f.field * size, (f.field + 1) * size)),
    id = new Uint32Array(sceneBatch(133, [Uint32Array.of(said.length), said, padding, ...outlines]))[0];
  numbers.set(s, id);
  return id;
}

/** @param isMarked it is followed or open: its badge stays
 *  @param on what it was a frame ago
 *  @param since seconds since then; below 0: nobody has asked for it before, and it is at once what it is */
export function lookAt(
  l: Look,
  round: Round,
  parts: readonly Part[],
  { isMarked, on, since }: { isMarked: boolean; on: number; since: number },
): Vehicle {
  const [ex, ey, up] = l.eye ?? [0, 0, 0],
    k = round.k;
  const ask = (again: boolean) => {
    const levels = l.levels.flatMap(({ floor, share }) => [
      Uint32Array.of(open(l.scene, again), floor),
      // (the eye as the places are given)
      Float64Array.of(
        ...[k, round.at[0], k, round.at[1], l.sea, share],
        ...[(ex - round.at[0]) / k, (ey - round.at[1]) / k, up + l.sea],
      ),
    ]);
    const each = parts.flatMap((p) => [
      Float32Array.of(p.ax, p.ay, p.az, p.bx, p.by, p.bz),
      Uint32Array.of(+p.isUnder | (+p.isBar << 1)),
    ]);
    return new Float32Array(
      sceneBatch(134, [
        Uint32Array.of(+!!l.eye | (+l.isLeaving << 1), l.levels.length, 1),
        ...levels,
        Uint32Array.of(+isMarked, parts.length),
        Float32Array.of(on, since),
        ...each,
      ]),
    );
  };
  let said: Float32Array;
  try {
    said = ask(false);
  } catch (e) {
    if (!(e instanceof InvalidScene)) throw e;
    said = ask(true);
  }
  const seen = parts.map((_, i): Seen => {
    const [za, zb, a, b, there] = said.subarray(3 + 5 * i);
    return { za, zb, clear: [a, b], there };
  });
  return { on: said[0], badge: said[1], isComing: said[0] !== said[2], parts: seen };
}
