// Shared fixtures, protobuf/MVT builders, storage stubs, and table-driven assertion helpers for tools/test_*.mts.
import assert from 'node:assert/strict';
import { create, toBinary } from '@bufbuild/protobuf';
import { PlatformTileSchema } from '../src/gen/kante/v1/engine_pb.js';
import { QuayPrecision as PRECISION } from '../src/gen/kante/v1/engine_api.js';
import { useBackend } from '../src/store.ts';

export const BERN_ID = 'st:Parentch:1:sloid:7000';
export const BERLIN_ID = 'st:de:11000:900003201';
export const WIEN_ID = 'st:at:49:1349';

export const pbCoord = ([lon, lat]: readonly [number, number]) => ({ latE7: Math.round(lat * 1e7), lonE7: Math.round(lon * 1e7) });
export const pbBox = (w: number, s: number, e: number, n: number) => ({ southWest: pbCoord([w, s]), northEast: pbCoord([e, n]) });
export const mkReg = (id: string, w: number, s: number, e: number, n: number) => ({ id, name: id, countries: [id], features: ['walk'], bounds: pbBox(w, s, e, n) });
export const tick = () => new Promise<void>((r) => setTimeout(r, 0));

export type InEdge = { id?: string; sloid?: string; label?: string; sectors?: string; pos: readonly [number, number]; bearing?: number; level?: number; precision?: number; source?: string; modes?: number[] };
export type InStation = { id: string; name?: string; pos: readonly [number, number]; modes?: number[]; edges?: InEdge[] };

export const BERLIN_ST: InStation = {
  id: BERLIN_ID, name: 'S+U Berlin Hauptbahnhof', pos: [13.369545, 52.525592], modes: [1, 4, 2, 3],
  edges: [
    { id: 'de:11000:900003201:2:8', sloid: 'de:11000:900003201:2:8', label: '8', sectors: 'AB', pos: [13.36892, 52.52493], bearing: 91.5, level: -2, precision: PRECISION.EDGE, source: 'zhv' },
    { id: 'de:11000:900003201:1:50', sloid: 'de:11000:900003201:1:50', label: '', pos: [13.3701, 52.5262], precision: PRECISION.EDGE, source: 'osm' },
    { id: 'delfi:900003201:x', label: '13', pos: [13.369545, 52.525592], precision: PRECISION.EDGE_AT_STATION, source: 'feed' },
    { id: 'de:11000:900003201', pos: [13.369545, 52.525592], precision: PRECISION.STATION },
  ],
};
export const DORF_ST: InStation = {
  id: 'st:de:08335:6554', name: 'Dorf, Rathaus', pos: [9.01, 47.71], modes: [3],
  edges: [{ id: 'de:08335:6554', pos: [9.01, 47.71], precision: PRECISION.STATION }],
};

export function encodeTile(stations: InStation[]): Uint8Array {
  return toBinary(PlatformTileSchema, create(PlatformTileSchema, {
    stations: stations.map((s) => ({
      id: s.id, name: s.name ?? '', pos: pbCoord(s.pos), modes: s.modes ?? [],
      edges: (s.edges ?? []).map((e) => ({
        id: e.id ?? '', sloid: e.sloid ?? '', label: e.label ?? '', sectors: e.sectors ?? '', pos: pbCoord(e.pos),
        bearing: e.bearing, level: e.level, precision: e.precision ?? 0, source: e.source ?? '', modes: e.modes ?? [],
      })),
    })),
  }));
}

export function memStore(init?: Record<string, string>) {
  const data = new Map<string, string>(Object.entries(init ?? {}));
  const store = {
    data,
    getItem: (k: string) => (data.has(k) ? data.get(k)! : null),
    setItem: (k: string, v: string) => void data.set(k, String(v)),
    removeItem: (k: string) => void data.delete(k),
  };
  useBackend(store);
  return store;
}

export function mvtVarint(n: number): number[] {
  const out: number[] = [];
  while (n > 127) { out.push((n & 127) | 128); n = Math.floor(n / 128); }
  out.push(n);
  return out;
}
export const mvtField = (f: number, bytes: number[]) => [...mvtVarint((f << 3) | 2), ...mvtVarint(bytes.length), ...bytes];
export const mvtStr = (s: string) => [...new TextEncoder().encode(s)];
const zigzag = (n: number) => (n << 1) ^ (n >> 31);
export function mvtGeom(pts: [number, number][], close: boolean, from: [number, number] = [0, 0]): number[] {
  const out = [...mvtVarint((1 << 3) | 1), ...mvtVarint(zigzag(pts[0][0] - from[0])), ...mvtVarint(zigzag(pts[0][1] - from[1]))];
  if (pts.length > 1) out.push(...mvtVarint(((pts.length - 1) << 3) | 2));
  for (let i = 1; i < pts.length; i++) out.push(...mvtVarint(zigzag(pts[i][0] - pts[i - 1][0])), ...mvtVarint(zigzag(pts[i][1] - pts[i - 1][1])));
  return close ? [...out, ...mvtVarint((1 << 3) | 7)] : out;
}

/** Check each `[got, want, msg]` tuple with strictEqual. */
export function checkEq(rows: readonly (readonly [unknown, unknown, string])[]): void {
  for (const [got, want, msg] of rows) assert.strictEqual(got, want, msg);
}
/** Check each `[got, want, msg]` tuple with deepStrictEqual. */
export function checkDeep(rows: readonly (readonly [unknown, unknown, string])[]): void {
  for (const [got, want, msg] of rows) assert.deepStrictEqual(got, want, msg);
}
/** Check `fn(input)` against `want` for every `[input, want]` row with a clear message. */
export function checkFn<A, R>(fn: (a: A) => R, rows: readonly (readonly [A, R])[], name: string): void {
  for (const [a, want] of rows) assert.deepStrictEqual(fn(a), want, `${name}(${JSON.stringify(a)})`);
}
/** Check `fn(...args)` against `want` for every `[args, want]` row. */
export function checkFnN<A extends readonly unknown[], R>(fn: (...a: A) => R, rows: readonly (readonly [A, R])[], name: string): void {
  for (const [a, want] of rows) assert.deepStrictEqual(fn(...a), want, `${name}(${a.map((x) => JSON.stringify(x)).join(', ')})`);
}
