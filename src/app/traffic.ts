// The live vehicles as the new look's 3D layer draws them (model-layer.ts): each part of each one where it is this moment (Traffic.swift). Pure but for what is still on its way.
import { clamp, EQUATOR_M, mercX, mercY } from '../geo.ts';
import type { Make } from '../live.ts';
import { ASIDE, CAB_FRONT, CAB_REAR, DISC, HANGS, MODEL, TAIL, TURNED } from './model-shaders.ts';

/** One part of a vehicle this moment: the middle of its floor at its rear and its front in metres round `Traffic.zero`, heights above the sea. */
export interface Coach {
  ax: number; ay: number; az: number; bx: number; by: number; bz: number; width: number; height: number;
  /** The line's colour 0xRRGGBB, and how much of it is there, 0…1. */
  colour: number; there: number; flags: number;
  /** Metres to the next part it is joined to, 0: none. */
  link: number;
  /** Its number in the fleet; -1: a plain shape. */
  car: number;
  /** How far it is in a tunnel, 0…1: there it is only seen as what is hidden is. */
  shut: number;
}
export interface Traffic { zero: LngLat; coaches: Coach[]; /** How much of their height they have: on a map that lies flat they are seen from above. */ rise: number }
export interface Rolling { key: string; make: Make; cars: [LngLat, LngLat][] | null; at: LngLat; tunnel: boolean[]; /** Metres above the sea at each part's rear and front. */ heights: [number, number][]; colour: string; there: number; aside: boolean; tram: boolean }
/** How wide a vehicle is drawn at least, metres: from further away wider than it is, but not into the next track or lane (VehicleLook.swift). */
export function drawnWidth(make: Make, zoom: number, pxPerM: number): number {
  const most = make.road ? 3.3 : make.width >= 2.8 ? 4 : make.width + 0.4;
  return Math.max(make.width, Math.min((5 + clamp((zoom - 15) * 1.5, 0, 3)) / pxPerM, most), 2.5 / pxPerM);
}
/** Metres round `zero` for a place: x to the east, y to the north. */
export function round(zero: LngLat): (p: LngLat) => [number, number] {
  const k = EQUATOR_M * Math.cos((zero[1] * Math.PI) / 180), x = mercX(zero[0]), y = mercY(zero[1]);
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
    [this.step, this.at, this.moving] = [Number.isFinite(this.at) ? clamp((ms - this.at) / 1000 / SHUT_S, 0, 1) : 1, ms, false];
    for (const k of this.was.keys()) if (!keep.has(k)) this.was.delete(k);
  }
  of(key: string, tunnel: boolean[]): number[] {
    const was = this.was.get(key), now = tunnel.map((t, i) => { const to = +t, from = was?.length === tunnel.length ? was[i] : to; return from + clamp(to - from, -this.step, this.step); });
    if (now.some((v, i) => v !== +tunnel[i])) this.moving = true;
    return (this.was.set(key, now), now);
  }
}
/** Its parts from the rear to the front. */
export function coachesOf(r: Rolling, place: (p: LngLat) => [number, number], widthM: number, shut: number[]): Coach[] {
  const { make } = r, wider = widthM / make.width, colour = parseInt(r.colour.replace('#', ''), 16) || 0x8c8c8c, plain = make.road ? 3.1 : r.tram ? 3.4 : 4.1, aside = r.aside ? ASIDE : 0;
  if (!r.cars) {
    const [x, y] = place(r.at), half = widthM * 0.8, z = r.heights[0]?.[0] ?? 0;
    return [{ ax: x, ay: y - half, az: z, bx: x, by: y + half, bz: z, width: half * 2, height: plain, colour, there: r.there, flags: DISC | aside, link: 0, car: -1, shut: shut[0] ?? 0 }];
  }
  const n = r.cars.length, out = r.cars.map(([p, q], i): Coach => {
    const look = make.looks?.[i], [ax, ay] = place(p), [bx, by] = place(q), [za, zb] = r.heights[i] ?? [0, 0], az = make.hangs ? Math.max(za, zb) : za, bz = make.hangs ? az : zb;
    // (a funicular's steps are built for its slope: its upper end is always the same one)
    const turned = make.facesUp ? bz < az - 0.05 : !!look?.turned;
    return { ax, ay, az, bx, by, bz, width: look ? look.width * wider : widthM, height: (look?.height ?? plain) * Math.min(2, wider), colour, there: r.there, link: 0, car: look?.car ?? -1, shut: shut[i] ?? 0,
      flags: aside | (look ? MODEL : 0) | (turned ? TURNED : 0) | (make.hangs ? HANGS : 0) | (i === n - 1 ? CAB_FRONT : 0) | (i === 0 ? TAIL | (make.cabs === 2 ? CAB_REAR : 0) : 0) };
  });
  for (let i = 0; i + 1 < n; i++) if (make.looks ? make.looks[i].joined : make.gap > 0) {
    const a = out[i], b = out[i + 1], l = Math.hypot(b.ax - a.bx, b.ay - a.by, b.az - a.bz);
    if (l < 4) a.link = l;
  }
  return out;
}
/** Which part has the badge: the front one that is in the picture; it glides there. */
export class Badges {
  private at = new Map<string, number>();
  private ms = NaN;
  private k = 1;
  moving = false;
  begin(ms: number, keep: Set<string>) {
    [this.k, this.ms, this.moving] = [Number.isFinite(this.ms) ? 1 - Math.exp(-Math.min(1000, ms - this.ms) / 120) : 1, ms, false];
    for (const k of this.at.keys()) if (!keep.has(k)) this.at.delete(k);
  }
  /** A part's number, between two of them on the way. */
  of(key: string, seen: boolean[]): number {
    const to = Math.max(0, seen.lastIndexOf(true) < 0 ? seen.length - 1 : seen.lastIndexOf(true)), was = this.at.get(key);
    let now = was === undefined || was > seen.length - 1 ? to : was + (to - was) * this.k;
    if (Math.abs(now - to) < 0.01) now = to; else this.moving = true;
    return (this.at.set(key, now), now);
  }
}
