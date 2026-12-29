// Compact versioned URL share link encoder/decoder compatible across Web, Android, and iOS.
import type { Journey } from './gen/kante/v1/engine_pb.js';

export interface SharedPlace {
  i?: string;
  n?: string;
  y?: number;
  x?: number;
}

export interface SharedTrip {
  v: 1;
  f: SharedPlace;
  t: SharedPlace;
  via?: SharedPlace[];
  at?: number;
  ab?: boolean;
  w?: string[];
}

export function base64UrlEncode(bytes: Uint8Array): string {
  return btoa(String.fromCharCode(...bytes))
    .replace(/\+/g, '-')
    .replace(/\//g, '_')
    .replace(/=+$/g, '');
}

export function base64UrlDecode(token: string): Uint8Array | null {
  if (!token || !/^[A-Za-z0-9_-]+$/.test(token)) return null;
  const padded = token.replace(/-/g, '+').replace(/_/g, '/') + '='.repeat((4 - (token.length % 4)) % 4);
  try {
    return Uint8Array.from(atob(padded), (c) => c.charCodeAt(0));
  } catch {
    return null;
  }
}

function roundCoord(value: number): number {
  return Math.round(value * 1e6) / 1e6;
}

function cleanPlace(place: SharedPlace): SharedPlace {
  const out: SharedPlace = {};
  if (typeof place.i === 'string' && place.i.trim()) out.i = place.i.trim();
  if (typeof place.n === 'string' && place.n.trim()) out.n = place.n.trim();
  if (typeof place.y === 'number' && Number.isFinite(place.y)) out.y = roundCoord(place.y);
  if (typeof place.x === 'number' && Number.isFinite(place.x)) out.x = roundCoord(place.x);
  return out;
}

function parseSharedPlace(raw: unknown): SharedPlace | null {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return null;
  const obj = raw as Record<string, unknown>;
  const place: SharedPlace = {};

  if (typeof obj.i === 'string' && obj.i.trim()) place.i = obj.i.trim();
  if (typeof obj.n === 'string' && obj.n.trim()) place.n = obj.n.trim();

  const hasY = typeof obj.y === 'number' && Number.isFinite(obj.y) && obj.y >= -90 && obj.y <= 90;
  const hasX = typeof obj.x === 'number' && Number.isFinite(obj.x) && obj.x >= -180 && obj.x <= 180;
  if (hasY && hasX) {
    place.y = obj.y as number;
    place.x = obj.x as number;
  } else if (obj.y !== undefined || obj.x !== undefined) {
    return null;
  }

  if (!place.i && (place.y === undefined || place.x === undefined)) return null;
  return place;
}

export function encodeSharePayload(trip: SharedTrip): string {
  const payload: SharedTrip = { v: 1, f: cleanPlace(trip.f), t: cleanPlace(trip.t) };
  if (trip.via?.length) payload.via = trip.via.map(cleanPlace);
  if (typeof trip.at === 'number' && Number.isFinite(trip.at)) payload.at = Math.floor(trip.at);
  if (typeof trip.ab === 'boolean') payload.ab = trip.ab;
  if (trip.w?.length) payload.w = trip.w.filter((s) => typeof s === 'string' && s.trim().length > 0);
  return base64UrlEncode(new TextEncoder().encode(JSON.stringify(payload)));
}

export function decodeSharePayload(token: string): SharedTrip | null {
  const bytes = base64UrlDecode(token.trim());
  if (!bytes) return null;
  let parsed: unknown;
  try {
    parsed = JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(bytes));
  } catch {
    return null;
  }
  if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) return null;
  const obj = parsed as Record<string, unknown>;
  if (obj.v !== 1) return null;
  const from = parseSharedPlace(obj.f);
  const to = parseSharedPlace(obj.t);
  if (!from || !to) return null;

  const result: SharedTrip = { v: 1, f: from, t: to };
  if (obj.via !== undefined) {
    if (!Array.isArray(obj.via)) return null;
    const vias = obj.via.map(parseSharedPlace);
    if (vias.some((p) => !p)) return null;
    if (vias.length > 0) result.via = vias as SharedPlace[];
  }
  if (obj.at !== undefined) {
    if (typeof obj.at !== 'number' || !Number.isFinite(obj.at) || obj.at < 0) return null;
    result.at = Math.floor(obj.at);
  }
  if (obj.ab !== undefined) {
    if (typeof obj.ab !== 'boolean') return null;
    result.ab = obj.ab;
  }
  if (obj.w !== undefined) {
    if (!Array.isArray(obj.w) || obj.w.some((s) => typeof s !== 'string' || !s.trim())) return null;
    if (obj.w.length > 0) result.w = obj.w as string[];
  }
  return result;
}

export function buildShareUrl(baseUrl: string, trip: SharedTrip): string {
  const token = encodeSharePayload(trip);
  try {
    const url = new URL(baseUrl);
    url.search = '';
    url.hash = `trip=${token}`;
    return url.toString();
  } catch {
    const clean = baseUrl.split('#')[0].split('?')[0];
    return `${clean}#trip=${token}`;
  }
}

export function extractShareToken(urlOrFragment: string): string | null {
  const input = urlOrFragment.trim();
  if (!input) return null;
  if (input.startsWith('#') || input.startsWith('?')) return new URLSearchParams(input.slice(1)).get('trip');
  const read = (s: string) => (s.length > 1 ? new URLSearchParams(s.slice(1)).get('trip') : null);
  try {
    const parsed = new URL(input);
    return read(parsed.hash) || parsed.searchParams.get('trip');
  } catch {
    const h = input.indexOf('#');
    const q = input.indexOf('?');
    return (h >= 0 ? read(input.slice(h)) : null) || (q >= 0 ? read(h > q ? input.slice(q, h) : input.slice(q)) : null);
  }
}

export function parseShareUrl(urlOrFragment: string): SharedTrip | null {
  const token = extractShareToken(urlOrFragment);
  if (!token) return null;
  return decodeSharePayload(token);
}

/** Extract compact cross-platform wanted ride descriptors: `LINE|FROM_STATION|AIMED_DEP|TO_STATION`. */
export function wantedRidesFromJourney(journey: Journey): string[] {
  const rides: string[] = [];
  for (const leg of journey.legs) {
    if (leg.kind.case !== 'ride') continue;
    const ride = leg.kind.value;
    const lineName = (ride.line?.name || ride.line?.category || '').replace(/[\s|]+/g, '');
    const fromId = ride.from?.quay?.stationId ?? '';
    const toId = ride.to?.quay?.stationId ?? '';
    const dep = ride.from?.aimedDep ?? ride.from?.dep ?? 0;
    if (lineName && fromId && toId && dep > 0) {
      rides.push(`${lineName}|${fromId}|${dep}|${toId}`);
    }
  }
  return rides;
}

/** Convert cross-platform wanted descriptors (`LINE|FROM|DEP|TO`) to engine `Wanted.rides` (`st:FROM|DEP|st:TO|LINE`). */
export function wantedRidesToEngineParam(wanted: readonly string[]): string {
  const ensureStation = (id: string) => (id.startsWith('st:') ? id : `st:${id}`);
  return wanted
    .map((entry) => {
      const parts = entry.split('|');
      if (parts.length !== 4) return '';
      const [line, from, dep, to] = parts;
      if (!line || !from || !dep || !to) return '';
      return `${ensureStation(from)}|${dep}|${ensureStation(to)}|${line}`;
    })
    .filter(Boolean)
    .join(' ');
}

export function tripFromJourney(
  journey: Journey,
  from: SharedPlace,
  to: SharedPlace,
  via: readonly SharedPlace[] = [],
  arriveBy = false,
): SharedTrip {
  const wanted = wantedRidesFromJourney(journey);
  const at = arriveBy ? journey.arr : journey.dep;
  const trip: SharedTrip = {
    v: 1,
    f: cleanPlace(from),
    t: cleanPlace(to),
    at: at || undefined,
    ab: arriveBy,
  };
  if (via.length > 0) trip.via = via.map(cleanPlace);
  if (wanted.length > 0) trip.w = wanted;
  return trip;
}
