import { mk } from '../../dom.ts';
import { h } from '../../app/sheet.ts';
import { nowMs } from '../../now.ts';
import { swissDate } from '../../swiss-time.ts';
import { lineLabel } from '../../app/journey-steps.ts';
import { lineOf, type Journey } from '../../engine-journey.ts';
import { Bikes } from '../../kante-api.ts';
import type { ExtensionContext } from '../host.ts';
import { skiSeason } from '../journey-rows.ts';
import { askedAt } from '../ski/route.ts';
import { activateSportArea, buildSportLayers, fmtMin, shortName, sportStatsTable, type SportApi } from '../sport-area.ts';
import { areasAt, bikeStations, DEFAULT_PREFS, DIFFICULTIES, mtbRouteOptions, nearestOn, PRESETS, type Difficulty, type Leg, type LngLat as LL, type MtbArea, type Route } from './route.ts';
import { bikeReservation, bikesOk } from './plan.ts';
import { addStretch, deleteHistory, hold, measuredClimb, measuredKmh, readHistory, SNAP_M, tally, trackFix, writeHistory, type History, type Kept, type Tally, type Tracker } from './track.ts';

const LIFT_NAMES: Record<string, string> = { chair_lift: 'Chair lift', gondola: 'Gondola', cable_car: 'Cable car', mixed_lift: 'Gondola', funicular: 'Funicular' };
const PLACE_NAMES: Record<string, string> = {
  restaurant: 'Restaurant', cafe: 'Café', fast_food: 'Snack bar', bar: 'Bar', pub: 'Bar', alpine_hut: 'Mountain hut',
  bicycle: 'Bike shop', bicycle_rental: 'Bike rental', bicycle_repair_station: 'Repair station',
};
const BIKE_PLACES = ['bicycle', 'bicycle_rental', 'bicycle_repair_station'];
const BIKE = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M2 16a3.5 3.5 0 1 0 7 0a3.5 3.5 0 1 0-7 0M15 16a3.5 3.5 0 1 0 7 0a3.5 3.5 0 1 0-7 0M5.5 16l4-7.5h6l3 7.5M9.5 8.5L12 16H5.5M12 16l3.5-7.5"/></svg>';
const fmtKm = (m: number) => (m < 950 ? `${Math.round(m / 50) * 50} m` : `${(m / 1000).toFixed(1)} km`);
const gradeOf = (l: Leg): Difficulty | null => (l.kind === 'trail' && /^[0-5]$/.test(l.what ?? '') ? Number(l.what) as Difficulty : null);
const nearTrails = (d: MtbArea, p: LL) => nearestOn({ ...d, trails: d.trails.filter((t) => t.d !== undefined || t.r) }, p);
const trailColor = (dark: boolean): maplibregl.ExpressionSpecification => ['match', ['get', 'd'],
  0, '#1f8a3a', 1, '#2a6fdb', 2, '#d8312b', [3, 5], dark ? '#eeeeee' : '#111111', 4, dark ? '#c99bf5' : '#6b21a8', dark ? '#7a7a80' : '#9a9aa0'];
const bikeNotes = (c: Journey) => [...new Set(c.parts.flatMap((p) => (p.type !== 'ride' ? [] : p.legs.flatMap((l) => {
  const line = lineLabel(lineOf(l.line, l.headsign));
  return l.bikes === Bikes.NONE ? [`${line}: takes no bikes`] : l.bikes === Bikes.RESERVATION ? [`${line}: bike reservation needed`] : [];
}))))].join(' · ');

export async function activate(ctx: ExtensionContext): Promise<void> {
  let api: SportApi<MtbArea> | null = null, pick: { kmh: string; climb: string } | null = null, saveTimer = 0;
  const kept: Kept = { seen2: null, unsaved: [] }, tracker: Tracker = { last: null };
  let history: History = readHistory(ctx.storage, kept);

  const saveHistory = () => { clearTimeout(saveTimer); saveTimer = 0; history = writeHistory(ctx.storage, kept); };
  const dropHistory = () => { history = {}; kept.unsaved = []; if (pick?.kmh === 'mine') pick = null; tracker.last = null; };
  const saved = () => pick ?? { kmh: ctx.storage.get('kmh') ?? '', climb: ctx.storage.get('climb') ?? '' };
  const mine = () => {
    const kmh = measuredKmh(history);
    return kmh ? { kmh, climb: measuredClimb(history, kmh) ?? Math.round(kmh * 37.5 / 50) * 50 } : null;
  };
  const speed = () => {
    const s = saved(), m = s.kmh === 'mine' && mine();
    if (m) return m;
    const kmh = Number(s.kmh), climb = Number(s.climb);
    return { kmh: kmh >= 5 && kmh <= 50 ? kmh : DEFAULT_PREFS.kmh, climb: climb >= 100 && climb <= 2000 ? climb : DEFAULT_PREFS.climb };
  };
  const climbing = (t: Record<string, Tally>): Tally | undefined => {
    const up = Object.entries(t).filter(([k]) => k.startsWith('up')).map(([, x]) => x);
    return up.length ? up.reduce((a, x) => ({ s: a.s + x.s, m: a.m + x.m, dz: a.dz + x.dz, top: Math.max(a.top, x.top) })) : undefined;
  };
  const rideFrom = (area: MtbArea, _id: string, f: LL, to: LL) => {
    const sp = speed(), r = mtbRouteOptions(area, f, to, sp.kmh, sp.climb).at(-1);
    return r && r.legs.some((l) => l.kind === 'trail') ? r.s : null;
  };

  addEventListener('pagehide', saveHistory);
  ctx.listen(window, 'storage', (e) => {
    const { key, newValue } = e as StorageEvent;
    if (newValue !== null || (key !== null && !key.startsWith('ext:mtb:history'))) return;
    if (key === 'ext:mtb:history' && ctx.storage.get('history2') === kept.seen2) ctx.storage.remove('history2');
    dropHistory();
    if (api?.panelOpen()) { api.syncSpeed(); api.replan(false); }
  });

  await activateSportArea<MtbArea, Route>(ctx, {
    id: 'mtb', otherId: 'ski', icon: BIKE, mainKind: 'trail', verb: 'Ride', byMode: 'by bike',
    panelLabel: 'Bike route', placeAction: 'Bike route', goPlace: 'Ride here', goLift: 'Ride to this lift',
    pressFrom: 'Ride from here', pressTo: 'Ride here', startHint: 'Now tap a place or a lift, or hold a spot near a trail.',
    welcomeText: 'bike trails and lifts are on the map.',
    noStartText: (loc, area) => loc ? `You are not in ${area}. Tap a lift or a place there and choose Start, or hold a spot near its trails.`
      : 'Turn on your location, or tap a lift or a place and choose Start, or hold a spot near a trail.',
    noWayText: (from, isStart) => `No way there by bike from ${from.title}.${isStart ? ' Close this to ride from where you are.' : ''}`,
    noStartTimeline: 'No start for it near the trails.', noRouteTimeline: (from) => `No trails lead there from ${from.title}.`,
    noAreaError: 'That place is not in a bike area.', loadError: 'The bike area could not be loaded. Check your connection.',
    downBufferS: 2 * 60, thereBufferS: 2 * 60, snapM: SNAP_M, liftNames: LIFT_NAMES,
    underRoute: ['mtb-roads', 'mtb-trails', 'mtb-trails-hard', 'mtb-lifts'],
    dimLayers: [
      ['mtb-roads', ['line-opacity'], .8], ['mtb-trails', ['line-opacity'], 1], ['mtb-trails-hard', ['line-opacity'], 1],
      ['mtb-lifts', ['line-opacity'], 1], ['mtb-places', ['circle-opacity', 'circle-stroke-opacity'], 1],
      ['mtb-line-names', ['text-opacity'], 1], ['mtb-place-names', ['text-opacity'], 1],
    ],
    layers(dark) {
      const trail = (lo: number, hi: number): maplibregl.FilterSpecification => ['all', ['==', ['get', 't'], 'p'], ['>=', ['get', 'd'], lo], ['<=', ['get', 'd'], hi]];
      const w: maplibregl.ExpressionSpecification = ['interpolate', ['linear'], ['zoom'], 10, 1.2, 15, 4];
      return buildSportLayers('mtb', dark, trailColor(dark), ['case', ['get', 'b'], '#0f8b8d', '#FF7241'], [
        {
          id: 'mtb-roads', type: 'line', source: 'mtb', minzoom: 10, filter: trail(-1, -1),
          layout: { 'line-cap': 'round', 'line-join': 'round' },
          paint: { 'line-color': trailColor(dark), 'line-opacity': .8, 'line-width': ['interpolate', ['linear'], ['zoom'], 10, .6, 15, 2] },
        },
        {
          id: 'mtb-trails', type: 'line', source: 'mtb', minzoom: 10, filter: trail(0, 3),
          layout: { 'line-cap': 'round', 'line-join': 'round' }, paint: { 'line-color': trailColor(dark), 'line-width': w },
        },
        {
          id: 'mtb-trails-hard', type: 'line', source: 'mtb', minzoom: 10, filter: trail(4, 5),
          layout: { 'line-join': 'round' }, paint: { 'line-color': trailColor(dark), 'line-dasharray': [2, 1.2], 'line-width': w },
        },
        {
          id: 'mtb-lifts', type: 'line', source: 'mtb', minzoom: 10, filter: ['==', ['get', 't'], 'l'],
          paint: { 'line-color': dark ? '#d1d1d6' : '#2c2c2e', 'line-width': ['interpolate', ['linear'], ['zoom'], 10, .8, 15, 2] },
        },
      ]);
    },
    featuresOf: (id, a) => [
      ...a.trails.map((t): GeoJSON.Feature => ({ type: 'Feature', properties: { t: 'p', d: t.d ?? -1, n: t.n || t.r || '' }, geometry: { type: 'LineString', coordinates: t.c } })),
      ...a.lifts.map((l, i): GeoJSON.Feature => ({ type: 'Feature', properties: { t: 'l', a: id, i, n: l.n || '' }, geometry: { type: 'LineString', coordinates: l.c } })),
      ...a.places.map((p, i): GeoJSON.Feature => ({ type: 'Feature', properties: { t: 'h', a: id, i, n: p.n, b: BIKE_PLACES.includes(p.k) }, geometry: { type: 'Point', coordinates: p.c } })),
    ],
    routeLegD: (l) => gradeOf(l as Leg) ?? -1,
    areasAt,
    placeSub: (p, a) => `${PLACE_NAMES[p.k] || 'Place'} · ${shortName(a.n)}`,
    liftExtra: (_id, a, i) => (a.lifts[i].u ? [mk('p', 'mtb-unsure', 'Bikes: check with the operator')] : []),
    pressTarget(list, loaded, p) {
      let best: { id: string; m: number } | null = null;
      for (const a of list) { const d = loaded.get(a.id), n = d && nearTrails(d, p); if (n && (!best || n.m < best.m)) best = { id: a.id, m: n.m }; }
      return best?.id ?? null;
    },
    routeOptions: (area, f, to, down) => { const sp = speed(); return mtbRouteOptions(area, f, to, sp.kmh, sp.climb, down); },
    optionDot: (r) => (r.legs.some((l) => l.kind === 'trail') ? `s${r.hardest}` : r.legs.some((l) => l.kind === 'lift') ? 'lift' : 'walk'),
    hardestLabel: (r) => `Up to S${r.hardest}`,
    summary(r) {
      const lifts = r.legs.filter((l) => l.kind === 'lift').length;
      return [fmtKm(r.m), `${Math.round(r.up)} m up`, `${Math.round(r.down)} m down`,
        ...(r.legs.some((l) => l.kind === 'trail') ? [`hardest S${r.hardest}`] : []),
        ...(lifts ? [`${lifts} lift${lifts > 1 ? 's' : ''}`] : [])].join(' · ');
    },
    describeLeg(raw) {
      const l = raw as Leg, d = gradeOf(l);
      return {
        what: l.kind === 'lift' ? LIFT_NAMES[l.what || ''] || 'Lift' : l.kind === 'walk' ? 'On foot' : d !== null ? `S${d} trail` : 'Trail',
        dot: l.kind === 'trail' ? (d !== null ? `s${d}` : 'unknown') : l.kind,
        meta: l.kind === 'trail' && l.up >= 10 ? `↑${Math.round(l.up)} m · ${fmtMin(l.s)}` : fmtMin(l.s),
      };
    },
    presets: () => PRESETS.map((p) => ({
      v: String(p.kmh), name: p.name, title: `${p.name}, ${p.kmh} km/h on the flat, ${p.climb} m an hour up`,
      select() { const v = { kmh: String(p.kmh), climb: String(p.climb) }; pick = ctx.storage.set('kmh', v.kmh) && ctx.storage.set('climb', v.climb) ? null : v; },
    })),
    mineLabel: () => { const m = mine(); return m ? `Mine, ${m.kmh} km/h on the flat, ${m.climb} m an hour up, measured` : null; },
    selectMine() { const keptOk = ctx.storage.set('kmh', 'mine'); if (keptOk) ctx.storage.remove('climb'); pick = keptOk ? null : { kmh: 'mine', climb: '' }; },
    pickedSpeed() {
      const m = mine(), now = speed().kmh;
      return saved().kmh === 'mine' && m ? 'mine' : String(PRESETS.reduce((a, b) => (Math.abs(b.kmh - now) < Math.abs(a.kmh - now) ? b : a)).kmh);
    },
    offSeason: (q) => ctx.isOn('ski') && skiSeason(askedAt(q, nowMs())),
    journeyOk: bikesOk,
    rowExtra: (c) => (bikeReservation(c) ? ' · bike reservation needed' : ''),
    endsExtra: bikeNotes,
    async thereStations(c, loaded, destLL, gone, pause) {
      const tops: { ll: LL; area: string; s: number }[] = [];
      for (const a of c) {
        const area = loaded.get(a.id)!;
        if (!nearTrails(area, destLL)) continue;
        for (const x of bikeStations(area)) {
          if (gone()) return [];
          const s = rideFrom(area, a.id, x, destLL);
          if (s != null) tops.push({ ll: x, area: a.id, s });
          await pause();
        }
      }
      return tops;
    },
    timeFromStop: rideFrom,
    track: {
      id: 'mtbTrack', title: 'Track my riding speed',
      note: 'In a bike area, your location measures how fast you ride down each grade of trail and how fast you climb. Kept only on this device.',
      delLabel: 'Delete my bike history', delConfirm: 'Delete the riding speeds measured on this device?',
      delDone: 'Bike history deleted.', sectionTitle: 'Your riding', where: 'mtb-track',
      onFix(area, fix) {
        const x = trackFix(tracker, area, fix);
        if (!x) return false;
        const day = swissDate(fix.t);
        addStretch(history, day, x); hold(ctx.storage, kept, day, x);
        saveTimer ||= window.setTimeout(saveHistory, 30_000);
        return true;
      },
      resetTracker: () => { tracker.last = null; },
      renderTable: () => sportStatsTable('mtb-stats', 'Average and top speed downhill, and climbing', Object.keys(history).sort(), (last, addRow) => {
        const all = tally(history), day = tally(history, [last]);
        const cell = (t: Tally | undefined, fn: (x: Tally) => [string, string]) => h('td', null, t ? fn(t)[0] : '–', ...(t ? [mk('small', null, fn(t)[1])] : []));
        const down = (x: Tally): [string, string] => [`${Math.round(x.m / x.s * 3.6)} km/h`, `top ${Math.round(x.top)}`];
        const up = (x: Tally): [string, string] => [`${Math.round(x.dz / x.s * 3600)} m/h`, `${Math.round(x.dz)} m up`];
        for (const d of DIFFICULTIES) if (all[`down${d}`]) addRow(`mtb-dot s${d}`, `S${d}`, cell(day[`down${d}`], down), cell(all[`down${d}`], down));
        const c = climbing(all);
        if (c) addRow('mtb-dot climb', 'Climbing', cell(climbing(day), up), cell(c, up));
      }),
      paceNote: () => { const m = mine(); return m ? `Your pace: ${m.kmh} km/h on the flat, ${m.climb} m an hour up. Pick “Mine” under a bike route to use it.` : null; },
      hasHistory: () => Object.keys(history).length > 0,
      onDelete() { dropHistory(); deleteHistory(ctx.storage); if (ctx.storage.get('kmh') === 'mine') ctx.storage.remove('kmh'); },
      onRefresh: saveHistory,
    },
    onInit: (_c, a) => { api = a; },
    onDispose() { removeEventListener('pagehide', saveHistory); saveHistory(); kept.unsaved = []; api = null; },
  });
}
