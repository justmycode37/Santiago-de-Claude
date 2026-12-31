// The live vehicles as the new look's 3D layer draws them (model-layer.ts): each part of each one where it is this moment. How large they are and how they stand is the shared fleet's (engine/rust/crates/coach). Pure but for what is still on its way.
import { clamp } from '../geo.ts';
import type { StoodCoach } from '../live.ts';
import { ASIDE, MODEL } from './model-shaders.ts';

/** One part of a vehicle this moment: the middle of its floor at its rear and its front in metres round `Traffic.zero`, heights above the sea. */
export interface Coach {
  ax: number;
  ay: number;
  az: number;
  bx: number;
  by: number;
  bz: number;
  width: number;
  height: number;
  /** The line's colour 0xRRGGBB, and how much of it is there, 0…1. */
  colour: number;
  there: number;
  flags: number;
  /** Metres to the next part it is joined to, 0: none. */
  link: number;
  joint?: StoodCoach['joint'];
  /** Its number in the fleet; -1: a plain shape. */
  car: number;
  /** How far it is in a tunnel, 0…1: there it is only seen as what is hidden is. */
  shut: number;
}
export interface Traffic {
  zero: LngLat;
  coaches: Coach[] /** How much of their height they have: on a map that lies flat they are seen from above. */;
  rise: number;
}
const SHUT_S = 0.35;
/** How far each part is in its tunnel: it goes in and comes out softly. */
export class Tunnels {
  private was = new Map<string, number[]>();
  private at = NaN;
  private step = 1;
  moving = false;
  begin(ms: number, keep: Set<string>) {
    [this.step, this.at, this.moving] = [
      Number.isFinite(this.at) ? clamp((ms - this.at) / 1000 / SHUT_S, 0, 1) : 1,
      ms,
      false,
    ];
    for (const k of this.was.keys()) if (!keep.has(k)) this.was.delete(k);
  }
  of(key: string, tunnel: boolean[]): number[] {
    const was = this.was.get(key),
      now = tunnel.map((t, i) => {
        const to = +t,
          from = was?.length === tunnel.length ? was[i] : to;
        return from + clamp(to - from, -this.step, this.step);
      });
    if (now.some((v, i) => v !== +tunnel[i])) this.moving = true;
    return (this.was.set(key, now), now);
  }
}
/** How one is seen of which the shared fleet says how its parts stand. */
export interface Seen {
  colour: string;
  there: number;
  aside: boolean;
  shut: number[];
}
/** Its parts from the rear to the front. */
export function coachesOf(parts: StoodCoach[], { colour, there, aside, shut }: Seen): Coach[] {
  const rgb = parseInt(colour.replace('#', ''), 16) || 0x8c8c8c;
  return parts.map(({ rear: [ax, ay, az], front: [bx, by, bz], flags, width, height, link, car, joint }, i) => ({
    ...{ ax, ay, az, bx, by, bz, width, height, link, car, joint, there },
    colour: rgb,
    shut: shut[i] ?? 0,
    flags: flags | (aside ? ASIDE : 0) | (car >= 0 ? MODEL : 0),
  }));
}
