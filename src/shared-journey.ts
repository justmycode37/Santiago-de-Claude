import type { JourneyDest } from './app/state.ts';
import type { JourneyQuery } from './app/time-picker.ts';

export interface SharedJourney {
  from: JourneyDest;
  to: JourneyDest;
  mode: JourneyQuery['mode'];
  at: number; // Unix seconds for the selected connection
  rides: string; // empty for a walk
  description: string;
}

// Search results can contain photos, place data and other fields unrelated to routing.
function endpoint({ title, lngLat, kanteId, subtitle }: JourneyDest): JourneyDest {
  return { title, lngLat, kanteId, subtitle };
}

export function sharedJourneyUrl(page: string, shared: SharedJourney): string {
  const url = new URL(page);
  url.search = '';
  url.hash = 'journey=' + encodeURIComponent(JSON.stringify({ ...shared, from: endpoint(shared.from), to: endpoint(shared.to) }));
  return url.href;
}

function validEnd(end: JourneyDest | null): boolean {
  return !!end && typeof end.title === 'string' && !!end.title.trim()
    && Array.isArray(end.lngLat) && end.lngLat.length === 2 && end.lngLat.every(Number.isFinite)
    && Math.abs(end.lngLat[0]) <= 180 && Math.abs(end.lngLat[1]) <= 90
    && (end.subtitle === undefined || typeof end.subtitle === 'string')
    && (end.kanteId === undefined || typeof end.kanteId === 'string');
}

export function readSharedJourney(hash: string): SharedJourney | null {
  if (!hash.startsWith('#journey=')) return null;
  try {
    const s = JSON.parse(decodeURIComponent(hash.slice('#journey='.length))) as SharedJourney;
    if (!validEnd(s.from) || !validEnd(s.to) || (s.mode !== 'dep' && s.mode !== 'arr')
      || !Number.isSafeInteger(s.at) || !Number.isFinite(new Date(s.at * 1000).getTime())
      || typeof s.rides !== 'string' || typeof s.description !== 'string') return null;
    return { from: endpoint(s.from), to: endpoint(s.to), mode: s.mode, at: s.at, rides: s.rides, description: s.description };
  } catch { return null; }
}

export function sharedQuery(s: SharedJourney): JourneyQuery {
  // The time picker reads local wall time. Round outwards to keep this connection inside the search.
  const date = new Date((s.mode === 'arr' ? Math.ceil(s.at / 60) : Math.floor(s.at / 60)) * 60000);
  const pad = (n: number) => String(n).padStart(2, '0');
  return { mode: s.mode, date: `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}`,
    time: `${pad(date.getHours())}:${pad(date.getMinutes())}` };
}
