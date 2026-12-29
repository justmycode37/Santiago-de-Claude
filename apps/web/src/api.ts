// Connect-Web client for the Kante transit engine plus polyline and coordinate helpers.
import { create } from '@bufbuild/protobuf';
import { Code, ConnectError, createClient, type Client, type Transport } from '@connectrpc/connect';
import { createGrpcWebTransport } from '@connectrpc/connect-web';
import serverConfig from '../../../shared/server.json' with { type: 'json' };
import {
  BBoxSchema,
  CoordSchema,
  DeparturesRequestSchema,
  Engine,
  HeldJourneySchema,
  HeldLegSchema,
  HeldRideSchema,
  HeldWalkSchema,
  MetaRequestSchema,
  PlaceRefSchema,
  PlanOptionsSchema,
  PlanRequestSchema,
  RefreshRequestSchema,
  ReverseRequestSchema,
  SearchRequestSchema,
  Stairs,
  TripRequestSchema,
  VehiclesRequestSchema,
  ViaSchema,
  WalkRequestSchema,
  type BBox,
  type Coord,
  type DeparturesResponse,
  type HeldJourney,
  type Journey,
  type Meta,
  type Mode,
  type Place,
  type PlaceRef,
  type PlanResponse,
  type RefreshResponse,
  type SearchResponse,
  type Trip,
  type VehiclesResponse,
  type Walk,
} from './gen/kante/v1/engine_pb.js';

export type LngLat = [number, number];

export type ApiErrorKind = 'offline' | 'timeout' | 'not_found' | 'invalid' | 'canceled' | 'server';

export class ApiError extends Error {
  readonly kind: ApiErrorKind;
  readonly code?: Code;

  constructor(message: string, kind: ApiErrorKind, code?: Code, cause?: unknown) {
    super(message, cause === undefined ? undefined : { cause });
    this.name = 'ApiError';
    this.kind = kind;
    this.code = code;
  }
}

export interface StorageRead {
  getItem(key: string): string | null;
}

export interface PlanParams {
  from: PlaceInput;
  to: PlaceInput;
  via?: { place: PlaceInput; stayS?: number }[];
  timeSec?: number | null;
  arriveBy?: boolean;
  modes?: Mode[];
  stepFree?: boolean;
  walkSpeed?: number;
  page?: string;
  wantedRides?: string;
  signal?: AbortSignal;
}

export interface PlaceInput {
  id?: string;
  name?: string;
  lat: number;
  lon: number;
}

export interface SearchParams {
  query: string;
  near?: { lat: number; lon: number } | null;
  limit?: number;
  signal?: AbortSignal;
}

export interface DeparturesParams {
  station?: string;
  quay?: string;
  timeSec?: number;
  limit?: number;
  signal?: AbortSignal;
}

declare const __DEFAULT_ENGINE__: string | undefined;

export const ENGINE_OVERRIDE_KEY = 'santiago.engineUrl';
export const DEFAULT_ENGINE_URL: string = (
  typeof __DEFAULT_ENGINE__ === 'string' && __DEFAULT_ENGINE__.length > 0 ? __DEFAULT_ENGINE__ : serverConfig.engine
).replace(/\/+$/, '');

export function normalizeEngineUrl(raw: string | null | undefined): string | null {
  if (!raw) return null;
  const trimmed = raw.trim();
  if (!trimmed) return null;
  try {
    const parsed = new URL(trimmed);
    if (parsed.protocol !== 'http:' && parsed.protocol !== 'https:') return null;
    return parsed.href.replace(/\/+$/, '');
  } catch {
    return null;
  }
}

export function isLocalDevHost(hostname?: string | null): boolean {
  const host = (hostname ?? '').trim().toLowerCase();
  return host === '' || host === 'localhost' || host === '127.0.0.1' || host === '[::1]' || host === '::1';
}

export function resolveEngineUrl(search?: string, storage?: StorageRead | null, hostname?: string): string {
  if (isLocalDevHost(hostname)) {
    const params = new URLSearchParams(search ?? '');
    const fromQuery = normalizeEngineUrl(params.get('engine') ?? params.get('kante'));
    if (fromQuery) return fromQuery;
  }

  if (storage) {
    try {
      const stored = normalizeEngineUrl(storage.getItem(ENGINE_OVERRIDE_KEY));
      if (stored) return stored;
    } catch {
      // Ignore storage access errors in restricted browsing modes.
    }
  }

  return DEFAULT_ENGINE_URL;
}

export function coord(lat: number, lon: number): Coord {
  return create(CoordSchema, {
    latE7: Math.round(lat * 1e7),
    lonE7: Math.round(lon * 1e7),
  });
}

export function ll(point: Coord | undefined | null): LngLat {
  if (!point) return [0, 0];
  return [point.lonE7 / 1e7, point.latE7 / 1e7];
}

export function latLonOf(point: Coord | undefined | null): { lat: number; lon: number } {
  if (!point) return { lat: 0, lon: 0 };
  return { lat: point.latE7 / 1e7, lon: point.lonE7 / 1e7 };
}

export function bboxOf(south: number, west: number, north: number, east: number): BBox {
  return create(BBoxSchema, {
    southWest: coord(south, west),
    northEast: coord(north, east),
  });
}

export function toPlaceRef(place: PlaceInput): PlaceRef {
  return create(PlaceRefSchema, {
    id: place.id || undefined,
    name: place.name || undefined,
    pos: coord(place.lat, place.lon),
  });
}

export function decodePath(encoded: string, precision: 5 | 7 = 5): LngLat[] {
  if (!encoded) return [];
  const factor = precision === 7 ? 1e7 : 1e5;
  const points: LngLat[] = [];
  let index = 0;
  let lat = 0;
  let lon = 0;

  while (index < encoded.length) {
    const dLat = readVarint(encoded, index);
    if (!dLat) break;
    lat += dLat.delta;
    index = dLat.next;

    const dLon = readVarint(encoded, index);
    if (!dLon) break;
    lon += dLon.delta;
    index = dLon.next;

    points.push([lon / factor, lat / factor]);
  }

  return points;
}

function readVarint(encoded: string, start: number): { delta: number; next: number } | null {
  let result = 0;
  let shift = 0;
  let index = start;
  while (index < encoded.length) {
    const byte = encoded.charCodeAt(index++) - 63;
    if (byte < 0) return null;
    result |= (byte & 0x1f) << shift;
    shift += 5;
    if (byte < 0x20) {
      const delta = (result & 1) !== 0 ? ~(result >> 1) : result >> 1;
      return { delta, next: index };
    }
  }
  return null;
}

export function encodePath(points: readonly LngLat[], precision: 5 | 7 = 5): string {
  if (points.length === 0) return '';
  const factor = precision === 7 ? 1e7 : 1e5;
  let prevLat = 0;
  let prevLon = 0;
  let output = '';

  for (const [lon, lat] of points) {
    const latInt = Math.round(lat * factor);
    const lonInt = Math.round(lon * factor);
    output += writeSigned(latInt - prevLat);
    output += writeSigned(lonInt - prevLon);
    prevLat = latInt;
    prevLon = lonInt;
  }

  return output;
}

function writeSigned(value: number): string {
  let encoded = value < 0 ? ~(value << 1) : value << 1;
  let out = '';
  while (encoded >= 0x20) {
    out += String.fromCharCode((0x20 | (encoded & 0x1f)) + 63);
    encoded >>>= 5;
  }
  out += String.fromCharCode(encoded + 63);
  return out;
}

export function buildHeldJourney(
  planned: Journey,
  current: Journey = planned,
  lastRefreshedAtSec?: number,
): HeldJourney {
  const legs = planned.legs.map((leg, index) => {
    if (leg.kind.case === 'ride') {
      const r = leg.kind.value;
      const curLeg = current.legs[index];
      const curRide = curLeg?.kind.case === 'ride' ? curLeg.kind.value : r;
      const hasLast = typeof lastRefreshedAtSec === 'number' && lastRefreshedAtSec > 0;
      return create(HeldLegSchema, {
        kind: {
          case: 'ride',
          value: create(HeldRideSchema, {
            tripId: r.tripId,
            serviceDate: r.serviceDate,
            fromSeq: r.from?.seq ?? 0,
            toSeq: r.to?.seq ?? 0,
            dep: r.from?.dep ?? r.from?.aimedDep,
            arr: r.to?.arr ?? r.to?.aimedArr,
            stayOnBoard: r.stayOnBoard,
            onboard: r.onboard,
            lastDep: hasLast ? (curRide.from?.dep ?? curRide.from?.aimedDep) : undefined,
            lastArr: hasLast ? (curRide.to?.arr ?? curRide.to?.aimedArr) : undefined,
            lastAt: hasLast ? lastRefreshedAtSec : undefined,
            cancelled: curRide.cancelled,
          }),
        },
      });
    }
    if (leg.kind.case === 'walk') {
      const w = leg.kind.value;
      return create(HeldLegSchema, {
        kind: {
          case: 'walk',
          value: create(HeldWalkSchema, {
            kind: w.kind,
            dep: w.dep,
            durationS: w.durationS,
            distanceM: w.distanceM,
            door: w.door !== undefined,
          }),
        },
      });
    }
    return create(HeldLegSchema, {});
  });

  return create(HeldJourneySchema, {
    legs,
    said: current.said ?? planned.said,
  });
}

const CONNECT_ERR: Partial<Record<Code, [ApiErrorKind, string]>> = {
  [Code.Canceled]: ['canceled', 'Request canceled'],
  [Code.DeadlineExceeded]: ['timeout', 'Request timed out'],
  [Code.NotFound]: ['not_found', 'Not found'],
  [Code.InvalidArgument]: ['invalid', 'Invalid request'],
  [Code.FailedPrecondition]: ['invalid', 'Invalid request'],
  [Code.OutOfRange]: ['invalid', 'Invalid request'],
  [Code.Unavailable]: ['offline', 'Engine unavailable'],
};

export function mapApiError(err: unknown): ApiError {
  if (err instanceof ApiError) return err;
  if (err instanceof ConnectError) {
    const [kind, fallback] = CONNECT_ERR[err.code] ?? ['server', err.message];
    return new ApiError(err.rawMessage || fallback, kind, err.code, err);
  }
  if (err instanceof Error) {
    if (err.name === 'AbortError') return new ApiError('Request canceled', 'canceled', undefined, err);
    if (err.name === 'TypeError') return new ApiError(err.message || 'Network error', 'offline', undefined, err);
    return new ApiError(err.message, 'server', undefined, err);
  }
  return new ApiError(String(err), 'server');
}

export interface KanteApi {
  readonly baseUrl: string;
  getMeta(signal?: AbortSignal): Promise<Meta>;
  search(params: SearchParams): Promise<SearchResponse>;
  reverse(lat: number, lon: number, station?: string, signal?: AbortSignal): Promise<Place>;
  plan(params: PlanParams): Promise<PlanResponse>;
  planWalk(
    from: PlaceInput,
    to: PlaceInput,
    options?: { stepFree?: boolean; walkSpeed?: number },
    signal?: AbortSignal,
  ): Promise<Walk>;
  departures(params: DeparturesParams): Promise<DeparturesResponse>;
  getTrip(id: string, date: string, timeSec?: number, signal?: AbortSignal): Promise<Trip>;
  refresh(
    journeys: Journey[],
    timeSec?: number,
    signal?: AbortSignal,
    currentJourneys?: (Journey | undefined)[],
    lastRefreshedAtSecs?: (number | undefined)[],
  ): Promise<RefreshResponse>;
  vehicles(bbox: BBox, timeSec?: number, signal?: AbortSignal): Promise<VehiclesResponse>;
}

function buildPlanOptions(options?: { stepFree?: boolean; walkSpeed?: number; modes?: Mode[] }) {
  return create(PlanOptionsSchema, {
    walkSpeed: options?.walkSpeed,
    stairs: options?.stepFree ? Stairs.NEVER : Stairs.OK,
    wheelchair: options?.stepFree ? true : undefined,
    modes: options?.modes && options.modes.length > 0 ? options.modes : [],
  });
}

export function createApiClient(baseUrl: string, transport?: Transport): KanteApi {
  const cleanBase = baseUrl.replace(/\/+$/, '');
  const rpc: Client<typeof Engine> = createClient(
    Engine,
    transport ?? createGrpcWebTransport({ baseUrl: cleanBase, useBinaryFormat: true }),
  );
  const call = async <T>(fn: () => Promise<T>): Promise<T> => {
    try {
      return await fn();
    } catch (err) {
      throw mapApiError(err);
    }
  };

  return {
    baseUrl: cleanBase,
    getMeta: (signal) => call(() => rpc.getMeta(create(MetaRequestSchema, {}), { signal })),
    search: ({ query, near, limit = 10, signal }) =>
      call(() =>
        rpc.search(
          create(SearchRequestSchema, { q: query, near: near ? coord(near.lat, near.lon) : undefined, limit }),
          {
            signal,
          },
        ),
      ),
    reverse: (lat, lon, station, signal) =>
      call(() =>
        rpc.reverse(create(ReverseRequestSchema, { pos: coord(lat, lon), station: station || undefined }), { signal }),
      ),
    plan: (params) => {
      const via = (params.via ?? []).map((e) =>
        create(ViaSchema, { station: e.place.id ?? '', stayS: e.stayS ?? 0, place: toPlaceRef(e.place) }),
      );
      const req = create(PlanRequestSchema, {
        start: { case: 'from', value: toPlaceRef(params.from) },
        to: toPlaceRef(params.to),
        time: params.timeSec ?? undefined,
        arriveBy: Boolean(params.arriveBy),
        options: buildPlanOptions(params),
        page: params.page || undefined,
        via,
        choose: params.wantedRides ? { lessOutside: false, wanted: { rides: params.wantedRides } } : undefined,
      });
      return call(() => rpc.plan(req, { signal: params.signal }));
    },
    planWalk: (from, to, options, signal) =>
      call(() =>
        rpc.planWalk(
          create(WalkRequestSchema, { from: toPlaceRef(from), to: toPlaceRef(to), options: buildPlanOptions(options) }),
          {
            signal,
          },
        ),
      ),
    departures: ({ station, quay, timeSec, limit = 25, signal }) => {
      const at = quay
        ? ({ case: 'quay', value: quay } as const)
        : station
          ? ({ case: 'station', value: station } as const)
          : ({ case: undefined, value: undefined } as const);
      return call(() => rpc.departures(create(DeparturesRequestSchema, { at, time: timeSec, limit }), { signal }));
    },
    getTrip: (id, date, timeSec, signal) =>
      call(() => rpc.getTrip(create(TripRequestSchema, { id, date, t: timeSec }), { signal })),
    refresh: (journeys, timeSec, signal, currentJourneys, lastRefreshedAtSecs) =>
      call(() =>
        rpc.refresh(
          create(RefreshRequestSchema, {
            journeys: journeys.map((j, i) => buildHeldJourney(j, currentJourneys?.[i] ?? j, lastRefreshedAtSecs?.[i])),
            t: timeSec,
          }),
          { signal },
        ),
      ),
    vehicles: (bbox, timeSec, signal) =>
      call(() => rpc.vehicles(create(VehiclesRequestSchema, { bbox, t: timeSec }), { signal })),
  };
}
