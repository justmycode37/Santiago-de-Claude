// The card uses the same journey and live answer as the open trip. Its shared name outlives a timetable.
import { KANTE, type KanteError } from '../engine.ts';
import { KanteJourney, journeyOf, type Journey, type JourneyRide, type RideTripLive } from '../engine-journey.ts';
import { CODE, ChangeLevel, type Journey as Plan } from '../kante-api.ts';
import { held, hear, saidChange, saidLate, saidOf, saidWith } from '../said.ts';
import { sharedQuery } from '../shared-journey.ts';
import type { SavedJourney } from '../saved-places.ts';
import { lineLabel } from '../app/line-ui.ts';
import { rideTrouble } from '../app/ride-trouble.ts';
import { GRACE_S } from './now-rules.ts';
import type { SavedRide, SavedSays } from './saved-card.ts';

const rides = (j: Journey) => j.parts.filter((p): p is JourneyRide => p.type === 'ride');
function resume(s: SavedJourney) {
  if (!s.snapshot || !s.j.rides) return null;
  try {
    const plan: Plan & { station: boolean } = JSON.parse(s.snapshot),
      conn = journeyOf(plan),
      parts = rides(conn);
    if (!parts.length) return null;
    for (const r of parts)
      for (const [n, leg] of r.legs.entries()) {
        if (!leg.tripId || !leg.serviceDate || !leg.from || !leg.to) return null;
        const known = (leg as typeof leg & { known?: RideTripLive }).known;
        if (known?.trip) KanteJourney.take(r, n, { realtime: true, trips: [known.trip] }, known.at);
      }
    return { conn, station: plan.station };
  } catch {
    return null;
  }
}

export function savedTimes(s: SavedJourney) {
  let plan = resume(s),
    retried = false,
    busy = false;
  const state = {
    saved: s,
    asked: null as number | null,
    tried: null as number | null,
    get available() {
      return !!plan && !busy;
    },
    says: (now: number) => saysOf(s, plan, now),
    async refresh(now: number, current: () => boolean) {
      if (!plan || busy || !current()) return;
      busy = true;
      state.tried = now;
      const { conn } = plan;
      try {
        const answer = await KANTE.refresh([held(conn)]);
        if (!current() || !answer?.realtime) return;
        for (const r of rides(conn)) r.legs.forEach((_, n) => KanteJourney.take(r, n, answer, now * 1000));
        hear(conn, answer.said[0]);
        if (answer.trips.length || answer.said[0]?.leave) state.asked = now;
      } catch (e) {
        if ((e as KanteError)?.code !== CODE.NotFound || !current()) throw e;
        if (retried) return void (plan = null);
        retried = true;
        // A timetable may reissue trip IDs. Only the engine's wanted journey is the one saved.
        const j = s.j,
          options = await KanteJourney.plans(j.from.lngLat, j.to, sharedQuery(j), { rides: j.rides }, j.via);
        if (!current()) return;
        if (!options?.shared || !rides(options.shared).length) return void (plan = null);
        plan = { conn: options.shared, station: plan.station };
        state.asked = now;
      } finally {
        busy = false;
      }
    },
  };
  return state;
}

function saysOf(s: SavedJourney, plan: ReturnType<typeof resume>, now: number): SavedSays {
  const parts = plan ? rides(plan.conn) : [],
    first = parts[0],
    said = saidWith(first),
    leave = (plan?.station ? first?.from.dep : said?.leave) ?? s.dep,
    arrive = said?.arrive || s.arr,
    is = arrive <= now ? 'there' : (first?.from.dep ?? leave) <= now - GRACE_S ? 'gone' : 'ahead';
  let off: SavedSays['off'] = null,
    tight = false;
  const lines = parts.map((r) => {
    const ride: SavedRide = {
      label: lineLabel(r.line),
      from: r.from.quay?.stationName || '',
      to: r.to.quay?.stationName || '',
      dep: r.from.dep ?? leave,
      late: saidLate(r),
      category: r.line.category,
      quay: r.from.quay?.label,
      planned: saidOf(r)?.board?.movedFrom,
    };
    const change = saidChange(r)?.level,
      why = rideTrouble(r) ?? (change === ChangeLevel.MISSED ? 'missed' : null);
    if (why && is !== 'there') off ??= { why, ride };
    if (change === ChangeLevel.TIGHT && is !== 'there') tight = true;
    return ride;
  });
  return { is, walk: !plan?.station && said?.beThere != null, leave, arrive, rides: lines, off, tight };
}
