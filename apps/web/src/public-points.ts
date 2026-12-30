import type { KanteAsk } from './engine.ts';
import { coord, type PlaceRefSchema, type PlanRequestSchema } from './kante-api.ts';
import { loadRules, rulesNow } from './rules.ts';
import type { JourneyDest, JourneyVia, SharedJourney } from './shared-journey.ts';

// Only fresh directory results allow sending coordinates. Reading them back does not restore permission.
const points = new WeakSet<LngLat>();
export function publicPoint([lon, lat]: LngLat): LngLat {
  const point: LngLat = [lon, lat];
  points.add(point);
  Object.freeze(point);
  return point;
}
type Endpoint = { id: string; attested: boolean; saved: boolean };
function selection(evidence: 'station' | 'directory', from: Endpoint, to: Endpoint, via: Endpoint[]) {
  return rulesNow()?.<boolean>('privacy', { selection: { evidence, from, to, via, intent: 'select' } }) === true;
}
const directory = (p: LngLat) => ({ id: '', attested: points.has(p), saved: false });
export const publicRoute = (from: LngLat, to: LngLat, via: { lngLat: LngLat }[] = []) =>
  selection(
    'directory',
    directory(from),
    directory(to),
    via.map((v) => directory(v.lngLat)),
  );

// An incoming link can ask by station ID alone. Even an old link's coordinates stay private.
// Keep this permission on the original route only, out of bookmarks and browser history.
const links = new WeakMap<JourneyDest, SharedJourney>();
export const incomingLink = (trip: SharedJourney) => void links.set(trip.to, trip);
export function linkedStation(from: LngLat, to: JourneyDest, via: JourneyVia | null) {
  const trip = links.get(to);
  if (!trip || trip.from.lngLat !== from || (trip.via ?? null) !== via) return;
  const endpoint = (p: JourneyDest) => ({ id: p.kanteId ?? '', attested: true, saved: false });
  const stops: Endpoint[] = [];
  for (let v = via; v; v = v.next ?? null) stops.push(endpoint(v));
  return selection('station', endpoint(trip.from), endpoint(to), stops) ? trip.from.kanteId : undefined;
}

// Carry a fresh directory selection across the coordinate conversion only.
// Cloning a request or reading one from storage does not reproduce this grant.
const coordinates = new WeakSet<object>();
export function routeCoord(point: LngLat) {
  const pos = coord(point);
  if (points.has(point)) coordinates.add(Object.freeze(pos));
  return pos;
}

const stationLinks = new WeakSet<object>();
export function linkStart(id: string) {
  const from = Object.freeze({ id, exact: true });
  stationLinks.add(from);
  return from;
}

type Plan = KanteAsk<typeof PlanRequestSchema>;
type Place = KanteAsk<typeof PlaceRefSchema>;
function hasUnknownFields(value: unknown): boolean {
  if (!value || typeof value !== 'object') return false;
  if ('$unknown' in value && value.$unknown) return true;
  return Object.values(value).some(hasUnknownFields);
}
function facts(p: Place | undefined, legacy = false) {
  if (!p) return null;
  const positioned = p.pos != null;
  return {
    id: p.id ?? '',
    exact: p.exact ?? false,
    positioned,
    extra: legacy || p.name != null || p.heading != null || p.quay != null,
  };
}

/** Validate and copy together. The async transport must never see later edits to a checked request. */
export async function publicPlan(req: Plan): Promise<Plan | null> {
  try {
    if (req.start?.case !== 'from' || hasUnknownFields(req)) return null;
    const from = req.start.value;
    // Only the host can attest a fresh selection. A link never inherits a directory grant,
    // and one unmarked coordinate anywhere in the request keeps it on this device.
    const places = [from, req.to, ...(req.via ?? []).map((v) => v.place)];
    if (places.some((p) => p?.pos != null && !coordinates.has(p.pos))) return null;
    const plan = {
      source: stationLinks.has(from) ? 'link' : places.some((p) => p?.pos != null) ? 'directory' : 'stations',
      from: facts(from),
      to: facts(req.to),
      via: (req.via ?? []).map((v) => facts(v.place, !!v.station)),
      wanted: req.choose?.wanted != null,
    };
    const snapshot = structuredClone(req);
    const ask = await loadRules();
    return ask<boolean>('privacy', { plan }) === true ? snapshot : null;
  } catch {
    return null;
  }
}

export async function publicStation(id: string): Promise<boolean> {
  try {
    const ask = await loadRules();
    return ask<boolean>('privacy', { reverse: { id, positioned: false } }) === true;
  } catch {
    return false;
  }
}
