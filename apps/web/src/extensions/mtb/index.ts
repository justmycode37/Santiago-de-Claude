import { mk } from '../../dom.ts';
import { nowMs } from '../../now.ts';
import { swissDate } from '../../swiss-time.ts';
import { lineLabel } from '../../app/journey-steps.ts';
import { lineOf, type Journey } from '../../engine-journey.ts';
import { Bikes } from '../../kante-api.ts';
import { isStreet } from '../../app/map13-sport.ts';
import type { ExtensionContext } from '../host.ts';
import { askedAt, bikeReservation, bikesOk, COMMON_LIFT_NAMES, skiSeason, type LngLat as LL } from '../sport-core.ts';
import {
  activateSportArea,
  buildSportLayers,
  fmtMin,
  liftTopEnd as makeLiftTopEnd,
  sportStatsTable,
  startWords as makeStartWords,
  statsCell,
  zoomW,
  type End,
  type SportApi,
  type SportSpeed,
} from '../sport-area.ts';
import {
  addStretch,
  areasAt,
  bikeStations,
  DEFAULT_PREFS,
  deleteHistory,
  DIFFICULTIES,
  hold,
  measuredClimb,
  measuredKmh,
  mtbRouteOptions,
  nearestOn,
  PRESETS,
  readHistory,
  SNAP_M,
  tally,
  trackFix,
  writeHistory,
  type Difficulty,
  type History,
  type Kept,
  type Leg,
  type MtbArea,
  type Route,
  type Tally,
  type Tracker,
} from './route.ts';
const PLACE_NAMES: Record<string, string> = {
  restaurant: 'Restaurant',
  cafe: 'Café',
  fast_food: 'Snack bar',
  bar: 'Bar',
  pub: 'Bar',
  alpine_hut: 'Mountain hut',
  bicycle: 'Bike shop',
  bicycle_rental: 'Bike rental',
  bicycle_repair_station: 'Repair station',
};
const BIKE_PLACES = ['bicycle', 'bicycle_rental', 'bicycle_repair_station'];
const BIKE =
  '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M2 16a3.5 3.5 0 1 0 7 0a3.5 3.5 0 1 0-7 0' +
  'M15 16a3.5 3.5 0 1 0 7 0a3.5 3.5 0 1 0-7 0M5.5 16l4-7.5h6l3 7.5M9.5 8.5L12 16H5.5M12 16l3.5-7.5"/></svg>';
const fmtKm = (m: number) => (m < 950 ? `${Math.round(m / 50) * 50} m` : `${(m / 1000).toFixed(1)} km`);
const gradeOf = (l: Leg): Difficulty | null =>
  l.kind === 'trail' && /^[0-5]$/.test(l.what ?? '') ? (Number(l.what) as Difficulty) : null;
const nearTrails = (d: MtbArea, p: LL) =>
  nearestOn({ ...d, trails: d.trails.filter((t) => t.d !== undefined || t.r) }, p);
const trailColor = (dark: boolean): maplibregl.ExpressionSpecification => [
  'match',
  ['get', 'd'],
  0,
  '#1f8a3a',
  1,
  '#2a6fdb',
  2,
  '#d8312b',
  [3, 5],
  dark ? '#eeeeee' : '#111111',
  4,
  dark ? '#c99bf5' : '#6b21a8',
  dark ? '#7a7a80' : '#9a9aa0',
];
const bikeNotes = (c: Journey) =>
  [
    ...new Set(
      c.parts.flatMap((p) =>
        p.type !== 'ride'
          ? []
          : p.legs.flatMap((l) => {
              const line = lineLabel(lineOf(l.line, l.headsign));
              return l.bikes === Bikes.NONE
                ? [`${line}: takes no bikes`]
                : l.bikes === Bikes.RESERVATION
                  ? [`${line}: bike reservation needed`]
                  : [];
            }),
      ),
    ),
  ].join(' · ');
export const liftTopEnd = (id: string, l: { n?: string; k: string }, top: LL): End =>
  makeLiftTopEnd(id, COMMON_LIFT_NAMES, l, top);
export const startWords = (end: End) => makeStartWords(end, 'mtb');
export async function activate(ctx: ExtensionContext): Promise<void> {
  let api: SportApi<MtbArea> | null = null,
    saveTimer = 0;
  const kept: Kept = { seen2: null, unsaved: [] },
    tracker: Tracker = { last: null };
  let history: History = readHistory(ctx.storage, kept);
  const saveHistory = () => (clearTimeout(saveTimer), ([saveTimer, history] = [0, writeHistory(ctx.storage, kept)]));
  const dropHistory = () => (([history, kept.unsaved, tracker.last] = [{}, [], null]), api?.clearMine());
  const mine = () =>
    ((kmh) => (kmh ? { kmh, climb: measuredClimb(history, kmh) ?? Math.round((kmh * 37.5) / 50) * 50 } : null))(
      measuredKmh(history),
    );
  const climbing = (t: Record<string, Tally>) =>
    Object.entries(t)
      .filter(([k]) => k.startsWith('up'))
      .map(([, x]) => x)
      .reduce<Tally | undefined>(
        (a, x) => (a ? { s: a.s + x.s, m: a.m + x.m, dz: a.dz + x.dz, top: Math.max(a.top, x.top) } : x),
        undefined,
      );
  const rideFrom = (area: MtbArea, _id: string, f: LL, to: LL, sp: SportSpeed) =>
    ((r) => (r && r.legs.some((l) => l.kind === 'trail') ? r.s : null))(
      mtbRouteOptions(area, f, to, sp.kmh, sp.climb).at(-1),
    );
  ctx.listen(window, 'pagehide', saveHistory);
  ctx.listen(window, 'storage', (e) => {
    const { key, newValue } = e as StorageEvent;
    if (newValue !== null || (key !== null && !key.startsWith('ext:mtb:history'))) return;
    if (key === 'ext:mtb:history' && ctx.storage.get('history2') === kept.seen2) ctx.storage.remove('history2');
    dropHistory();
    if (api?.panelOpen()) {
      api.syncSpeed();
      api.replan(false);
    }
  });
  await activateSportArea<MtbArea, Route>(ctx, {
    id: 'mtb',
    icon: BIKE,
    snapM: SNAP_M,
    liftNames: COMMON_LIFT_NAMES,
    noRoutePrefix: () => 'No trails lead there from ',
    mainLayersIds: ['mtb-roads', 'mtb-trails', 'mtb-trails-hard'],
    dimLines: [
      ['mtb-roads', 0.8],
      ['mtb-trails', 1],
      ['mtb-trails-hard', 1],
    ],
    layers(dark) {
      const w = zoomW(10, 1.2, 15, 4),
        col = trailColor(dark);
      const line = (
        id: string,
        lo: number,
        hi: number,
        paint: Record<string, unknown>,
        cap = true,
      ): maplibregl.LayerSpecification => ({
        id,
        type: 'line',
        source: 'mtb',
        minzoom: 10,
        filter: ['all', ['==', ['get', 't'], 'p'], ['>=', ['get', 'd'], lo], ['<=', ['get', 'd'], hi]],
        layout: { ...(cap ? { 'line-cap': 'round' } : {}), 'line-join': 'round' },
        paint: { 'line-color': col, ...paint },
      });
      return buildSportLayers(
        'mtb',
        dark,
        col,
        ['case', ['get', 'b'], '#0f8b8d', '#FF7241'],
        [
          line('mtb-roads', -1, -1, { 'line-opacity': 0.8, 'line-width': zoomW(10, 0.6, 15, 2) }),
          line('mtb-trails', 0, 3, { 'line-width': w }),
          line('mtb-trails-hard', 4, 5, { 'line-dasharray': [2, 1.2], 'line-width': w }, false),
        ],
      );
    },
    mainFeatures: (a) =>
      a.trails.map(
        (t): GeoJSON.Feature => ({
          type: 'Feature',
          properties: { t: 'p', d: t.d ?? -1, n: t.n || t.r || '', ...(isStreet(t) ? { s: 1 } : {}) },
          geometry: { type: 'LineString', coordinates: t.c },
        }),
      ),
    placeProps: (p) => ({ b: BIKE_PLACES.includes(p.k) }),
    routeLegD: (l) => gradeOf(l as Leg) ?? -1,
    areasAt,
    placeKind: (p) => PLACE_NAMES[p.k] || 'Place',
    liftExtra: (_id, a, i) => (a.lifts[i].u ? [mk('p', 'mtb-unsure', 'Bikes: check with the operator')] : []),
    pressTarget: (list, loaded, p) =>
      list
        .map((a) => [a.id, loaded.get(a.id) && nearTrails(loaded.get(a.id)!, p)] as const)
        .filter((x): x is readonly [string, { m: number; ll: LL }] => !!x[1])
        .sort((a, b) => a[1].m - b[1].m)[0]?.[0] ?? null,
    routeOptions: (area, f, to, down, _id, sp) => mtbRouteOptions(area, f, to, sp.kmh, sp.climb, down),
    hardestDot: (r) => `s${r.hardest}`,
    hardestLabel: (r) => `Up to S${r.hardest}`,
    summary: (r) => {
      const lifts = r.legs.filter((l) => l.kind === 'lift').length;
      return [
        fmtKm(r.m),
        `${Math.round(r.up)} m up`,
        `${Math.round(r.down)} m down`,
        ...(r.legs.some((l) => l.kind === 'trail') ? [`hardest S${r.hardest}`] : []),
        ...(lifts ? [`${lifts} lift${lifts > 1 ? 's' : ''}`] : []),
      ].join(' · ');
    },
    describeMain(raw) {
      const l = raw as Leg,
        d = gradeOf(l),
        up = l.up >= 10 ? `↑${Math.round(l.up)} m · ` : '';
      return {
        what: d !== null ? `S${d} trail` : 'Trail',
        dot: d !== null ? `s${d}` : 'unknown',
        meta: up + fmtMin(l.s),
      };
    },
    presets: PRESETS.map((p) => ({ ...p, title: `${p.name}, ${p.kmh} km/h on the flat, ${p.climb} m an hour up` })),
    defaultSpeed: DEFAULT_PREFS,
    maxKmh: 50,
    measured: () =>
      ((m) => (m ? { ...m, label: `Mine, ${m.kmh} km/h on the flat, ${m.climb} m an hour up, measured` } : null))(
        mine(),
      ),
    offSeason: (q) => ctx.isOn('ski') && skiSeason(askedAt(q, nowMs())),
    journeyOk: bikesOk,
    rowExtra: (c) => (bikeReservation(c) ? ' · bike reservation needed' : ''),
    endsExtra: bikeNotes,
    async thereStations(c, loaded, destLL, gone, pause, sp) {
      const tops: { ll: LL; area: string; s: number }[] = [];
      for (const a of c) {
        const area = loaded.get(a.id)!;
        if (!nearTrails(area, destLL)) continue;
        for (const x of bikeStations(area)) {
          if (gone()) return [];
          const s = rideFrom(area, a.id, x, destLL, sp);
          if (s != null) tops.push({ ll: x, area: a.id, s });
          await pause();
        }
      }
      return tops;
    },
    timeFromStop: rideFrom,
    track: {
      title: 'Track my riding speed',
      sectionTitle: 'Your riding',
      note: 'In a bike area, your location measures how fast you ride down each grade of trail and how fast you climb. Kept only on this device.',
      delConfirm: 'Delete the riding speeds measured on this device?',
      onFix(area, fix) {
        const x = trackFix(tracker, area, fix);
        if (!x) return false;
        const day = swissDate(fix.t);
        addStretch(history, day, x);
        hold(ctx.storage, kept, day, x);
        saveTimer ||= window.setTimeout(saveHistory, 30_000);
        return true;
      },
      resetTracker: () => {
        tracker.last = null;
      },
      renderTable: () =>
        sportStatsTable(
          'mtb-stats',
          'Average and top speed downhill, and climbing',
          Object.keys(history).sort(),
          (last, addRow) => {
            const all = tally(history),
              day = tally(history, [last]);
            const down = (x?: Tally): [string, string] | null =>
              x ? [`${Math.round((x.m / x.s) * 3.6)} km/h`, `top ${Math.round(x.top)}`] : null;
            const up = (x?: Tally): [string, string] | null =>
              x ? [`${Math.round((x.dz / x.s) * 3600)} m/h`, `${Math.round(x.dz)} m up`] : null;
            for (const d of DIFFICULTIES)
              if (all[`down${d}`])
                addRow(`mtb-dot s${d}`, `S${d}`, statsCell(down(day[`down${d}`])), statsCell(down(all[`down${d}`])));
            const c = climbing(all);
            if (c) addRow('mtb-dot climb', 'Climbing', statsCell(up(climbing(day))), statsCell(up(c)));
          },
        ),
      paceNote: () =>
        ((m) =>
          m
            ? `Your pace: ${m.kmh} km/h on the flat, ${m.climb} m an hour up. Pick “Mine” under a bike route to use it.`
            : null)(mine()),
      hasHistory: () => Object.keys(history).length > 0,
      onDelete() {
        dropHistory();
        deleteHistory(ctx.storage);
      },
      onRefresh: saveHistory,
    },
    onInit: (_c, a) => {
      api = a;
    },
    onDispose() {
      saveHistory();
      [kept.unsaved, api] = [[], null];
    },
  });
}
