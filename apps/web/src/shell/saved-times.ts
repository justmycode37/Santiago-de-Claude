// The card uses the same journey and live answer as the open trip. Its shared name outlives a timetable.
import { KANTE, type KanteError } from '../engine.ts';
import { KanteJourney, show, type Journey, type JourneyRide } from '../engine-journey.ts';
import { CODE, ChangeLevel } from '../kante-api.ts';
import { saidChange, saidLate, saidOf, saidWith } from '../said.ts';
import { journeyRules } from '../plan-flow.ts';
import { sharedQuery } from '../shared-journey.ts';
import { SAVED_JOURNEYS, type SavedJourney } from '../saved-places.ts';
import { restoreSnapshot, snapshotOf } from '../saved-snapshot.ts';
import { hasWords, loadWords } from '../told.ts';
import * as Timeline from '../timeline-wire.ts';
import { lineLabel } from '../app/line-ui.ts';
import { rideTrouble } from '../app/ride-trouble.ts';
import { cardPlan, GRACE_S } from './now-rules.ts';
import type { SavedRide, SavedSays } from './saved-card.ts';

const rides = (j: Journey) => j.parts.filter((p): p is JourneyRide => p.type === 'ride');
function resume(s: SavedJourney) {
  if (!s.snapshot || !s.j.rides) return null;
  try {
    return restoreSnapshot(s.snapshot);
  } catch {
    return null;
  }
}

export function savedTimes(s: SavedJourney) {
  let plan: ReturnType<typeof resume> = null,
    retried = false,
    busy = false;
  const stamps = () => (plan ? rides(plan.conn).flatMap((r) => r.live.map((k) => k.at / 1000)) : []);
  const state = {
    saved: s,
    asked: null as number | null,
    /** Until then it is as it was written down. null: it is read already. */
    opened: null as Promise<void> | null,
    // A partial answer can postpone the next poll, but cannot freshen a missing ride.
    get heard() {
      return plan ? Math.min(...stamps()) || null : null;
    },
    tried: null as number | null,
    get available() {
      return !!plan && !busy;
    },
    says: (now: number): SavedSays => saysOf(state.saved, plan, now),
    async refresh(now: number, current: () => boolean, signal?: AbortSignal) {
      if (!plan || busy || !current()) return;
      busy = true;
      state.tried = now;
      const { conn } = plan;
      try {
        const q = { journeys: [conn.words], now },
          [asks] = Timeline.ask(journeyRules(), { ...q, whole: true }).requests,
          answer = await KANTE.refresh(asks.question, signal);
        if (!current()) return;
        const [news] = Timeline.hear(journeyRules(), { ...q, answer });
        // The engine can repeat the last assessment when no trip has a new observation.
        if (!news?.checked || news.news === 'none') throw new Error('saved journey: no live observation');
        show(conn, news.shown);
        state.asked = now;
      } catch (e) {
        if ((e as KanteError)?.code !== CODE.NotFound || !current()) throw e;
        if (retried) return void (plan = null);
        // A timetable may reissue trip IDs. Only the engine's wanted journey is the one saved.
        const j = s.j,
          options = await KanteJourney.plans(
            j.from.lngLat,
            j.to,
            sharedQuery(j),
            { rides: j.rides },
            j.via,
            cardPlan(signal),
          );
        if (!current()) return;
        retried = true;
        if (!options?.shared || !saidWith(rides(options.shared)[0])?.leave) return void (plan = null);
        plan = { conn: options.shared, station: plan.station };
        // The timetable renewed the trip IDs. Their first live check is still due.
        state.asked = state.tried = null;
      } finally {
        busy = false;
      }
      const snapshot = snapshotOf(plan.conn, plan.station, state.saved.snapshot);
      if (snapshot)
        state.saved =
          SAVED_JOURNEYS.refresh(state.saved, snapshot, plan.conn.said?.arrive || plan.conn.arr, now * 1000) ??
          state.saved;
    },
  };
  const open = () => {
    plan = resume(s);
    state.asked = Math.max(0, ...stamps()) || null;
  };
  // (the page starts without what its journey is read with)
  if (hasWords() || !s.snapshot) open();
  else state.opened = loadWords().then(open);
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
  const lines = parts.map((r, i) => {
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
    const change = i === 0 && !plan?.station && ride.dep > now ? said?.first?.level : saidChange(r)?.level,
      why = rideTrouble(r) ?? (change === ChangeLevel.MISSED ? 'missed' : null);
    if (why && is !== 'there') off ??= { why, ride };
    if (change === ChangeLevel.TIGHT && is !== 'there') tight = true;
    return ride;
  });
  return { is, walk: !plan?.station && said?.beThere != null, leave, arrive, rides: lines, off, tight };
}
