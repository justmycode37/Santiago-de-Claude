// Train coach formations (Kante GetFormation + transport.opendata.ch fallback) and class occupancy forecasts.
import type { Code } from '@connectrpc/connect';
import { CODE } from './grpc-web.ts';
import { swissParts } from './swiss-time.ts';
import type { StationRouteEndpoint } from './station-route.ts';
import type { Formation, FormationVehicle } from './gen/kante/v1/engine_pb.js';

export interface TrainEngine { base: string; formation(evu: string, date: string, train: string): Promise<Formation>; has?(feature: string): boolean }
export interface RideEnd {
  uic: string; ref: string; sectors: string; name: string; key: string | null;
  walk: StationRouteEndpoint | null; ll: LngLat | null; heading: number | null; via?: Station3DTrain | null;
}
export interface Station3DTrain {
  id: string; mode: 'train' | 'tram' | 'bus' | 'other'; role: 'board' | 'alight';
  board: RideEnd; alight: RideEnd; through: boolean; chain?: Station3DTrain[] | null;
  number: string; trip?: string; tripDate?: string; operator: string; category: string; line: string; headsign: string;
  date: string; dep: number | null; delayS?: number | null; uic: string; ref: string; sectors: string;
  toUic?: string; toName?: string; occupancy?: TrainShown['crowd'];
}
export const endOf = (t: Station3DTrain): RideEnd => (t.role === 'board' ? t.board : t.alight);
export type TrainCrowd = 1 | 2 | 3;
export type TrainCoachKind = 'coach' | 'loco' | 'restaurant' | 'sleeper' | 'luggage' | 'other';
export type TrainPickMissing = 'portion' | 'class' | 'wheelchair';
export interface TrainCoach {
  pos: number; number: number | null; sectors: string[]; cls: 1 | 2 | 12 | null; kind: TrainCoachKind; len: number;
  closed: boolean; declassed: boolean; wheelchair: boolean; bike: boolean; stroller: boolean; family: boolean; business: boolean; lowFloor: boolean;
  id: string; goesTo: string | null; reaches: boolean | null;
}
export interface TrainShown {
  train: Station3DTrain; coaches: TrainCoach[] | null; unplacedCoaches?: TrainCoach[]; sectors: string[];
  crowd: { first: TrainCrowd | null; second: TrainCrowd | null } | null; crowdVia?: 'transport.opendata.ch';
  missing?: 'nokey' | 'none' | 'failed' | 'operator' | 'unplaced' | 'pending'; availableFrom?: string | null; retry?: boolean; crowdFailed?: boolean;
}
export interface TripFormationStop {
  station?: { id?: string | null } | null;
  coaches?: { position?: number; sector?: string | null; number?: string | number | null; type?: string; classes?: number[]; offers?: string[]; closed?: boolean }[];
  destinations?: { id?: string | null; name?: string | null; fromPosition?: number; toPosition?: number }[];
}
export interface TripFormationAnswer { status?: string; availableFrom?: string | null; stops?: TripFormationStop[] }

// Order matters: OeBB (Oensingen-Balsthal) and ÖBB (Austria, unsupported) must match before SBB ("Bundesbahnen").
const EVU: [RegExp, string][] = [
  [/Oensingen|\bOeBB\b/, 'OeBB'], [/[ÖO]BB\b|sterreichische Bundesbahnen/i, ''], [/\bSBB\b|Schweizerische Bundesbahnen|\bCFF\b|\bFFS\b/i, 'SBBP'],
  [/\bBLS\b/i, 'BLSP'], [/S[üu]dostbahn|\bSOB\b/i, 'SOB'], [/thurbo/i, 'THURBO'], [/Rh[äa]tische|\bRhB\b/i, 'RhB'], [/Zentralbahn|\bzb\b/i, 'ZB'],
  [/\bTPF\b|fribourgeois/i, 'TPF'], [/\bTRN\b|transN/i, 'TRN'], [/\bMBC\b|Morges-Bi[èe]re/i, 'MBC'], [/\bSZU\b|Sihltal/i, 'SZU'], [/\bVDBB\b|Dampfbahn Bern/i, 'VDBB'],
];
export const evuOf = (operator: string | null | undefined): string | null => EVU.find(([re]) => re.test(operator || ''))?.[1] || null;
export function sectorList(s: string | null | undefined): string[] {
  const t = String(s || '').toUpperCase().replace(/\s+/g, '');
  if (!t || t === 'N/A') return [];
  const out = t.split(',').flatMap((part) => {
    const m = /^([A-Z])[-–]([A-Z])$/.exec(part);
    if (!m) return [...part.replace(/[^A-Z]/g, '')];
    const [a, b] = [m[1].charCodeAt(0), m[2].charCodeAt(0)].sort((x, y) => x - y);
    return Array.from({ length: b - a + 1 }, (_, i) => String.fromCharCode(a + i));
  });
  return [...new Set(out)].sort();
}

const LOCO = /^(Re|Ae|Ee|Am|Bm|Tm|Aem|Eem|Rem|Be|Ge|HGe|Gem)[\s_\d]/i;
const SHORT: Record<string, [TrainCoachKind, 1 | 2 | 12 | null]> = {
  1: ['coach', 1], 2: ['coach', 2], 12: ['coach', 12], FA: ['coach', 2], K: ['other', null], CC: ['sleeper', 2], WL: ['sleeper', null],
  WR: ['restaurant', null], W1: ['restaurant', 1], W2: ['restaurant', 2], LK: ['loco', null], D: ['luggage', null],
};
const TRIP_KIND: Record<string, TrainCoachKind> = {
  coach: 'coach', family: 'coach', restaurant: 'restaurant', couchette: 'sleeper', sleeper: 'sleeper', baggage: 'luggage', locomotive: 'loco',
};
const clsOf = (c1: boolean, c2: boolean): 1 | 2 | 12 | null => (c1 && c2 ? 12 : c1 ? 1 : c2 ? 2 : null);
function kindOf(v: FormationVehicle): TrainCoachKind {
  if (v.shortKind) return (SHORT[v.shortKind] || ['other'])[0];
  const seats = v.seatsFirst + v.seatsSecond;
  if (v.restaurantPlaces > 0 && v.restaurantPlaces >= seats) return 'restaurant';
  return v.beds > 0 ? 'sleeper' : seats > 0 ? 'coach' : LOCO.test(v.typeCode + ' ') ? 'loco' : /^D/.test(v.typeCode) ? 'luggage' : 'other';
}
function finishCoaches(out: TrainCoach[], toUic?: string | number | null): TrainCoach[] | null {
  if (!out.length) return null;
  if (toUic != null && !out.some((c) => c.reaches)) out.forEach((c) => { c.reaches = null; });
  return out.sort((a, b) => a.pos - b.pos);
}

export function parseFormation(formation: Formation | null | undefined, uic: string | number, toUic?: string | number | null, arriving = false): TrainCoach[] | null {
  if (!formation) return null;
  const here = (s: string | undefined) => !!s && s === String(uic), there = (s: string | undefined) => toUic != null && !!s && s === String(toUic);
  const goals = formation.stops.find((f) => here(f.uic))?.goals || [], order = new Map(formation.stops.map((s, i) => [s.uic, i] as const));
  const within = (v: FormationVehicle, u: string) => {
    const i = order.get(u), a = v.fromUic ? order.get(v.fromUic) : undefined, b = v.toUic ? order.get(v.toUic) : undefined;
    return i == null || ((a == null || a <= i) && (b == null || i <= b));
  };
  const cands = formation.vehicles.flatMap((v) => {
    const at = v.stops.find((s) => here(s.uic));
    return at && within(v, String(uic)) ? [{ v, sectors: at.sectors, ends: here(v.toUic), starts: here(v.fromUic) }] : [];
  });
  // Distinguish multi-part units sharing one EVN by typeCode and position within the same journey part.
  const places = new Map<string, Set<number>>();
  for (const v of formation.vehicles) if (v.evn) places.set(`${v.evn}|${v.fromUic}|${v.toUic}`, (places.get(`${v.evn}|${v.fromUic}|${v.toUic}`) || new Set()).add(v.position));
  const unitEvn = new Set([...places].filter(([, p]) => p.size > 1).map(([k]) => k.split('|')[0]));
  const evnOf = (v: FormationVehicle) => {
    if (!v.evn) return v.shortKind && v.number ? 'no:' + v.number : '';
    if (!unitEvn.has(v.evn)) return v.evn;
    const n = formation.vehicles
      .filter((w) => w.evn === v.evn && w.typeCode === v.typeCode && w.fromUic === v.fromUic && w.toUic === v.toUic)
      .sort((a, b) => a.position - b.position).indexOf(v);
    return `${v.evn}/${v.typeCode}${n > 0 ? '#' + n : ''}`;
  };
  const pref = arriving ? 'starts' : 'ends', prio = arriving ? 'ends' : 'starts';
  const leaving = (cands.some((c) => !c[pref]) ? cands.filter((c) => !c[pref]) : cands).sort((a, b) => Number(b[prio]) - Number(a[prio]));
  const seen = new Set<string>(), out: TrainCoach[] = [];
  for (const { v, sectors } of leaving) {
    const pos = v.position, evn = evnOf(v), key = evn ? 'evn|' + evn : 'pos|' + pos;
    if (seen.has(key)) continue;
    seen.add(key);
    const kind = kindOf(v), short = v.shortKind ? (SHORT[v.shortKind] || ['other', null])[1] : undefined;
    const c1 = short !== undefined ? short === 1 || short === 12 : v.seatsFirst > 0, c2 = short !== undefined ? short === 2 || short === 12 : v.seatsSecond > 0;
    const status = v.status || 'Normal', g = goals.length > 1 ? goals.find((x) => x.fromPosition <= pos && pos <= x.toPosition) : null;
    out.push({
      pos, number: v.number || null, id: evn || 'pos:' + pos, sectors: sectorList(sectors), cls: clsOf(c1, c2), kind,
      len: v.lengthM > 8 && v.lengthM < 40 ? v.lengthM : kind === 'loco' ? 18.5 : 26.5,
      closed: v.closed || /^Geschlossen/.test(status), declassed: /Deklassiert/.test(status),
      wheelchair: v.wheelchair || v.wheelchairSpaces > 0, bike: v.bike || v.bikePlatform || v.bikeHooks > 0,
      stroller: v.stroller, family: v.family, business: v.business, lowFloor: v.lowFloor,
      goesTo: g?.destination || null, reaches: toUic == null ? null : v.stops.some((s) => there(s.uic)) && within(v, String(toUic)),
    });
  }
  return finishCoaches(out, toUic);
}

export function parseTripFormation(stops: TripFormationStop[] | null | undefined, uic: string | number, toUic?: string | number | null): TrainCoach[] | null {
  if (!stops) return null;
  const at = (u: string | number) => stops.find((s) => s.station && String(s.station.id) === String(u)), here = at(uic);
  if (!here?.coaches?.length) return null;
  const idOf = (c: NonNullable<TripFormationStop['coaches']>[number], u: string | number = uic) =>
    (c.number != null && String(c.number) !== '' ? 'no:' + c.number : `pos:${c.position}@${u}`);
  const there = toUic != null ? at(toUic) : undefined, goals = here.destinations || [];
  const thereIds = there?.coaches ? new Set(there.coaches.filter((c) => c.type !== 'parked').map((c) => idOf(c, toUic!))) : null;
  return finishCoaches(here.coaches.map((c, idx): TrainCoach => {
    const pos = Number(c.position) || idx + 1, offers = new Set(c.offers || []), classes = new Set(c.classes || []);
    const kind = (classes.size || !/^(coach|family)$/.test(c.type || '') ? TRIP_KIND[c.type || ''] : null) || 'other';
    const goal = goals.length > 1 ? goals.find((g) => (g.fromPosition ?? 0) <= pos && pos <= (g.toPosition ?? 0)) : null;
    const n = Number(c.number), id = idOf(c);
    return {
      pos, number: Number.isFinite(n) && n > 0 ? n : null, id, sectors: sectorList(c.sector), cls: clsOf(classes.has(1), classes.has(2)),
      kind, len: kind === 'loco' ? 18.5 : 26.5, closed: !!c.closed || c.type === 'parked', declassed: false,
      wheelchair: offers.has('wheelchair'), bike: offers.has('bicycle') || offers.has('bicycleReservation'),
      stroller: offers.has('stroller'), family: c.type === 'family' || offers.has('family'), business: offers.has('business'),
      lowFloor: offers.has('lowFloor'), goesTo: goal?.name || null,
      reaches: toUic != null && goal && String(goal.id) === String(toUic) ? true
        : !thereIds ? null : thereIds.has(idOf(c, toUic!)) ? true : id.startsWith('pos:') ? (goals.length > 1 ? null : true) : false,
    };
  }), toUic);
}

const TIMEOUT_MS = 8000, TAPI = 'https://transport.opendata.ch/v1/';
async function getJson(url: string): Promise<{ status: number; json: unknown }> {
  const ctl = new AbortController(), t = setTimeout(() => ctl.abort(), TIMEOUT_MS);
  try {
    const r = await fetch(url, { signal: ctl.signal });
    return { status: r.status, json: await r.json().catch(() => null) };
  } finally { clearTimeout(t); }
}
type FormationGot = { formation: Formation | null; tripStops?: TripFormationStop[]; missing?: TrainShown['missing']; availableFrom?: string | null };
type TripFormationGot = { stops?: TripFormationStop[]; missing?: 'none' | 'unknown' | 'operator' | 'pending' | 'failed'; availableFrom?: string | null };
async function formationOf(engine: TrainEngine, evu: string, date: string, number: string): Promise<FormationGot> {
  if (!engine.base) return { formation: null, missing: 'nokey' };
  try { return { formation: await engine.formation(evu, date, number) }; }
  catch (e) {
    const code = (e as { code?: Code }).code;
    return { formation: null, missing: code === CODE.FailedPrecondition || code === CODE.Unimplemented ? 'nokey' : code === CODE.NotFound ? 'none' : 'failed' };
  }
}
async function tripFormationOf(trip: string, date: string): Promise<TripFormationGot> {
  const r = await getJson(TAPI + 'formation?' + new URLSearchParams({ id: trip, date }));
  const a = r.status === 200 && r.json && typeof r.json === 'object' ? r.json as TripFormationAnswer : null;
  if (!a) return { missing: r.status === 404 ? 'none' : 'failed' };
  if (a.status === 'available' && a.stops?.length) return { stops: a.stops };
  if (a.status === 'pending') return { missing: 'pending', availableFrom: a.availableFrom || null };
  return { missing: ({ unsupported: 'operator', unknown: 'unknown', none: 'none', available: 'none' } as Record<string, TripFormationGot['missing']>)[a.status || ''] || 'failed' };
}
interface BoardEntry {
  name?: string; number?: string; category?: string;
  stop?: { departure?: string; platform?: string | null; prognosis?: { capacity1st?: number | string | null; capacity2nd?: number | string | null } };
  capacity1st?: number | string | null; capacity2nd?: number | string | null;
}
const crowdOf = (v: unknown): TrainCrowd | null => (Number(v) === 1 || Number(v) === 2 || Number(v) === 3 ? Number(v) as TrainCrowd : null);
async function crowdAt(t: Station3DTrain, engine: TrainEngine): Promise<TrainShown['crowd']> {
  const b = t.board, dep = t.dep;
  if (t.mode !== 'train' || dep == null || !b.uic) return null;
  if (t.occupancy && engine.has?.('occupancy')) return t.occupancy;
  const sameLine = t.role === 'board' || t.through, sp = swissParts((dep - 60) * 1000);
  const q = new URLSearchParams({ id: b.uic, datetime: `${sp.date} ${sp.time}`, limit: '40', 'transportations[]': 'train' });
  const r = await getJson(TAPI + 'stationboard?' + q);
  const board = r.json && typeof r.json === 'object' ? (r.json as { stationboard?: BoardEntry[] }).stationboard : null;
  if (r.status !== 200 || !Array.isArray(board)) throw new Error('no station board: HTTP ' + r.status);
  const num = Number(sameLine ? t.number : ''), refNum = b.ref.replace(/[^0-9].*$/, '');
  const plat = (j: BoardEntry) => String(j.stop?.platform || '').replace(/[^0-9].*$/, '');
  const near = (j: BoardEntry, s: number) => !!j.stop?.departure && Math.abs(Date.parse(j.stop.departure) / 1000 - dep) < s;
  const hit = board.find((j) => Number.isFinite(num) && num > 0 && Number(j.name) === num && near(j, 180))
    || (!(num > 0) && sameLine ? board.find((j) => near(j, 60) && `${j.category}${j.number}` === t.line && plat(j) !== '' && plat(j) === refNum) : undefined);
  if (!hit) return null;
  const pr = hit.stop?.prognosis || {}, first = crowdOf(pr.capacity1st ?? hit.capacity1st), second = crowdOf(pr.capacity2nd ?? hit.capacity2nd);
  return first || second ? { first, second } : null;
}

function memo<T>(map: Map<string, Promise<T>>, id: string, make: () => Promise<T>, keepMs: (v: T) => number): Promise<T> {
  let p = map.get(id);
  if (p) return p;
  map.set(id, p = make());
  void p.then((v) => {
    const ms = keepMs(v), del = () => { if (map.get(id) === p) map.delete(id); };
    if (ms <= 0) del();
    else setTimeout(del, ms);
  });
  return p;
}
// Work around service sending departure + 3h instead of departure - 3h for availableFrom.
export function publishedFrom(iso: string | null | undefined, depS: number | null | undefined): string | null {
  const at = iso ? Date.parse(iso) : NaN;
  if (!Number.isFinite(at)) return null;
  const latest = depS == null ? Infinity : depS * 1000 - 3 * 3600e3 + 600e3;
  return at <= latest ? iso! : at - 6 * 3600e3 <= latest ? new Date(at - 6 * 3600e3).toISOString() : null;
}

const keepFor = (missing: string | undefined) => (missing === 'failed' ? 0 : missing === 'pending' ? 5e3 : 180e3);
const engineFormations = new Map<string, Promise<FormationGot>>(), tripFormations = new Map<string, Promise<TripFormationGot>>();
const cache = new Map<string, Promise<Omit<TrainShown, 'train'>>>(), crowds = new Map<string, Promise<{ c: TrainShown['crowd']; failed: boolean }>>();

export async function formationFor(
  t: Pick<Station3DTrain, 'operator' | 'number' | 'date' | 'trip' | 'tripDate' | 'uic' | 'dep'>,
  engine: TrainEngine, fresh = false,
): Promise<FormationGot> {
  const evu = evuOf(t.operator), num = String(Number(t.number) || t.number || ''), day = t.tripDate || t.date;
  if (!(evu && num) && !t.trip) return { formation: null, missing: 'operator' };
  const ek = `${evu}|${day}|${num}`, tk = `${t.trip}|${day}`;
  if (fresh) {
    engineFormations.delete(ek);
    if (t.trip) tripFormations.delete(tk);
  }
  const got: FormationGot = evu && num
    ? await memo(engineFormations, ek, () => formationOf(engine, evu, day, num).catch((): FormationGot => ({ formation: null, missing: 'failed' })), (v) => keepFor(v.missing))
    : { formation: null, missing: 'operator' };
  if ((got.formation && got.formation.vehicles.some((v) => v.stops.some((s) => s.uic === String(t.uic)))) || !t.trip) return got;
  const alt = await memo(tripFormations, tk, () => tripFormationOf(t.trip!, day).catch((): TripFormationGot => ({ missing: 'failed' })), (v) => keepFor(v.missing));
  if (alt.stops) return { formation: null, tripStops: alt.stops };
  if (got.formation) return got;
  const m = alt.missing;
  if (m === 'pending') return { formation: null, missing: 'pending', availableFrom: publishedFrom(alt.availableFrom, t.dep) };
  const missing: TrainShown['missing'] = m === 'none' ? 'none' : m === 'unknown' ? (got.missing === 'failed' ? 'failed' : 'none')
    : m === 'failed' ? (got.missing === 'none' || got.missing === 'failed' || got.missing === 'nokey' ? 'failed' : got.missing)
    : got.missing === 'failed' || got.missing === 'none' ? got.missing : 'operator';
  return { formation: null, missing };
}
export function coachesAt(f: FormationGot, t: Station3DTrain): Pick<TrainShown, 'coaches' | 'unplacedCoaches' | 'missing' | 'availableFrom'> {
  const toUic = t.role === 'board' ? t.toUic : null;
  const coaches = f.tripStops ? parseTripFormation(f.tripStops, t.uic, toUic) : parseFormation(f.formation, t.uic, toUic, t.role === 'alight');
  if (coaches && !coaches.some((c) => c.sectors.length)) return { coaches: null, unplacedCoaches: coaches, missing: 'unplaced' };
  return coaches ? { coaches } : { coaches: null, missing: f.formation || f.tripStops ? 'none' : f.missing || 'none', availableFrom: f.availableFrom };
}
export function loadTrain(t: Station3DTrain, engine: TrainEngine, fresh = false): Promise<TrainShown> {
  const id = [t.id, t.role, t.operator, t.line, t.number, t.trip, t.tripDate, t.date, t.dep, t.uic, t.ref, t.sectors, t.toUic].join('|');
  if (fresh) cache.delete(id);
  const crowdId = [t.board.uic, t.dep, t.role === 'board' || t.through ? t.number : '', t.line, JSON.stringify(t.occupancy || null)].join('|');
  return memo(cache, id, async () => {
    const [f, cw] = await Promise.all([
      t.mode === 'train' ? formationFor(t, engine, fresh) : Promise.resolve<FormationGot>({ formation: null, missing: 'operator' }),
      memo(crowds, crowdId, () => crowdAt(t, engine).then((c) => ({ c, failed: false }), () => ({ c: null, failed: true })), (v) => (v.failed ? 0 : 180e3)),
    ]);
    const pl = coachesAt(f, t), fromC = pl.coaches ? [...new Set(pl.coaches.flatMap((c) => c.sectors))].sort() : [];
    const due = pl.missing === 'pending' && !(pl.availableFrom && Date.parse(pl.availableFrom) > Date.now() + 60e3);
    const retry = (!pl.coaches && !pl.unplacedCoaches && (pl.missing === 'failed' || due)) || cw.failed;
    const via = cw.c && !(t.occupancy && engine.has?.('occupancy')) ? { crowdVia: 'transport.opendata.ch' as const } : {};
    return { ...pl, sectors: fromC.length ? fromC : sectorList(t.sectors), crowd: cw.c, ...via, ...(retry ? { retry } : {}), ...(cw.failed ? { crowdFailed: true } : {}) };
  }, (s) => (s.retry ? 0 : s.missing === 'pending' ? Math.min(30e3, Math.max(5e3, s.availableFrom ? Date.parse(s.availableFrom) - Date.now() : 0)) : 180e3))
    .then((data) => ({ ...data, train: t }));
}
export function coachesFor(coaches: TrainCoach[], cls: 1 | 2, wheelchair: boolean): { picks: number[]; missing: TrainPickMissing | null } {
  let pool = coaches.map((c, i) => ({ c, i })).filter(({ c }) => !c.closed && !/^(loco|luggage|other|restaurant)$/.test(c.kind) && c.sectors.length);
  if (pool.some(({ c }) => c.reaches === true)) pool = pool.filter(({ c }) => c.reaches === true);
  else if (new Set(coaches.map((c) => c.goesTo).filter(Boolean)).size > 1) return { picks: [], missing: 'portion' };
  pool = pool.filter(({ c }) => c.cls === 12 || c.cls === cls || (cls === 2 && c.declassed));
  if (!pool.length) return { picks: [], missing: 'class' };
  if (wheelchair && !(pool = pool.filter(({ c }) => c.wheelchair)).length) return { picks: [], missing: 'wheelchair' };
  return { picks: pool.map(({ i }) => i), missing: null };
}
