// Train, tram and bus placement along station platforms and stops (model metres), plus whole-ride coach selection.
import { placeIn, prepare, StationRoute, type StationRoutePrefs, wishes } from './station-route.ts';
import {
  formationFor,
  type RideEnd,
  type Station3DTrain,
  type TrainCoach,
  type TrainEngine,
} from './train-formation.ts';
import { rulesNow } from './rules.ts';
import { ride, shared, type At, type Place, type Plan } from './station-wire.ts';
const RETRY_MS = 3e3;
export interface TrainSector {
  name: string;
  s0: number;
  s1: number;
  a: XY;
  b: XY;
  mid: XY;
}
export interface TrainCar {
  coach: TrainCoach | null;
  idx: number;
  s0: number;
  s1: number;
  a: XY;
  b: XY;
  noseA: boolean;
  noseB: boolean;
  doors?: Door[];
}
export interface TrainLayout {
  kind: 'train' | 'tram' | 'bus';
  ref: string;
  level: number;
  sectors: TrainSector[];
  cars: TrainCar[];
  side: XY;
  guessed: boolean;
  approx: boolean;
  narrow: boolean;
}
export interface StopPose {
  uic: string;
  ref: string;
  ll: LngLat | null;
  heading: number | null;
}
interface Door {
  s: number;
  xy: XY;
  inside: XY;
  sector: string | null;
}
/** A coach by its place in the train. */
export interface CoachEnd extends Omit<At, 'door'> {
  door: Door | null;
}
/** What the rules say of a train where you get on or off (ways/ride.rs). */
export interface CoachPlan extends Omit<Plan, 'board' | 'alight' | 'lay'> {
  board: CoachEnd | null;
  alight: CoachEnd | null;
  /** How the train was laid for the nearest door, where its coaches are not known. */
  lay: { sectors: string[]; around: XY | null; maxLen: number | null } | null;
}
export interface CoachPlanContext {
  engine: TrainEngine;
  loadModel(key: string): Promise<StationModel | null>;
  cls: 1 | 2;
  prefs: StationRoutePrefs | null;
}
const placed = <L extends TrainLayout>(layout: L, coaches?: TrainCoach[] | null): L => ({
  ...layout,
  cars: layout.cars.map((car) => ({ ...car, coach: coaches?.[car.idx] ?? null })),
});
/** Without coaches the train fills `sectors`, or `maxLen` of them nearest to `around`. `approx`: to draw only. */
export function layoutTrain(
  model: StationModel,
  ref: string,
  o: { coaches: TrainCoach[] | null; sectors: string[]; approx?: boolean; around?: XY | null; maxLen?: number },
): TrainLayout | null {
  const { layout } = StationRoute.vehicles(model, 'train', { ref, ...o });
  return layout ? placed(layout, o.coaches) : null;
}
export function layoutAtStop(model: StationModel, kind: 'tram' | 'bus', o: StopPose): TrainLayout | null {
  const { ref, heading } = o,
    at = o.ll && StationRoute.toLocal(model, o.ll);
  const { layout } = StationRoute.vehicles(model, 'vehicle', { kind, uic: String(o.uic), ref, at, heading });
  return layout ? placed(layout) : null;
}
export type UsualTrain = TrainLayout & { role: 'board' | 'alight' };
/** The usual trains at the rail ends of a way, but at the platforms of the trains `shown`. */
export const usualTrains = (
  model: StationModel,
  ends: { role: UsualTrain['role']; mode: string; ref: string; at: XY }[],
  shown: string[],
): UsualTrain[] => (StationRoute.vehicles(model, 'usual', { ends, shown }).layouts ?? []).map((t) => placed(t));
/** Whether both vehicles of a change stand at the same track or stop. */
export function sameBerth(alight: Station3DTrain, board: Station3DTrain): boolean {
  const rules = rulesNow(),
    berth = ({ mode }: Station3DTrain, { key, uic, ref }: RideEnd) => ({ mode, key, uic: String(uic), ref });
  return !!rules && shared(rules, { alight: berth(alight, alight.alight), board: berth(board, board.board) });
}
const prefsKey = ({ cls, prefs: p }: CoachPlanContext) =>
  `${cls}${p?.wheelchair ? 'w' : ''}${p?.stepFree ? 's' : ''}${p?.fewerStairs ? 'f' : ''}${p?.noEscalators ? 'e' : ''}`;
export function doorsOf(layout: TrainLayout, idx: number): Door[] {
  return layout.cars.find((c) => c.idx === idx)?.doors ?? [];
}
type RidePlans = Record<Station3DTrain['role'], CoachPlan | null>;
const plans = new Map<string, Promise<RidePlans | null>>();
/** The coach and the doors of a ride, chosen together with the trains before and after it (ways/ride.rs). */
export async function planCoach(t: Station3DTrain, ctx: CoachPlanContext): Promise<CoachPlan | null> {
  if (t.mode !== 'train') return null;
  const row = t.chain ?? [t],
    id = `${row.map((r) => r.id).join('>')}|${t.id}|${prefsKey(ctx)}`;
  let job = plans.get(id);
  if (!job) {
    const asked = ridePlans(t, row, ctx).catch((e) => (console.warn(e), { plans: null, failed: true }));
    plans.set(id, (job = asked.then((r) => r.plans)));
    void asked.then((r) => r.failed && setTimeout(() => plans.delete(id), RETRY_MS));
  }
  return (await job)?.[t.role] ?? null;
}
const flat = (p?: readonly number[] | null) => p && [p[0], p[1]];
function walkEnd(model: StationModel, walk: RideEnd['walk']): Place | null {
  const e = placeIn(model, walk);
  if (!e) return null;
  const { uic, ref, sector, at } = e.stop ?? {},
    stop = ref == null ? null : { uic: uic == null ? null : String(uic), ref: String(ref), sector, at: flat(at) };
  const { level, number, tolerance, outside } = e;
  return { ...{ level, number, tolerance, outside, stop }, entrance: walk?.entrance, uic: e.uic, xy: flat(e.xy) };
}
async function ridePlans(t: Station3DTrain, row: Station3DTrain[], ctx: CoachPlanContext) {
  const got = await Promise.all(row.map((r) => formationFor(r, ctx.engine)));
  const end = async ({ key, uic, ref, sectors, walk }: RideEnd, needed: boolean) => {
    const model = needed && key ? await ctx.loadModel(key) : null;
    return { station: model && prepare(model)?.id, uic, ref, sectors, walk: model && walkEnd(model, walk) };
  };
  const trains = await Promise.all(
    row.map(async ({ id, section, through, board, alight }, i) => {
      const { formation } = got[i];
      const ends = [end(board, !!formation || id === t.id), end(alight, !!formation && through)];
      const [on, off] = await Promise.all(ends);
      return { formation, section, through, board: on, alight: off };
    }),
  );
  const rules = rulesNow(),
    all = rules && (ride(rules, { cls: ctx.cls, prefs: wishes(ctx.prefs), trains }) as RidePlans[]);
  return { plans: all?.[row.findIndex((r) => r.id === t.id)] ?? null, failed: got.some((f) => f.missing === 'failed') };
}
