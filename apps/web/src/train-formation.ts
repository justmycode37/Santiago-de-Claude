// A public train can request its formation. Occupancy is always the local forecast.
import type { Code } from '@connectrpc/connect';
import { loadRules, rulesNow } from './rules.ts';
import { CODE } from './kante-api.ts';
import type { StationRouteEndpoint } from './station-route.ts';
import type { Formation } from './gen/kante/v1/engine_pb.js';
export interface TrainEngine {
  base: string;
  formation(evu: string, date: string, train: string): Promise<Formation>;
}
export interface RideEnd {
  uic: string;
  ref: string;
  sectors: string;
  name: string;
  key: string | null;
  walk: StationRouteEndpoint | null;
  ll: LngLat | null;
  heading: number | null;
}
export interface Station3DTrain {
  id: string;
  publicTrip: boolean;
  mode: 'train' | 'tram' | 'bus' | 'other';
  role: 'board' | 'alight';
  board: RideEnd;
  alight: RideEnd;
  through: boolean;
  /** The trains one changes between without anything else on the way, this one too. */
  chain?: Station3DTrain[];
  number: string;
  trip?: string;
  tripDate?: string;
  operator: string;
  category: string;
  line: string;
  headsign: string;
  section?: string;
  date: string;
  dep: number | null;
  delayS?: number | null;
  uic: string;
  ref: string;
  sectors: string;
  toUic?: string;
  toName?: string;
  occupancy?: TrainShown['crowd'];
}
export const endOf = (t: Station3DTrain): RideEnd => (t.role === 'board' ? t.board : t.alight);
export type TrainCrowd = 1 | 2 | 3;
export type TrainCoachKind = 'coach' | 'loco' | 'restaurant' | 'sleeper' | 'luggage' | 'other';
export type TrainPickMissing = 'portion' | 'class' | 'wheelchair';
export interface TrainCoach {
  pos: number;
  number: number | null;
  sectors: string[];
  cls: 1 | 2 | 12 | null;
  kind: TrainCoachKind;
  len: number;
  closed: boolean;
  declassed: boolean;
  wheelchair: boolean;
  bike: boolean;
  stroller: boolean;
  family: boolean;
  business: boolean;
  lowFloor: boolean;
  id: string;
  goesTo: string | null;
  reaches: boolean | null;
}
export interface TrainShown {
  train: Station3DTrain;
  coaches: TrainCoach[] | null;
  unplacedCoaches?: TrainCoach[];
  sectors: string[];
  crowd: { first: TrainCrowd | null; second: TrainCrowd | null } | null;
  missing?: 'nokey' | 'none' | 'failed' | 'operator' | 'unplaced';
  retry?: boolean;
}
export const evuOf = (operator: string | null | undefined) =>
  rulesNow()?.<string | null>('formation', { evu: operator ?? '' }) ?? null;
export const sectorList = (s: string | null | undefined) =>
  rulesNow()?.<string[]>('formation', { sectors: s ?? '' }) ?? [];

type AtStop = { coaches: TrainCoach[]; sectors: string[] };
function formationAt(
  formation: Formation | null | undefined,
  uic: string | number,
  toUic?: string | number | null,
  arriving = false,
  section?: string,
) {
  if (!formation) return null;
  return rulesNow()?.<AtStop | null>('formation', {
    at: { formation, uic: String(uic), toUic: toUic == null ? null : String(toUic), arriving, section },
  });
}

export function parseFormation(
  formation: Formation | null | undefined,
  uic: string | number,
  toUic?: string | number | null,
  arriving = false,
): TrainCoach[] | null {
  return formationAt(formation, uic, toUic, arriving)?.coaches ?? null;
}
type FormationGot = {
  formation: Formation | null;
  missing?: TrainShown['missing'];
};
async function formationOf(engine: TrainEngine, evu: string, date: string, number: string): Promise<FormationGot> {
  if (!engine.base) return { formation: null, missing: 'nokey' };
  return engine.formation(evu, date, number).then(
    (formation): FormationGot => ({ formation }),
    (e: { code?: Code }): FormationGot => ({
      formation: null,
      missing:
        e.code === CODE.FailedPrecondition || e.code === CODE.Unimplemented
          ? 'nokey'
          : e.code === CODE.NotFound
            ? 'none'
            : 'failed',
    }),
  );
}
function memo<T>(
  map: Map<string, Promise<T>>,
  id: string,
  make: () => Promise<T>,
  keepMs: (v: T) => number,
): Promise<T> {
  let p = map.get(id);
  if (p) return p;
  map.set(id, (p = make()));
  void p.then((v) =>
    ((ms, del) => (ms <= 0 ? del() : setTimeout(del, ms)))(keepMs(v), () => {
      if (map.get(id) === p) map.delete(id);
    }),
  );
  return p;
}
const engineFormations = new Map<string, Promise<FormationGot>>();
export async function formationFor(
  t: Pick<Station3DTrain, 'publicTrip' | 'operator' | 'number' | 'date' | 'trip' | 'tripDate' | 'uic' | 'dep'>,
  engine: TrainEngine,
  fresh = false,
): Promise<FormationGot> {
  // Door-to-door coach planning can ask for a formation without going through loadTrain.
  if (!t.publicTrip) return { formation: null, missing: 'nokey' };
  if (!rulesNow() && !(await loadRules().catch(() => null))) return { formation: null, missing: 'failed' };
  const evu = evuOf(t.operator),
    num = String(Number(t.number) || t.number || ''),
    day = t.tripDate || t.date,
    key = `${evu}|${day}|${num}`;
  if (!(evu && num)) return { formation: null, missing: 'operator' };
  if (fresh) engineFormations.delete(key);
  return memo(
    engineFormations,
    key,
    () => formationOf(engine, evu, day, num).catch((): FormationGot => ({ formation: null, missing: 'failed' })),
    (v) => (v.missing === 'failed' ? 0 : 180e3),
  );
}
export function coachesAt(
  f: FormationGot,
  t: Station3DTrain,
): Pick<TrainShown, 'coaches' | 'unplacedCoaches' | 'missing'> & { sectors?: string[] } {
  const boarding = t.role === 'board';
  const at = formationAt(f.formation, t.uic, boarding ? t.toUic : null, !boarding, boarding ? t.section : undefined);
  if (!at)
    return {
      coaches: null,
      missing: f.formation ? 'none' : f.missing || 'none',
    };
  return at.sectors.length ? at : { coaches: null, unplacedCoaches: at.coaches, missing: 'unplaced' };
}

export function sectionSectors(coaches: TrainCoach[]) {
  return rulesNow()?.<string[]>('formation', { section: coaches }) ?? [];
}
export async function loadTrain(t: Station3DTrain, engine: TrainEngine, fresh = false): Promise<TrainShown> {
  const crowd = t.occupancy ?? null;
  if (!t.publicTrip || t.mode !== 'train') return { train: t, coaches: null, sectors: sectorList(t.sectors), crowd };
  const details = coachesAt(await formationFor(t, engine, fresh), t);
  return {
    train: t,
    ...details,
    sectors: details.sectors ?? sectorList(t.sectors),
    crowd,
    ...(details.missing === 'failed' ? { retry: true } : {}),
  };
}
export function coachesFor(
  coaches: TrainCoach[],
  cls: 1 | 2,
  wheelchair: boolean,
): { picks: number[]; missing: TrainPickMissing | null } {
  const fit = rulesNow()?.<{ picks: number[]; missing: TrainPickMissing | null }>('formation', {
    picks: { coaches, cls, wheelchair },
  });
  return fit ? { picks: fit.picks, missing: fit.missing } : { picks: [], missing: null };
}
