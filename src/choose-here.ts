// The list of journeys to show, for an engine that does not choose them itself yet (no `choice` in its answer). The rules are those of
// kante/engine/crates/server/src/choose.rs, which counts. Goes, with outsideOf(), pickLessOutside() and shelter.js, once the live engine has "choose".
import type { KanteAsk } from './engine.ts';
import { journeyOf, longWalks, rideLeg, ridesOf, runs, walkLeg, type Journey } from './engine-journey.ts';
import { AlertKind, type Journey as ApiJourney, type PlanRequestSchema, type PlanResponse } from './kante-api.ts';
import { loadShelter, outside, pickLessOutside } from './outside.ts';
import { makesRides, sameRides } from './shared-journey.ts';
export interface Offer { id: string; rides: string; dep: number; arr: number; transfers: number; cancelled: boolean; longWalk: boolean; outsideMs: number }
export interface Choice { offers: Offer[]; best?: string; wanted?: string }
export interface Choose { lessOutside?: boolean; asSent?: boolean; wanted?: { rides: string; core?: string }; shown?: Choice; afterSeq?: number }
export type ChosenAsk = Omit<KanteAsk<typeof PlanRequestSchema>, 'choose'> & { choose: Choose };
export type ChosenAnswer = Pick<PlanResponse, 'journeys' | 'walkOnly' | 'earlier' | 'later'> & { choice?: Choice };
interface Found { j: Journey; offer: Offer; rides: string }
const cancelled = (j: ApiJourney) => j.legs.some((l) => !!rideLeg(l)?.cancelled);
function find(api: ApiJourney, less: boolean): Found {
  const j = journeyOf(api), rides = ridesOf(j);
  return { j, rides, offer: { id: j.id, rides, dep: j.dep, arr: j.arr, transfers: j.transfers, cancelled: cancelled(j), longWalk: longWalks(j).size > 0, outsideMs: less ? Math.round(outside(j).cost * 1000) : 0 } };
}
const cheapest = (fs: Found[], arriveBy?: boolean) => {
  const cost = ({ offer: o }: Found) => (arriveBy ? -o.dep : o.arr) + o.transfers * 180;
  return fs.reduce<Found | null>((a, b) => (a && cost(a) <= cost(b) ? a : b), null);
};
const findWanted = (fs: Found[], want: { rides: string; core?: string }, arriveBy?: boolean) => cheapest(fs.filter((f) => sameRides(f.rides, want.rides)), arriveBy)
  || cheapest(fs.filter((f) => makesRides(f.rides, want.rides)), arriveBy) || (want.core ? cheapest(fs.filter((f) => makesRides(f.rides, want.core!)), arriveBy) : null);
const beats = (b: Offer, a: Offer, less: boolean) => !b.cancelled && !(b.longWalk && !a.longWalk) && b.dep >= a.dep && b.arr <= a.arr && b.transfers <= a.transfers
  && (b.dep > a.dep || b.arr < a.arr || b.transfers < a.transfers) && (!less || b.outsideMs <= a.outsideMs + 30000);
function listOf(all: Offer[], keep: (string | undefined)[], less: boolean) {
  const shown = all.filter((a) => a.cancelled || !all.some((b) => beats(b, a, less)));
  return [...shown, ...all.filter((o) => keep.includes(o.id) && !shown.includes(o))].sort((a, b) => a.dep - b.dep);
}
/** The second search for less time outside, and what is over each stop. */
export async function besides(ask: ChosenAsk, plan: (ask: ChosenAsk) => Promise<ChosenAnswer | null>): Promise<ApiJourney[]> {
  if (!ask.choose.lessOutside || ask.start?.case !== 'from' || ask.page) return [];
  const { maxWalkMin = 20, transferMarginS = 0 } = ask.options!, options = { ...ask.options, maxWalkMin: Math.min(maxWalkMin, 8), transferMarginS: transferMarginS + 120 };
  const [closer] = await Promise.all([ask.choose.asSent ? null : plan({ ...ask, options }).catch(() => null), Promise.race([loadShelter(), new Promise((r) => setTimeout(r, 4000))])]);
  return closer?.journeys ?? [];
}
export function chooseHere(ask: ChosenAsk, answer: ChosenAnswer, more: ApiJourney[]): ChosenAnswer {
  const { lessOutside: less = false, wanted: want, shown = { offers: [] }, afterSeq } = ask.choose, { arriveBy, time } = ask;
  const seen = new Set(answer.journeys.map(ridesOf));
  let all = [...answer.journeys, ...more.filter((j) => !seen.has(ridesOf(j)))].filter((j) => j.legs.length).map((j) => find(j, less));
  if (all.some((f) => runs(f.j))) all = all.filter((f) => f.offer.cancelled || runs(f.j));
  const only = answer.walkOnly?.legs.length === 1 && !ask.via?.length ? walkLeg(answer.walkOnly.legs[0]) : null;
  let walk = only ? answer.walkOnly : undefined;
  if (walk && only && arriveBy && time) {
    const at = { dep: time - walk.durationS, arr: time };
    walk = { ...walk, ...at, legs: [{ ...walk.legs[0], kind: { case: 'walk', value: { ...only, ...at } } }] };
  }
  const choice: Choice = { offers: [], best: shown.best, wanted: shown.wanted };
  if (ask.start?.case === 'onboard') {
    const { tripId, serviceDate } = ask.start.value;
    all = all.filter(({ j }) => ((f) => !!f && f.tripId === tripId && f.serviceDate === serviceDate && (f.to?.seq ?? -1) > (afterSeq ?? -1)
      && runs(j) && !j.alerts.some((a) => a.kind === AlertKind.CANCELLED))(rideLeg(j.legs[0])));
    all = [cheapest(all, arriveBy)].filter((f) => !!f);
    choice.best = all[0]?.offer.id;
  } else if (ask.page) {
    all = all.filter((f) => !shown.offers.some((o) => o.id === f.offer.id));
    const now = (id?: string) => ((rides) => all.find((f) => !!rides && f.rides === rides)?.offer.id ?? id)(shown.offers.find((o) => o.id === id)?.rides);
    Object.assign(choice, { best: now(shown.best), wanted: now(shown.wanted) });
    const found = want && !choice.wanted ? findWanted(all, want, arriveBy) : null;
    if (found) choice.best = choice.wanted = found.offer.id;
  } else {
    const going = all.filter((f) => !f.offer.cancelled), quickest = cheapest(going, arriveBy), noSlower = !!walk && !!quickest && (arriveBy ? walk.dep >= quickest.offer.dep : walk.arr <= quickest.offer.arr);
    const walks = !!walk && (!quickest || (noSlower && (walk.durationS <= (ask.options?.maxWalkMin ?? 20) * 60 || quickest.offer.longWalk)));
    const wanted = !want ? undefined : want.rides ? findWanted(all, want, arriveBy)?.offer.id : walk?.id;
    const first = quickest && less && !want ? pickLessOutside(going.filter((f) => runs(f.j)).map((f) => f.j), quickest.j, arriveBy).id : (quickest ?? cheapest(all, arriveBy))?.offer.id;
    Object.assign(choice, { best: wanted ?? (walks ? walk!.id : first), wanted });
  }
  const again = new Set(all.map((f) => f.rides));
  choice.offers = listOf([...(ask.page ? shown.offers.filter((o) => !o.rides || !again.has(o.rides)) : []), ...all.map((f) => f.offer)], [choice.best, choice.wanted], less);
  return { ...answer, journeys: choice.offers.flatMap((o) => all.find((f) => f.offer.id === o.id)?.j ?? []), walkOnly: walk, choice };
}
