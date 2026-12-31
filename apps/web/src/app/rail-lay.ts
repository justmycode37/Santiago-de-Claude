// The page's part of laying trains on their own tracks (docs/map-terrain.md): which tracks to load, which vehicles to ask the lines worker (rail-desk.ts) about,
// and what they are laid on. Only while `on()`; without it every vehicle is as the server sent it.
import { rulesUrl } from '../rules.ts';
import type { LaidHopWay, LaidOnward, LaidWay } from '../live.ts';
import { RAIL_MODES } from '../track-net.ts';
import { ll, type Mode, type Vehicle } from '../kante-api.ts';
import { unpackWay, type RailAnswer, type RailAsk, type RailVehicleAsk, type RailWayAsk } from './rail-desk.ts';

export type RailVehicle = Omit<Vehicle, 'way' | 'behind' | 'onward' | 'line'> & {
  way?: LaidHopWay;
  behind?: LaidHopWay;
  onward?: LaidOnward;
  laidPoint?: LngLat | null;
  line: { mode: Mode };
  t?: number;
};
export type LayHost<V> = {
  post(m: RailAsk): void;
  /** The new look, tilted and near enough. */
  on(): boolean;
  /** Whether anything may be loaded for this view. */
  mayLoad(): boolean;
  /** The tiles in view, the nearest first. */
  tiles(): string[];
  dirUrl(): string;
  key(v: V): string;
  list(): V[];
  set(list: V[]): void;
  now(): number;
  later(ms: number, fn: () => void): void;
};
type Ways = Record<'behind' | 'way' | 'onward', LaidWay | null>;
type Hit = {
  sig: string;
  ver: number;
  shape: number;
  of: Record<keyof Ways, string>;
  laid: Ways;
  point: LngLat | null;
};
/** A thing that may fail: how often it has, and when it is asked for again. */
export type Try = { state: 'asked' | 'there' | 'failed'; fails: number; at: number };
export function tried(was: Try | null, ok: boolean, now: number): Try {
  const fails = ok ? 0 : (was?.fails ?? 0) + 1,
    gap = Math.min(RETRY_MOST_MS, RETRY_MS * 2 ** (fails - 1));
  return { state: ok ? 'there' : 'failed', fails, at: now + gap };
}
export const isDue = (t: Try | null | undefined, now: number) => !t || (t.state === 'failed' && now >= t.at);
export const askedOnceMore = (was: Try | null | undefined): Try => ({ state: 'asked', fails: was?.fails ?? 0, at: 0 });
export { RAIL_MODES };
const KEEP_TILES = 6,
  AT_ONCE = 4,
  MOST = 600,
  RETRY_MS = 5000,
  RETRY_MOST_MS = 300_000;

const sigOf = (w: LaidHopWay | undefined) => (w?.path ? `${w.path}@${w.span?.start ?? 0}:${w.span?.end ?? 1}` : '');
const sigsOf = (v: RailVehicle) => ({ behind: sigOf(v.behind), way: sigOf(v.way), onward: sigOf(v.onward?.way) });
const place = (c: { lonE7: number; latE7: number } | undefined) => (c ? `${c.lonE7},${c.latE7}` : '');
const sig = (v: RailVehicle, w = sigsOf(v)) =>
  [v.line.mode, place(v.from), place(v.to), place(v.point), w.behind, w.way, w.onward].join('|');
const toAsk = (w: LaidHopWay | undefined): RailWayAsk | null =>
  w?.path ? { text: w.path, start: w.span?.start ?? 0, end: w.span?.end ?? 1 } : null;

export class RailLay<V extends RailVehicle> {
  private readonly host: LayHost<V>;
  private readonly hits = new Map<string, Hit>();
  private readonly tiles = new Map<string, Try>();
  private meta: Try | null = null;
  private hasIndex = false;
  private wasOn = false;
  private busy = false;
  private waits = Infinity;
  /** The tracks the worker has. */
  private ver = 0;
  constructor(host: LayHost<V>) {
    this.host = host;
  }

  /** After each move, tilt and answer about the vehicles. */
  look() {
    const { host } = this,
      on = host.on();
    if (on !== this.wasOn) {
      this.wasOn = on;
      this.change((v) => (on ? this.dressed(v) : bare(v)));
    }
    if (!on) return;
    this.load();
    this.lay();
  }
  /** Vehicles that have just come, laid as far as that is known. */
  dress(list: V[]): V[] {
    return this.host.on() ? list.map((v) => this.dressed(v)) : list;
  }
  /** The worker is gone, and all it knew. */
  reset() {
    this.hits.clear();
    this.tiles.clear();
    [this.meta, this.hasIndex, this.busy, this.ver] = [null, false, false, 0];
  }
  answer(m: RailAnswer) {
    if (m.type === 'ownRail') return;
    if (m.type === 'laidRail') this.laid(m);
    else {
      this.ver = m.ver;
      if (m.type === 'railMeta') {
        this.hasIndex = m.index;
        this.meta = this.after(this.meta, m.index && m.platforms);
      } else if (m.type === 'railTiles')
        for (const [list, ok] of [
          [m.done, true],
          [m.failed, false],
        ] as const)
          for (const t of list) if (this.tiles.has(t)) this.tiles.set(t, this.after(this.tiles.get(t)!, ok));
    }
    this.look();
  }

  private change(fn: (v: V) => V) {
    const was = this.host.list(),
      now = was.map(fn);
    if (now.some((v, i) => v !== was[i])) this.host.set(now);
  }
  private after(was: Try | null, ok: boolean): Try {
    return tried(was, ok, this.host.now());
  }
  /** Asked for only where `mayLoad` says so now, also the second time; a few at once, so that it is asked again before the next. */
  private load() {
    const { host } = this,
      now = host.now(),
      due = (t: Try | null | undefined) => isDue(t, now);
    if (!host.mayLoad()) return;
    if (due(this.meta)) {
      this.meta = askedOnceMore(this.meta);
      host.post({ type: 'railMeta', dirUrl: host.dirUrl(), rules: rulesUrl() });
    }
    const want = this.hasIndex ? host.tiles() : [],
      flies = [...this.tiles.values()].some((t) => t.state === 'asked');
    const ask = flies ? [] : want.filter((t) => due(this.tiles.get(t))).slice(0, AT_ONCE);
    if (ask.length) {
      const keep = [...new Set([...want, ...this.tiles.keys()])].slice(0, Math.max(want.length, KEEP_TILES));
      for (const t of this.tiles.keys()) if (!keep.includes(t)) this.tiles.delete(t);
      for (const t of ask) this.tiles.set(t, askedOnceMore(this.tiles.get(t)));
      host.post({ type: 'railTiles', dirUrl: host.dirUrl(), tiles: ask, keep });
    }
    const next = Math.min(
      ...[this.meta, ...want.map((t) => this.tiles.get(t))].map((t) => (t?.state === 'failed' ? t.at : Infinity)),
    );
    if (next < this.waits) {
      this.waits = next;
      host.later(next - now + 50, () => {
        this.waits = Infinity;
        this.look();
      });
    }
  }
  /** Asks about those that are new or have changed, a batch at a time: the next one is of what is there by then. */
  private lay() {
    if (this.busy || !this.ver) return;
    const { host } = this,
      asks = new Map<string, RailVehicleAsk>();
    for (const v of host.list()) {
      const key = host.key(v);
      if (!RAIL_MODES.has(v.line.mode) || asks.has(key)) continue;
      const hit = this.hits.get(key),
        s = sig(v);
      if (hit?.sig === s && hit.ver >= this.ver) continue;
      asks.set(key, {
        ...{ key, sig: s, had: hit?.sig === s ? hit.shape : 0, mode: v.line.mode, dep: v.dep, arr: v.arr },
        ...{ from: ll(v.from), to: ll(v.to), t: v.t ?? null, standing: place(v.from) === place(v.to) },
        ...{ point: v.point ? ll(v.point) : null, behind: toAsk(v.behind), way: toAsk(v.way) },
        onward: v.onward ? { dep: v.onward.dep, way: toAsk(v.onward.way) } : null,
      });
    }
    if (!asks.size) return;
    this.busy = true;
    host.post({ type: 'layRail', vehicles: [...asks.values()] });
  }
  private laid(m: RailAnswer & { type: 'laidRail' }) {
    this.busy = !m.last;
    const { host } = this,
      came = new Map(m.results.map((r) => [r.key, r]));
    if (this.hits.size > MOST) {
      const there = new Set(host.list().map((v) => host.key(v)));
      for (const k of this.hits.keys()) if (!there.has(k)) this.hits.delete(k);
    }
    for (const v of host.list()) {
      const key = host.key(v),
        r = came.get(key),
        s = r && sigsOf(v);
      if (!r || !s || r.sig !== sig(v, s)) continue;
      const hit = this.hits.get(key);
      if (!r.laid) hit?.sig === r.sig && (hit.ver = m.ver);
      else {
        const { behind, way, onward } = r.laid,
          of = (w: typeof way) => unpackWay(w, m.ver);
        this.hits.set(key, {
          ...{ sig: r.sig, ver: m.ver, shape: r.shape, of: s, point: r.point },
          laid: { behind: of(behind), way: of(way), onward: of(onward) },
        });
      }
    }
    // (too late: it is flat by now, and stays as it was sent)
    if (host.on()) this.change((v) => (came.has(host.key(v)) ? this.dressed(v) : v));
  }
  /** Each of its ways as it was laid, if it still is that way; the rest waits for the answer. */
  private dressed(v: V): V {
    const hit = RAIL_MODES.has(v.line.mode) ? this.hits.get(this.host.key(v)) : undefined;
    if (!hit) return v;
    const of = sigsOf(v),
      laid = (k: keyof Ways) => (of[k] && of[k] === hit.of[k] ? hit.laid[k] : null);
    return withLaid(
      v,
      { behind: laid('behind'), way: laid('way'), onward: laid('onward') },
      hit.sig === sig(v, of) ? hit.point : null,
    );
  }
}
const withLaid = <V extends RailVehicle>(v: V, laid: Ways, point: LngLat | null): V => {
  const on = <W extends LaidHopWay | undefined>(w: W, l: LaidWay | null): W =>
    w && (w.laid ?? null) !== l ? { ...w, laid: l } : w;
  const [behind, way, onward] = [on(v.behind, laid.behind), on(v.way, laid.way), on(v.onward?.way, laid.onward)];
  if (behind === v.behind && way === v.way && onward === v.onward?.way && point === (v.laidPoint ?? null)) return v;
  return { ...v, behind, way, onward: v.onward && { ...v.onward, way: onward }, laidPoint: point };
};
const bare = <V extends RailVehicle>(v: V) => withLaid(v, { behind: null, way: null, onward: null }, null);
