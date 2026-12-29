// Train coach formations (Kante GetFormation + transport.opendata.ch fallback) and class occupancy forecasts.
import type { Code } from '@connectrpc/connect';
import { destinationKey } from './train-split.ts';
import { CODE } from './kante-api.ts';
import { swissParts } from './swiss-time.ts';
import type { StationRouteEndpoint } from './station-route.ts';
import type { Formation, FormationVehicle } from './gen/kante/v1/engine_pb.js';
export interface TrainEngine {
  base: string;
  formation(evu: string, date: string, train: string): Promise<Formation>;
  has?(feature: string): boolean;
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
  via?: Station3DTrain | null;
}
export interface Station3DTrain {
  id: string;
  publicTrip: boolean;
  mode: 'train' | 'tram' | 'bus' | 'other';
  role: 'board' | 'alight';
  board: RideEnd;
  alight: RideEnd;
  through: boolean;
  chain?: Station3DTrain[] | null;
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
  crowdVia?: 'transport.opendata.ch';
  missing?: 'nokey' | 'none' | 'failed' | 'operator' | 'unplaced' | 'pending';
  availableFrom?: string | null;
  retry?: boolean;
  crowdFailed?: boolean;
}
export interface TripFormationStop {
  station?: { id?: string | null } | null;
  coaches?: {
    position?: number;
    sector?: string | null;
    number?: string | number | null;
    type?: string;
    classes?: number[];
    offers?: string[];
    closed?: boolean;
  }[];
  destinations?: { id?: string | null; name?: string | null; fromPosition?: number; toPosition?: number }[];
}
export interface TripFormationAnswer {
  status?: string;
  availableFrom?: string | null;
  stops?: TripFormationStop[];
}
// Order matters: OeBB (Oensingen-Balsthal) and ÖBB (Austria, unsupported) must match before SBB ("Bundesbahnen").
const EVU: [RegExp, string][] = [
  [/Oensingen|\bOeBB\b/, 'OeBB'],
  [/[ÖO]BB\b|sterreichische Bundesbahnen/i, ''],
  [/\bSBB\b|Schweizerische Bundesbahnen|\bCFF\b|\bFFS\b/i, 'SBBP'],
  [/\bBLS\b/i, 'BLSP'],
  [/S[üu]dostbahn|\bSOB\b/i, 'SOB'],
  [/thurbo/i, 'THURBO'],
  [/Rh[äa]tische|\bRhB\b/i, 'RhB'],
  [/Zentralbahn|\bzb\b/i, 'ZB'],
  [/\bTPF\b|fribourgeois/i, 'TPF'],
  [/\bTRN\b|transN/i, 'TRN'],
  [/\bMBC\b|Morges-Bi[èe]re/i, 'MBC'],
  [/\bSZU\b|Sihltal/i, 'SZU'],
  [/\bVDBB\b|Dampfbahn Bern/i, 'VDBB'],
];
export const evuOf = (operator: string | null | undefined): string | null =>
  EVU.find(([re]) => re.test(operator || ''))?.[1] || null;
export const sectorList = (s: string | null | undefined): string[] =>
  ((t) =>
    !t || t === 'N/A'
      ? []
      : [
          ...new Set(
            t
              .split(',')
              .flatMap((part) =>
                ((m) =>
                  !m
                    ? [...part.replace(/[^A-Z]/g, '')]
                    : (([a, b]) => Array.from({ length: b - a + 1 }, (_, i) => String.fromCharCode(a + i)))(
                        [m[1].charCodeAt(0), m[2].charCodeAt(0)].sort((x, y) => x - y),
                      ))(/^([A-Z])[-–]([A-Z])$/.exec(part)),
              ),
          ),
        ].sort())(
    String(s || '')
      .toUpperCase()
      .replace(/\s+/g, ''),
  );
const LOCO = /^(Re|Ae|Ee|Am|Bm|Tm|Aem|Eem|Rem|Be|Ge|HGe|Gem)[\s_\d]/i;
const SHORT: Record<string, [TrainCoachKind, 1 | 2 | 12 | null]> = {
  1: ['coach', 1],
  2: ['coach', 2],
  12: ['coach', 12],
  FA: ['coach', 2],
  K: ['other', null],
  CC: ['sleeper', 2],
  WL: ['sleeper', null],
  WR: ['restaurant', null],
  W1: ['restaurant', 1],
  W2: ['restaurant', 2],
  LK: ['loco', null],
  D: ['luggage', null],
};
const TRIP_KIND: Record<string, TrainCoachKind> = {
  coach: 'coach',
  family: 'coach',
  restaurant: 'restaurant',
  couchette: 'sleeper',
  sleeper: 'sleeper',
  baggage: 'luggage',
  locomotive: 'loco',
};
const clsOf = (c1: boolean, c2: boolean): 1 | 2 | 12 | null => (c1 && c2 ? 12 : c1 ? 1 : c2 ? 2 : null);
const finishCoaches = (out: TrainCoach[], toUic?: string | number | null): TrainCoach[] | null =>
  !out.length
    ? null
    : (toUic != null &&
        !out.some((c) => c.reaches) &&
        out.forEach((c) => {
          c.reaches = null;
        }),
      out.sort((a, b) => a.pos - b.pos));
export function parseFormation(
  formation: Formation | null | undefined,
  uic: string | number,
  toUic?: string | number | null,
  arriving = false,
): TrainCoach[] | null {
  if (!formation) return null;
  const here = (s?: string) => !!s && s === String(uic),
    there = (s?: string) => toUic != null && !!s && s === String(toUic);
  const goals = formation.stops.find((f) => here(f.uic))?.goals || [],
    order = new Map(formation.stops.map((s, i) => [s.uic, i] as const));
  const within = (
    v: FormationVehicle,
    u: string,
    i = order.get(u),
    a = v.fromUic ? order.get(v.fromUic) : undefined,
    b = v.toUic ? order.get(v.toUic) : undefined,
  ) => i == null || ((a == null || a <= i) && (b == null || i <= b));
  const cands = formation.vehicles.flatMap((v) =>
    ((at) =>
      at && within(v, String(uic)) ? [{ v, sectors: at.sectors, ends: here(v.toUic), starts: here(v.fromUic) }] : [])(
      v.stops.find((s) => here(s.uic)),
    ),
  );
  const pKey = (v: FormationVehicle) => `${v.evn}|${v.fromUic}|${v.toUic}`,
    places = new Map<string, Set<number>>();
  for (const v of formation.vehicles)
    if (v.evn) (places.get(pKey(v)) ?? places.set(pKey(v), new Set()).get(pKey(v))!).add(v.position);
  const unitEvn = new Set([...places].filter(([, p]) => p.size > 1).map(([k]) => k.split('|')[0]));
  const evnOf = (v: FormationVehicle) =>
    !v.evn
      ? v.shortKind && v.number
        ? 'no:' + v.number
        : ''
      : !unitEvn.has(v.evn)
        ? v.evn
        : ((n) => `${v.evn}/${v.typeCode}${n > 0 ? '#' + n : ''}`)(
            formation.vehicles
              .filter((w) => pKey(w) === pKey(v) && w.typeCode === v.typeCode)
              .sort((a, b) => a.position - b.position)
              .indexOf(v),
          );
  const pref = arriving ? 'starts' : 'ends',
    prio = arriving ? 'ends' : 'starts',
    seen = new Set<string>();
  const leaving = (cands.some((c) => !c[pref]) ? cands.filter((c) => !c[pref]) : cands).sort(
    (a, b) => Number(b[prio]) - Number(a[prio]),
  );
  return finishCoaches(
    leaving.flatMap(({ v, sectors }) => {
      const pos = v.position,
        evn = evnOf(v),
        key = evn ? 'evn|' + evn : 'pos|' + pos;
      if (seen.has(key)) return [];
      seen.add(key);
      const seats = v.seatsFirst + v.seatsSecond,
        sh = v.shortKind ? SHORT[v.shortKind] || ['other', null] : null;
      const kind: TrainCoachKind = sh
        ? sh[0]
        : v.restaurantPlaces > 0 && v.restaurantPlaces >= seats
          ? 'restaurant'
          : v.beds > 0
            ? 'sleeper'
            : seats > 0
              ? 'coach'
              : LOCO.test(v.typeCode + ' ')
                ? 'loco'
                : /^D/.test(v.typeCode)
                  ? 'luggage'
                  : 'other';
      const c1 = sh ? sh[1] === 1 || sh[1] === 12 : v.seatsFirst > 0,
        c2 = sh ? sh[1] === 2 || sh[1] === 12 : v.seatsSecond > 0;
      const status = v.status || 'Normal',
        g = goals.length > 1 ? goals.find((x) => x.fromPosition <= pos && pos <= x.toPosition) : null;
      return [
        {
          pos,
          number: v.number || null,
          id: evn || 'pos:' + pos,
          sectors: sectorList(sectors),
          cls: clsOf(c1, c2),
          kind,
          len: v.lengthM > 8 && v.lengthM < 40 ? v.lengthM : kind === 'loco' ? 18.5 : 26.5,
          closed: v.closed || /^Geschlossen/.test(status),
          declassed: /Deklassiert/.test(status),
          wheelchair: v.wheelchair || v.wheelchairSpaces > 0,
          bike: v.bike || v.bikePlatform || v.bikeHooks > 0,
          stroller: v.stroller,
          family: v.family,
          business: v.business,
          lowFloor: v.lowFloor,
          goesTo: g?.destination || null,
          reaches: toUic == null ? null : v.stops.some((s) => there(s.uic)) && within(v, String(toUic)),
        },
      ];
    }),
    toUic,
  );
}
export function parseTripFormation(
  stops: TripFormationStop[] | null | undefined,
  uic: string | number,
  toUic?: string | number | null,
): TrainCoach[] | null {
  const at = (u: string | number) => stops?.find((s) => s.station && String(s.station.id) === String(u)),
    here = at(uic);
  if (!here?.coaches?.length) return null;
  const idOf = (c: NonNullable<TripFormationStop['coaches']>[number], u: string | number = uic) =>
    c.number != null && String(c.number) !== '' ? 'no:' + c.number : `pos:${c.position}@${u}`;
  const there = toUic != null ? at(toUic) : undefined,
    goals = here.destinations || [];
  const thereIds = there?.coaches
    ? new Set(there.coaches.filter((c) => c.type !== 'parked').map((c) => idOf(c, toUic!)))
    : null;
  return finishCoaches(
    here.coaches.map((c, idx): TrainCoach => {
      const pos = Number(c.position) || idx + 1,
        offers = new Set(c.offers || []),
        classes = new Set(c.classes || []);
      const kind = (classes.size || !/^(coach|family)$/.test(c.type || '') ? TRIP_KIND[c.type || ''] : null) || 'other';
      const goal =
          goals.length > 1 ? goals.find((g) => (g.fromPosition ?? 0) <= pos && pos <= (g.toPosition ?? 0)) : null,
        n = Number(c.number),
        id = idOf(c);
      return {
        pos,
        number: Number.isFinite(n) && n > 0 ? n : null,
        id,
        sectors: sectorList(c.sector),
        cls: clsOf(classes.has(1), classes.has(2)),
        kind,
        len: kind === 'loco' ? 18.5 : 26.5,
        closed: !!c.closed || c.type === 'parked',
        declassed: false,
        wheelchair: offers.has('wheelchair'),
        bike: offers.has('bicycle') || offers.has('bicycleReservation'),
        stroller: offers.has('stroller'),
        family: c.type === 'family' || offers.has('family'),
        business: offers.has('business'),
        lowFloor: offers.has('lowFloor'),
        goesTo: goal?.name || null,
        reaches:
          toUic != null && goal && String(goal.id) === String(toUic)
            ? true
            : !thereIds
              ? null
              : thereIds.has(idOf(c, toUic!))
                ? true
                : id.startsWith('pos:')
                  ? goals.length > 1
                    ? null
                    : true
                  : false,
      };
    }),
    toUic,
  );
}
const TIMEOUT_MS = 8000,
  TAPI = 'https://transport.opendata.ch/v1/';
async function getJson(url: string): Promise<{ status: number; json: unknown }> {
  const ctl = new AbortController(),
    t = setTimeout(() => ctl.abort(), TIMEOUT_MS);
  try {
    const r = await fetch(url, { signal: ctl.signal });
    return { status: r.status, json: await r.json().catch(() => null) };
  } finally {
    clearTimeout(t);
  }
}
type FormationGot = {
  formation: Formation | null;
  tripStops?: TripFormationStop[];
  missing?: TrainShown['missing'];
  availableFrom?: string | null;
};
type TripFormationGot = {
  stops?: TripFormationStop[];
  missing?: 'none' | 'unknown' | 'operator' | 'pending' | 'failed';
  availableFrom?: string | null;
};
const TRIP_STATUS: Record<string, TripFormationGot['missing']> = {
  unsupported: 'operator',
  unknown: 'unknown',
  none: 'none',
  available: 'none',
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
async function tripFormationOf(trip: string, date: string): Promise<TripFormationGot> {
  const r = await getJson(TAPI + 'formation?' + new URLSearchParams({ id: trip, date }));
  const a = r.status === 200 && r.json && typeof r.json === 'object' ? (r.json as TripFormationAnswer) : null;
  return !a
    ? { missing: r.status === 404 ? 'none' : 'failed' }
    : a.status === 'available' && a.stops?.length
      ? { stops: a.stops }
      : a.status === 'pending'
        ? { missing: 'pending', availableFrom: a.availableFrom || null }
        : { missing: TRIP_STATUS[a.status || ''] || 'failed' };
}
interface BoardEntry {
  name?: string;
  number?: string;
  category?: string;
  capacity1st?: number | string | null;
  capacity2nd?: number | string | null;
  stop?: {
    departure?: string;
    platform?: string | null;
    prognosis?: { capacity1st?: number | string | null; capacity2nd?: number | string | null };
  };
}
const crowdOf = (v: unknown): TrainCrowd | null =>
  Number(v) === 1 || Number(v) === 2 || Number(v) === 3 ? (Number(v) as TrainCrowd) : null;
async function crowdAt(t: Station3DTrain, engine: TrainEngine): Promise<TrainShown['crowd']> {
  const b = t.board,
    dep = t.dep;
  if (t.mode !== 'train' || dep == null || !b.uic) return null;
  if (t.occupancy && engine.has?.('occupancy')) return t.occupancy;
  const sameLine = t.role === 'board' || t.through,
    sp = swissParts((dep - 60) * 1000);
  const r = await getJson(
    TAPI +
      'stationboard?' +
      new URLSearchParams({ id: b.uic, datetime: `${sp.date} ${sp.time}`, limit: '40', 'transportations[]': 'train' }),
  );
  const board = r.json && typeof r.json === 'object' ? (r.json as { stationboard?: BoardEntry[] }).stationboard : null;
  if (r.status !== 200 || !Array.isArray(board)) throw new Error('no station board: HTTP ' + r.status);
  const num = Number(sameLine ? t.number : ''),
    refNum = b.ref.replace(/[^0-9].*$/, ''),
    plat = (j: BoardEntry) => String(j.stop?.platform || '').replace(/[^0-9].*$/, '');
  const near = (j: BoardEntry, s: number) =>
    !!j.stop?.departure && Math.abs(Date.parse(j.stop.departure) / 1000 - dep) < s;
  const hit =
    board.find((j) => Number.isFinite(num) && num > 0 && Number(j.name) === num && near(j, 180)) ||
    (!(num > 0) && sameLine
      ? board.find((j) => near(j, 60) && `${j.category}${j.number}` === t.line && plat(j) !== '' && plat(j) === refNum)
      : undefined);
  const pr = hit?.stop?.prognosis || {},
    first = hit ? crowdOf(pr.capacity1st ?? hit.capacity1st) : null,
    second = hit ? crowdOf(pr.capacity2nd ?? hit.capacity2nd) : null;
  return first || second ? { first, second } : null;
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
export const publishedFrom = (iso: string | null | undefined, depS: number | null | undefined): string | null =>
  ((at, latest) =>
    !Number.isFinite(at)
      ? null
      : at <= latest
        ? iso!
        : at - 6 * 3600e3 <= latest
          ? new Date(at - 6 * 3600e3).toISOString()
          : null)(iso ? Date.parse(iso) : NaN, depS == null ? Infinity : depS * 1000 - 3 * 3600e3 + 600e3);
const keepFor = (missing: string | undefined) => (missing === 'failed' ? 0 : missing === 'pending' ? 5e3 : 180e3);
const engineFormations = new Map<string, Promise<FormationGot>>(),
  tripFormations = new Map<string, Promise<TripFormationGot>>();
const cache = new Map<string, Promise<Omit<TrainShown, 'train'>>>(),
  crowds = new Map<string, Promise<{ c: TrainShown['crowd']; failed: boolean }>>();
export async function formationFor(
  t: Pick<Station3DTrain, 'publicTrip' | 'operator' | 'number' | 'date' | 'trip' | 'tripDate' | 'uic' | 'dep'>,
  engine: TrainEngine,
  fresh = false,
): Promise<FormationGot> {
  // Door-to-door coach planning can ask for a formation without going through loadTrain.
  if (!t.publicTrip) return { formation: null, missing: 'nokey' };
  const evu = evuOf(t.operator),
    num = String(Number(t.number) || t.number || ''),
    day = t.tripDate || t.date,
    ek = `${evu}|${day}|${num}`,
    tk = `${t.trip}|${day}`;
  if (!(evu && num) && !t.trip) return { formation: null, missing: 'operator' };
  if (fresh) engineFormations.delete(ek);
  if (fresh && t.trip) tripFormations.delete(tk);
  const got: FormationGot =
    evu && num
      ? await memo(
          engineFormations,
          ek,
          () => formationOf(engine, evu, day, num).catch((): FormationGot => ({ formation: null, missing: 'failed' })),
          (v) => keepFor(v.missing),
        )
      : { formation: null, missing: 'operator' };
  if ((got.formation && got.formation.vehicles.some((v) => v.stops.some((s) => s.uic === String(t.uic)))) || !t.trip)
    return got;
  const alt = await memo(
    tripFormations,
    tk,
    () => tripFormationOf(t.trip!, day).catch((): TripFormationGot => ({ missing: 'failed' })),
    (v) => keepFor(v.missing),
  );
  if (alt.stops) return { formation: null, tripStops: alt.stops };
  if (got.formation) return got;
  const m = alt.missing;
  if (m === 'pending')
    return { formation: null, missing: 'pending', availableFrom: publishedFrom(alt.availableFrom, t.dep) };
  return {
    formation: null,
    missing:
      m === 'none'
        ? 'none'
        : m === 'unknown'
          ? got.missing === 'failed'
            ? 'failed'
            : 'none'
          : m === 'failed'
            ? got.missing === 'none' || got.missing === 'failed' || got.missing === 'nokey'
              ? 'failed'
              : got.missing
            : got.missing === 'failed' || got.missing === 'none'
              ? got.missing
              : 'operator',
  };
}
export function coachesAt(
  f: FormationGot,
  t: Station3DTrain,
): Pick<TrainShown, 'coaches' | 'unplacedCoaches' | 'missing' | 'availableFrom'> {
  const toUic = t.role === 'board' ? t.toUic : null;
  const coaches = f.tripStops
    ? parseTripFormation(f.tripStops, t.uic, toUic)
    : parseFormation(f.formation, t.uic, toUic, t.role === 'alight');
  if (!coaches)
    return {
      coaches: null,
      missing: f.formation || f.tripStops ? 'none' : f.missing || 'none',
      availableFrom: f.availableFrom,
    };
  // A formation may end at the split. Reaching that station alone never identifies the right section.
  if (t.role === 'board' && t.section) {
    const goal = destinationKey(t.section);
    for (const c of coaches) c.reaches = c.reaches !== false && !!c.goesTo && destinationKey(c.goesTo) === goal;
  }
  return coaches.some((c) => c.sectors.length)
    ? { coaches }
    : { coaches: null, unplacedCoaches: coaches, missing: 'unplaced' };
}
// A sector can straddle two coupled units. Only direct riders to sectors exclusive to their section.
export function sectionSectors(coaches: TrainCoach[]) {
  if (coaches.some((c) => !c.sectors.length)) return [];
  const usable = (c: TrainCoach) => c.reaches && !c.closed && (c.kind === 'coach' || c.kind === 'sleeper');
  const other = new Set(coaches.filter((c) => !c.reaches).flatMap((c) => c.sectors));
  return [...new Set(coaches.filter(usable).flatMap((c) => c.sectors))].filter((s) => !other.has(s)).sort();
}
export function loadTrain(t: Station3DTrain, engine: TrainEngine, fresh = false): Promise<TrainShown> {
  // The occupancy fallback sends the boarding station and departure time, even without a train number.
  if (!t.publicTrip)
    return Promise.resolve({ train: t, coaches: null, sectors: sectorList(t.sectors), crowd: t.occupancy ?? null });
  const id = [
    t.id,
    t.role,
    t.operator,
    t.line,
    t.number,
    t.trip,
    t.tripDate,
    t.date,
    t.dep,
    t.uic,
    t.ref,
    t.sectors,
    t.toUic,
  ].join('|');
  const crowdId = [
    t.board.uic,
    t.dep,
    t.role === 'board' || t.through ? t.number : '',
    t.line,
    JSON.stringify(t.occupancy || null),
  ].join('|');
  if (fresh) cache.delete(id);
  return memo(
    cache,
    id,
    async () => {
      const [f, cw] = await Promise.all([
        t.mode === 'train'
          ? formationFor(t, engine, fresh)
          : Promise.resolve<FormationGot>({ formation: null, missing: 'operator' }),
        memo(
          crowds,
          crowdId,
          () =>
            crowdAt(t, engine).then(
              (c) => ({ c, failed: false }),
              () => ({ c: null, failed: true }),
            ),
          (v) => (v.failed ? 0 : 180e3),
        ),
      ]);
      const pl = coachesAt(f, t),
        fromC = pl.coaches ? [...new Set(pl.coaches.flatMap((c) => c.sectors))].sort() : [];
      const due = pl.missing === 'pending' && !(pl.availableFrom && Date.parse(pl.availableFrom) > Date.now() + 60e3);
      const retry = (!pl.coaches && !pl.unplacedCoaches && (pl.missing === 'failed' || due)) || cw.failed;
      const via =
        cw.c && !(t.occupancy && engine.has?.('occupancy')) ? { crowdVia: 'transport.opendata.ch' as const } : {};
      return {
        ...pl,
        sectors: fromC.length ? fromC : sectorList(t.sectors),
        crowd: cw.c,
        ...via,
        ...(retry ? { retry } : {}),
        ...(cw.failed ? { crowdFailed: true } : {}),
      };
    },
    (s) =>
      s.retry
        ? 0
        : s.missing === 'pending'
          ? Math.min(30e3, Math.max(5e3, s.availableFrom ? Date.parse(s.availableFrom) - Date.now() : 0))
          : 180e3,
  ).then((data) => ({ ...data, train: t }));
}
export function coachesFor(
  coaches: TrainCoach[],
  cls: 1 | 2,
  wheelchair: boolean,
): { picks: number[]; missing: TrainPickMissing | null } {
  let pool = coaches
    .map((c, i) => ({ c, i }))
    .filter(({ c }) => !c.closed && !/^(loco|luggage|other|restaurant)$/.test(c.kind) && c.sectors.length);
  if (pool.some(({ c }) => c.reaches === true)) pool = pool.filter(({ c }) => c.reaches === true);
  else if (coaches.some((c) => c.reaches === false) || new Set(coaches.map((c) => c.goesTo).filter(Boolean)).size > 1)
    return { picks: [], missing: 'portion' };
  if (!(pool = pool.filter(({ c }) => c.cls === 12 || c.cls === cls || (cls === 2 && c.declassed))).length)
    return { picks: [], missing: 'class' };
  if (wheelchair && !(pool = pool.filter(({ c }) => c.wheelchair)).length) return { picks: [], missing: 'wheelchair' };
  return { picks: pool.map(({ i }) => i), missing: null };
}
