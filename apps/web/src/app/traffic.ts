// The live vehicles as the new look's 3D layer draws them (model-layer.ts): each part of each one where it is this moment (Traffic.swift). Pure but for what is still on its way.
import { clamp, EQUATOR_M, mercX, mercY } from '../geo.ts';
import type { Make } from '../live.ts';
import { ASIDE, CAB_FRONT, CAB_REAR, DISC, HANGS, MODEL, TAIL, TURNED } from './model-shaders.ts';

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
export interface Rolling {
  key: string;
  make: Make;
  cars: [LngLat, LngLat][] | null;
  at: LngLat;
  tunnel: boolean[] /** Metres above the sea at each part's rear and front. */;
  heights: [number, number][];
  colour: string;
  there: number;
  aside: boolean;
  tram: boolean;
}
/** How wide a vehicle is drawn at least, metres: from further away wider than it is, but not into the next track or lane (VehicleLook.swift). */
export function drawnWidth(make: Make, zoom: number, pxPerM: number): number {
  const most = make.road ? 3.3 : make.width >= 2.8 ? 4 : make.width + 0.4;
  return Math.max(make.width, Math.min((5 + clamp((zoom - 15) * 1.5, 0, 3)) / pxPerM, most), 2.5 / pxPerM);
}
/** Metres round `zero` for a place: x to the east, y to the north. */
export function round(zero: LngLat): (p: LngLat) => [number, number] {
  const k = EQUATOR_M * Math.cos((zero[1] * Math.PI) / 180),
    x = mercX(zero[0]),
    y = mercY(zero[1]);
  return (p) => [(mercX(p[0]) - x) * k, (y - mercY(p[1])) * k];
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
/** Its parts from the rear to the front. */
export function coachesOf(r: Rolling, place: (p: LngLat) => [number, number], widthM: number, shut: number[]): Coach[] {
  const { make } = r,
    wider = widthM / make.width,
    colour = parseInt(r.colour.replace('#', ''), 16) || 0x8c8c8c,
    plain = make.road ? 3.1 : r.tram ? 3.4 : 4.1,
    aside = r.aside ? ASIDE : 0;
  if (!r.cars) {
    const [x, y] = place(r.at),
      half = widthM * 0.8,
      z = r.heights[0]?.[0] ?? 0;
    return [
      {
        ax: x,
        ay: y - half,
        az: z,
        bx: x,
        by: y + half,
        bz: z,
        width: half * 2,
        height: plain,
        colour,
        there: r.there,
        flags: DISC | aside,
        link: 0,
        car: -1,
        shut: shut[0] ?? 0,
      },
    ];
  }
  const n = r.cars.length,
    out = r.cars.map(([p, q], i): Coach => {
      const look = make.looks?.[i],
        [ax, ay] = place(p),
        [bx, by] = place(q),
        [za, zb] = r.heights[i] ?? [0, 0],
        az = make.hangs ? Math.max(za, zb) : za,
        bz = make.hangs ? az : zb;
      // (a funicular's steps are built for its slope: its upper end is always the same one)
      const turned = make.facesUp ? bz < az - 0.05 : !!look?.turned;
      return {
        ax,
        ay,
        az,
        bx,
        by,
        bz,
        width: look ? look.width * wider : widthM,
        height: (look?.height ?? plain) * Math.min(2, wider),
        colour,
        there: r.there,
        link: 0,
        car: look?.car ?? -1,
        shut: shut[i] ?? 0,
        flags:
          aside |
          (look ? MODEL : 0) |
          (turned ? TURNED : 0) |
          (make.hangs ? HANGS : 0) |
          (i === n - 1 ? CAB_FRONT : 0) |
          (i === 0 ? TAIL | (make.cabs === 2 ? CAB_REAR : 0) : 0),
      };
    });
  for (let i = 0; i + 1 < n; i++)
    if (make.looks ? make.looks[i].joined : make.gap > 0) {
      const a = out[i],
        b = out[i + 1],
        l = Math.hypot(b.ax - a.bx, b.ay - a.by, b.az - a.bz);
      if (l < 4) a.link = l;
    }
  return out;
}
export type Rect = [x0: number, y0: number, x1: number, y1: number];
/** `spots`: the middles of its parts' roofs that are in the picture, from the rear to the front. `size`, `sign`: of its badge, and of where it goes above that (null: not said). */
export interface Sought {
  key: string;
  marked: boolean;
  spots: { x: number; y: number }[];
  size: [number, number];
  sign: [number, number] | null;
}
export interface Room {
  x: number;
  y: number /** 0: it has none. */;
  there: number;
  signed: boolean;
}
const PLACES = [0, 0.25, -0.25, 0.42, -0.42],
  hits = (a: Rect, b: Rect) => a[0] < b[2] && b[0] < a[2] && a[1] < b[3] && b[1] < a[3];
/** Where vehicles are close together their badges move along them until each has room, that of the one that is followed first; one without any goes. Beside the names in `taken`, too.
 *  Then as many say where they go as have room beside all the badges (VehicleLayer.swift `makeRoom`). */
export class Rooms {
  private had = new Map<string, { along: number; wanted: number; there: number; room: boolean; signed: boolean }>();
  private ms = NaN;
  moving = false;
  make(all: Sought[], taken: Rect[], ms: number): Map<string, Room> {
    const dt = Number.isFinite(this.ms) ? clamp((ms - this.ms) / 1000, 0, 0.1) : 1,
      was = this.had,
      out = new Map<string, Room>(),
      used: [string, Rect][] = taken.map((r) => ['', r]);
    [this.ms, this.moving, this.had] = [ms, false, new Map()];
    const ones = all
      .filter((v) => v.spots.length)
      .sort(
        (a, b) =>
          +b.marked - +a.marked || +!!was.get(b.key)?.room - +!!was.get(a.key)?.room || (a.key < b.key ? -1 : 1),
      );
    const spot = (v: Sought, share: number) => {
      const at = clamp((share + 0.5) * v.spots.length - 0.5, 0, v.spots.length - 1),
        i = Math.floor(at),
        a = v.spots[i],
        b = v.spots[Math.min(i + 1, v.spots.length - 1)];
      return { x: a.x + (b.x - a.x) * (at - i), y: a.y + (b.y - a.y) * (at - i) };
    };
    const box = (v: Sought, share: number, p = spot(v, share)): Rect => [
      p.x - v.size[0] / 2,
      p.y - 3 - v.size[1],
      p.x + v.size[0] / 2,
      p.y - 3,
    ];
    for (const v of ones) {
      const h = was.get(v.key) ?? { along: 0, wanted: 0, there: -1, room: false, signed: false },
        tries = v.spots.length < 2 ? [0] : h.wanted ? [h.wanted, ...PLACES] : PLACES;
      const at = v.marked
        ? 0
        : tries.find((x) => {
            const b = box(v, x);
            return !used.some((u) => hits(u[1], b));
          });
      if (at !== undefined) h.wanted = at;
      if (h.there < 0) [h.along, h.there] = [h.wanted, at === undefined ? 0 : 1];
      h.along += (h.wanted - h.along) * Math.min(1, dt * 8);
      if (Math.abs(h.wanted - h.along) < 0.01) h.along = h.wanted;
      h.room = at !== undefined;
      h.there = clamp(h.there + (h.room ? dt : -dt) / 0.2, 0, 1);
      if (h.along !== h.wanted || h.there !== +h.room) this.moving = true;
      if (h.room) used.push([v.key, box(v, h.along)]);
      this.had.set(v.key, h);
      out.set(v.key, { ...spot(v, h.along), there: h.there, signed: false });
    }
    for (const v of ones)
      if (v.sign) {
        const h = this.had.get(v.key)!,
          b = box(v, h.along),
          x = (b[0] + b[2]) / 2,
          r: Rect = [x - v.sign[0] / 2, b[1] - 1 - v.sign[1], x + v.sign[0] / 2, b[1] - 1];
        // (one that went comes back only when there is plenty)
        const more: Rect = h.signed ? r : [r[0] - 10, r[1] - 5, r[2] + 10, r[3] + 5];
        h.signed = h.room && (v.marked || !used.some((u) => u[0] !== v.key && hits(u[1], more)));
        if (h.signed) used.push([v.key, r]);
        out.get(v.key)!.signed = h.signed;
      }
    return out;
  }
}
