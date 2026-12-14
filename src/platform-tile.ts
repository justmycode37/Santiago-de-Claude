// ---------- A tile of platforms, format "pf1" ----------
// The engine writes its stations and their boarding points as static tiles (docs/dach/contracts.md, "Tiles"); one
// tile is one protobuf message, PlatformTile. Its fields, as stream H reads and writes them until stream T's
// definition is in engine.proto (the same numbers are proposed there):
//
//   PlatformTile     1 stations: repeated PlatformStation
//   PlatformStation  1 id ("st:de:11000:900003201")   2 name   3 pos: Coord (the station's own place)
//                    4 modes: repeated Mode (what stops there, as Place.modes)   5 edges: repeated PlatformEdge
//   PlatformEdge     1 id (Quay.id)   2 sloid (the registry's id, Quay.sloid; "" none)   3 label ("7", "H"; "" none)
//                    4 sectors ("AB"; "" none)   5 pos: Coord   6 bearing: optional float (compass degrees)
//                    7 level: optional float (the floor)   8 precision: QuayPrecision
//                    9 source: the name of who says where it is ("feed", "atlas", "zhv", "osm", "override"; "" not said)
//                    10 modes: repeated Mode (what stops at this boarding point; stream T's, kante/proto/engine.proto)
//   Coord            1 lat_e7: sfixed32   2 lon_e7: sfixed32   (engine.proto's)
//
// Read by hand, not with the generated code: the platform dots are among the first things a zoomed-in map draws, and
// the API's runtime (src/gen, @bufbuild/protobuf) is loaded with the engine's client, after the first view. A field
// this reader does not know is passed over, as protobuf asks; a tile cut short or not a message throws.
import { platformKey } from './util.ts';
import type { PlatformStationMode, SourceEdge, SourceStation } from './platform-source.ts';
import type { StationId } from './station-id.ts';

/** QuayPrecision (engine.proto). */
export const PRECISION = { UNSPECIFIED: 0, EDGE: 1, EDGE_AT_STATION: 2, STATION: 3 } as const;
/** Mode (engine.proto) → how the app says a stop is served. */
const MODE_OF: Record<number, PlatformStationMode> = { 1: 'train', 4: 'train', 8: 'train', 2: 'tram', 6: 'cable', 7: 'cable', 9: 'cable', 5: 'boat', 3: 'bus', 10: 'bus', 11: 'bus' };
/** A station served in several ways is said by the first of these it has (a railway station with buses is a station). */
const MODE_RANK: PlatformStationMode[] = ['train', 'tram', 'cable', 'boat', 'bus'];

// ---- reading ----
class Reader {
  at = 0;
  readonly end: number;
  readonly view: DataView;
  readonly bytes: Uint8Array;
  constructor(bytes: Uint8Array, from = 0, end = bytes.length) { this.bytes = bytes; this.at = from; this.end = end; this.view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength); }
  varint(): number {
    let v = 0, shift = 1;
    for (let i = 0; i < 10; i++) {
      if (this.at >= this.end) throw new Error('pf1: cut short');
      const b = this.bytes[this.at++];
      v += (b & 0x7f) * shift;
      if (b < 0x80) return v;
      shift *= 128;
    }
    throw new Error('pf1: a number too long');
  }
  /** The next field: its number and wire type; null at the end. */
  tag(): [field: number, wire: number] | null {
    if (this.at >= this.end) return null;
    const t = this.varint();
    return [Math.floor(t / 8), t & 7];
  }
  /** A length-delimited field's bytes, as a reader of their own. */
  sub(): Reader {
    const n = this.varint();
    if (this.at + n > this.end) throw new Error('pf1: cut short');
    const r = new Reader(this.bytes, this.at, this.at + n);
    this.at += n;
    return r;
  }
  text(): string { const r = this.sub(); return TEXT.decode(r.bytes.subarray(r.at, r.end)); }
  fixed32(): number { if (this.at + 4 > this.end) throw new Error('pf1: cut short'); this.at += 4; return this.view.getInt32(this.at - 4, true); }
  float(): number { if (this.at + 4 > this.end) throw new Error('pf1: cut short'); this.at += 4; return this.view.getFloat32(this.at - 4, true); }
  skip(wire: number): void {
    if (wire === 0) this.varint();
    else if (wire === 1) this.at += 8;
    else if (wire === 2) this.sub();
    else if (wire === 5) this.at += 4;
    else throw new Error('pf1: wire type ' + wire);
    if (this.at > this.end) throw new Error('pf1: cut short');
  }
}
const TEXT = new TextDecoder();

function coord(r: Reader): [lng: number, lat: number] {
  let lat = 0, lon = 0;
  for (let t = r.tag(); t; t = r.tag()) {
    if (t[0] === 1 && t[1] === 5) lat = r.fixed32();
    else if (t[0] === 2 && t[1] === 5) lon = r.fixed32();
    else r.skip(t[1]);
  }
  return [lon / 1e7, lat / 1e7];
}

/** A boarding point as the tile has it. */
export interface TileEdge { id: string; sloid: string; label: string; sectors: string; pos: [lng: number, lat: number]; bearing: number | null; level: number | null; precision: number; source: string; modes: number[] }
/** A station as the tile has it. */
export interface TileStation { id: string; name: string; pos: [lng: number, lat: number]; modes: number[]; edges: TileEdge[] }

function edge(r: Reader): TileEdge {
  const e: TileEdge = { id: '', sloid: '', label: '', sectors: '', pos: [0, 0], bearing: null, level: null, precision: 0, source: '', modes: [] };
  for (let t = r.tag(); t; t = r.tag()) {
    const [f, w] = t;
    if (f === 1 && w === 2) e.id = r.text();
    else if (f === 2 && w === 2) e.sloid = r.text();
    else if (f === 3 && w === 2) e.label = r.text();
    else if (f === 4 && w === 2) e.sectors = r.text();
    else if (f === 5 && w === 2) e.pos = coord(r.sub());
    else if (f === 6 && w === 5) e.bearing = r.float();
    else if (f === 7 && w === 5) e.level = r.float();
    else if (f === 8 && w === 0) e.precision = r.varint();
    else if (f === 9 && w === 2) e.source = r.text();
    else if (f === 10 && w === 0) e.modes.push(r.varint());
    else if (f === 10 && w === 2) { const p = r.sub(); while (p.at < p.end) e.modes.push(p.varint()); }
    else r.skip(w);
  }
  return e;
}
function station(r: Reader): TileStation {
  const s: TileStation = { id: '', name: '', pos: [0, 0], modes: [], edges: [] };
  for (let t = r.tag(); t; t = r.tag()) {
    const [f, w] = t;
    if (f === 1 && w === 2) s.id = r.text();
    else if (f === 2 && w === 2) s.name = r.text();
    else if (f === 3 && w === 2) s.pos = coord(r.sub());
    else if (f === 4 && w === 0) s.modes.push(r.varint()); // (one by one, or packed: both are the same field)
    else if (f === 4 && w === 2) { const p = r.sub(); while (p.at < p.end) s.modes.push(p.varint()); }
    else if (f === 5 && w === 2) s.edges.push(edge(r.sub()));
    else r.skip(w);
  }
  return s;
}
/** A tile's stations as they are in it. Throws on bytes that are no tile. */
export function readPlatformTile(bytes: Uint8Array): TileStation[] {
  const r = new Reader(bytes), out: TileStation[] = [];
  for (let t = r.tag(); t; t = r.tag()) {
    if (t[0] === 1 && t[1] === 2) out.push(station(r.sub()));
    else r.skip(t[1]);
  }
  return out;
}

/** How a station is served, from the modes that stop there ('bus' when the tile does not say). */
export function modeOf(modes: readonly number[]): PlatformStationMode {
  const have = new Set(modes.map((m) => MODE_OF[m]));
  return MODE_RANK.find((m) => have.has(m)) ?? 'bus';
}
/** A boarding point as the app's edge: the engine's precision kept (an edge named but placed at its station is not
 *  put on the map as if it had a place of its own: "placed" false). */
export function sourceEdge(e: TileEdge): SourceEdge {
  const out: SourceEdge = { ref: e.label, key: platformKey(e.label), bearing: e.bearing == null || !Number.isFinite(e.bearing) ? null : ((e.bearing % 360) + 360) % 360,
    level: e.level ? e.level : null, ll: e.pos, id: e.id };
  if (e.sloid) out.registry = e.sloid;
  if (e.source) out.source = e.source;
  if (e.sectors) out.sectors = e.sectors;
  if (e.precision === PRECISION.EDGE_AT_STATION) out.placed = false;
  return out;
}
/** A station as the app reads it. Its edges are its boarding points that are more than the station itself: one the
 *  timetable knows only as the stop (precision STATION) is none, so a station of which nothing else is known has no
 *  edge, and is its own point. */
export function sourceStation(s: TileStation): SourceStation {
  return { id: s.id as StationId, name: s.name, mode: modeOf(s.modes), ll: s.pos, edges: s.edges.filter((e) => e.precision !== PRECISION.STATION).map(sourceEdge) };
}
// ---- What the timetable's boarding points ask of who draws them (docs/dach/tiles.md, "Against platforms.bin") ----
/** A station's edges as the dots of the map: one for each that has a place of its own, and one for a track the
 *  timetable has in the parts trains stop at (the same name with sectors "A-C", "D-F": each at the middle of its
 *  sectors). Such a track is one dot: the part without sectors (the track as a whole), else the first. `ids`: the
 *  engine's ids of every boarding point the dot stands for, by which a departure finds its dot. Edges of one name that
 *  are no parts of each other (a bay "A" on either side of a street) stay a dot each, as in the Swiss file. In the
 *  order of the station's edges. */
export function dotEdges(edges: readonly SourceEdge[]): { edge: SourceEdge; ids: string[] }[] {
  const split = new Set<string>();
  for (const e of edges) if (e.ref && e.sectors && e.placed !== false) split.add(e.ref);
  const out: { edge: SourceEdge; ids: string[] }[] = [], at = new Map<string, number>();
  for (const e of edges) {
    if (e.placed === false) continue;
    const i = split.has(e.ref) ? at.get(e.ref) : undefined;
    if (i === undefined) {
      if (split.has(e.ref)) at.set(e.ref, out.length);
      out.push({ edge: e, ids: e.id ? [e.id] : [] });
      continue;
    }
    if (e.id) out[i].ids.push(e.id);
    if (out[i].edge.sectors && !e.sectors) out[i].edge = e;
  }
  return out;
}
/** The edge of a station that a name means ("7", "41/42"): of a station of the tiles the one named exactly so, the
 *  timetable's own name (Zürich HB's "41/42" has the key of a "41"), before those of the same key; of several the
 *  track as a whole before its sector parts. Of a station of the Swiss file the first of that key, as ever. Null:
 *  none that has a place of its own. */
export function edgeNamed(st: SourceStation, name: string): SourceEdge | null {
  const placed = st.edges.filter((e) => e.placed !== false), raw = name.trim().toUpperCase();
  const exact = raw ? placed.filter((e) => e.id && e.ref.trim().toUpperCase() === raw) : [];
  const key = platformKey(name), pool = exact.length ? exact : placed.filter((e) => e.key === key);
  return pool.find((e) => !e.sectors) ?? pool[0] ?? null;
}

/** A tile's stations, as the app reads them (those without an id left out: nothing could ask for them). */
export const platformTileStations = (bytes: Uint8Array): SourceStation[] => readPlatformTile(bytes).filter((s) => s.id.startsWith('st:')).map(sourceStation);

// ---- writing (the tools and the tests make tiles with it: tools/dach/platform-tiles.mts) ----
class Writer {
  out: number[] = [];
  varint(v: number) { while (v >= 0x80) { this.out.push((v % 128) | 0x80); v = Math.floor(v / 128); } this.out.push(v); }
  tag(field: number, wire: number) { this.varint(field * 8 + wire); }
  bytes(field: number, b: ArrayLike<number>) { this.tag(field, 2); this.varint(b.length); for (let i = 0; i < b.length; i++) this.out.push(b[i]); }
  text(field: number, s: string) { if (s) this.bytes(field, ENC.encode(s)); }
  fixed32(field: number, v: number) { this.tag(field, 5); const b = new DataView(new ArrayBuffer(4)); b.setInt32(0, v, true); this.out.push(b.getUint8(0), b.getUint8(1), b.getUint8(2), b.getUint8(3)); }
  float(field: number, v: number) { this.tag(field, 5); const b = new DataView(new ArrayBuffer(4)); b.setFloat32(0, v, true); this.out.push(b.getUint8(0), b.getUint8(1), b.getUint8(2), b.getUint8(3)); }
}
const ENC = new TextEncoder();
function coordBytes([lng, lat]: readonly [number, number]): number[] {
  const w = new Writer();
  w.fixed32(1, Math.round(lat * 1e7));
  w.fixed32(2, Math.round(lng * 1e7));
  return w.out;
}
/** A tile of these stations (in the order given). */
export function writePlatformTile(stations: readonly (Omit<Partial<TileStation>, 'edges'> & { id: string; pos: readonly [number, number]; edges?: readonly (Partial<TileEdge> & { pos: readonly [number, number] })[] })[]): Uint8Array {
  const tile = new Writer();
  for (const s of stations) {
    const w = new Writer();
    w.text(1, s.id);
    w.text(2, s.name ?? '');
    w.bytes(3, coordBytes(s.pos));
    if (s.modes?.length) { const m = new Writer(); for (const x of s.modes) m.varint(x); w.bytes(4, m.out); }
    for (const e of s.edges ?? []) {
      const x = new Writer();
      x.text(1, e.id ?? '');
      x.text(2, e.sloid ?? '');
      x.text(3, e.label ?? '');
      x.text(4, e.sectors ?? '');
      x.bytes(5, coordBytes(e.pos));
      if (e.bearing != null) x.float(6, e.bearing);
      if (e.level != null) x.float(7, e.level);
      if (e.precision) { x.tag(8, 0); x.varint(e.precision); }
      x.text(9, e.source ?? '');
      if (e.modes?.length) { const m = new Writer(); for (const v of e.modes) m.varint(v); x.bytes(10, m.out); }
      w.bytes(5, x.out);
    }
    tile.bytes(1, w.out);
  }
  return Uint8Array.from(tile.out);
}
