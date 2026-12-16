// The operators' service alerts (the engine's SIRI-SX "situations": works, strikes, closures, replacement buses), as
// the app shows them: on a stop's departure board, on a journey's rows and rides, and in the list "Disruptions" of the
// menu (src/app/disruptions-ui.ts draws them; docs/disruptions.md).
//
// No page here, only the engine's data in and plain values out, so tools/test_disruptions.mts checks it offline.
// Nothing is said when the engine has no alerts: an engine without the "situations" feature, or one without the feed
// (no FEED_SIRI_SX among its meta's feeds), gives no list, and an empty list is not "no disruptions" there.
import { Feed, SituationSeverity, type Leg, type Meta, type Situation, type SituationRef, type ValidityPeriod } from './kante-api.ts';

/** How an alert looks: `severe` (SEVERE and VERY_SEVERE: the alert colour), else `warn`. */
export type SxLevel = 'severe' | 'warn';
export const sxLevel = (s: SituationSeverity | null | undefined): SxLevel => ((s ?? 0) >= SituationSeverity.SEVERE ? 'severe' : 'warn');

/** The engine reads the alerts now: it has the feature and the feed answers (its status names its situations). */
export function sxAvailable(meta: Pick<Meta, 'features' | 'realtime'> | null | undefined): boolean {
  if (!meta || !meta.features.includes('situations')) return false;
  return !!meta.realtime?.feeds.some((f) => f.name === Feed.SIRI_SX && f.journeys != null);
}

/** Alerts from several places (a journey's rides) as one list: each once, the most severe first, else in the order
 *  they came (the engine sorts each list by severity and priority). */
export function mergeSx(lists: readonly (readonly SituationRef[] | null | undefined)[]): SituationRef[] {
  const seen = new Map<string, SituationRef>();
  for (const l of lists) for (const s of l || []) if (s.id && !seen.has(s.id)) seen.set(s.id, s);
  return [...seen.values()].map((s, i) => ({ s, i })).sort((a, b) => b.s.severity - a.s.severity || a.i - b.i).map((x) => x.s);
}

/** The alerts of a journey's rides (the engine puts them on each ride: its stops and its line), each once. */
export const journeySx = (legs: readonly Leg[]): SituationRef[] =>
  mergeSx(legs.map((l) => (l.kind.case === 'ride' ? l.kind.value.situations : null)));

/** When an alert holds, as seen at `nowMs`: the period it is in ("valid until" its end, or "until further notice"
 *  without one), else the next one ("valid from" its start); null when none is known (no periods: always). Times in
 *  ms. (The words are the translation's keys, and read before "Today", "Tomorrow" and a date alike.) */
export type SxWhen = { word: 'Valid until' | 'Valid from'; at: number } | { word: 'Until further notice' } | null;
export function sxWhen(periods: readonly Pick<ValidityPeriod, 'start' | 'end'>[], nowMs: number): SxWhen {
  const now = nowMs / 1000;
  const on = periods.find((p) => (p.start == null || p.start <= now) && (p.end == null || p.end >= now));
  if (on) return on.end != null ? { word: 'Valid until', at: on.end * 1000 } : periods.length ? { word: 'Until further notice' } : null;
  const next = periods.filter((p) => p.start != null && p.start > now).sort((a, b) => a.start! - b.start!)[0];
  return next ? { word: 'Valid from', at: next.start! * 1000 } : null;
}

/** The box "near you" asks for: `km` around a point, [west, south, east, north] in degrees. */
export function boxAround([lng, lat]: LngLat, km: number): [number, number, number, number] {
  const dLat = km / 111.32, dLng = km / (111.32 * Math.cos((lat * Math.PI) / 180));
  return [lng - dLng, lat - dLat, lng + dLng, lat + dLat];
}

/** The words of a situation as they read best, a line each, without saying the same twice (the summary often opens
 *  the description). */
export function sxLines(s: Pick<Situation, 'summary' | 'description' | 'reason' | 'consequence' | 'recommendation' | 'duration'>): string[] {
  const out: string[] = [];
  for (const t of [s.description, s.reason, s.consequence, s.recommendation, s.duration]) {
    for (const line of (t || '').split('\n').map((x) => x.trim()).filter(Boolean)) {
      if (line !== s.summary && !out.includes(line)) out.push(line);
    }
  }
  return out;
}
