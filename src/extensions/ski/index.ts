import { mk } from '../../dom.ts';
import { h } from '../../app/sheet.ts';
import { nowMs } from '../../now.ts';
import { swissDate } from '../../swiss-time.ts';
import { attrs, switchRow, type ExtensionContext } from '../host.ts';
import type { Layer } from '../../layers.ts';
import { skiSeason } from '../journey-rows.ts';
import {
  activateSportArea, atUrl, buildSportLayers, CLOSE_ICON, fmtMin, MARGIN, shortName, sportStatsTable,
  type AreaInfo, type SportApi,
} from '../sport-area.ts';
import { areasAt, askedAt, DEFAULT_PREFS, DIFFICULTIES, distM, inBox, REACH_M, skiRouteOptions, skiStations, type Difficulty, type LngLat as LL, type Route, type SkiArea } from './route.ts';
import { estimateWait, isFresh, keepUntil, matchLifts, RADAR_TTL, STALE_MS, resortsFor, type RadarLift, type RadarResort } from './busy.ts';
import { addStretch, measuredKmh, sanitize, SNAP_M, tally, trackFix, type History, type Tally, type Tracker } from './track.ts';
import { onMap, pickMap, type AreaMaps, type MapLink, type PisteMap } from './pistemap.ts';

const LIFT_NAMES: Record<string, string> = {
  chair_lift: 'Chair lift', gondola: 'Gondola', cable_car: 'Cable car', mixed_lift: 'Gondola', funicular: 'Funicular',
  drag_lift: 'Drag lift', 't-bar': 'T-bar', 'j-bar': 'Drag lift', platter: 'Button lift', rope_tow: 'Rope tow', magic_carpet: 'Magic carpet',
};
const RUN_NAMES: Record<Difficulty, string> = {
  novice: 'Beginners’ run', easy: 'Blue run', intermediate: 'Red run', advanced: 'Black run', expert: 'Black run', freeride: 'Ski route',
};
const OPTION_NAMES: Record<Difficulty, string> = {
  novice: 'Blue runs', easy: 'Blue runs', intermediate: 'With red', advanced: 'With black', expert: 'With expert runs', freeride: 'With ski routes',
};
const SPEEDS: [number, string][] = [[15, 'Relaxed'], [25, 'Steady'], [40, 'Fast']];
const SKIER = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M3 20l6.5-10 3.5 5 2.5-3.5L21 20zM3 7l18-4"/></svg>';
const MAP_ICON = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.3" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M3 6.5l6-2.5 6 2.5 6-2.5v13.5l-6 2.5-6-2.5-6 2.5zM9 4v13.5M15 6.5V20"/></svg>';
const BUSY_NOTE = 'Lift waits are estimates. Lifts infosnow says are closed are left out.';
const RADAR = 'https://liftradar.eu/';

const runColor = (dark: boolean): maplibregl.ExpressionSpecification => ['match', ['coalesce', ['get', 'd'], ''],
  ['novice', 'easy'], '#2a6fdb', 'intermediate', '#d8312b', ['advanced', 'expert'], dark ? '#eeeeee' : '#111111',
  'freeride', '#e8a200', dark ? '#9a9a9f' : '#7a7a80'];

const onSlopes = (a: SkiArea, p: LL) =>
  [...a.lifts.flatMap((l) => [l.c[0], l.c.at(-1)!]), ...a.pistes.flatMap((x) => x.c)].some((c) => distM(c, p) <= REACH_M);

export async function activate(ctx: ExtensionContext): Promise<void> {
  type Status = { open: (boolean | null)[]; updated: string };
  type Kept<T> = { until: number; p: Promise<T> };
  let api: SportApi<SkiArea> | null = null, kmhPick: string | null = null, busyOn = false;
  const tracker: Tracker = { last: null }, statusOf = new Map<string, Kept<Status | null>>(), known = new Map<string, Status>();
  let radarIndex: Kept<RadarResort[]> | null = null, planStatus = new Map<string, Status | null>();
  let maps: Record<string, AreaMaps> = {}, mapAt: { id: string; m: PisteMap | MapLink } | null = null;
  let mapBtn: HTMLButtonElement | null = null, mapDialog: HTMLDialogElement | null = null, mapLayer: Layer | null = null, mapDot: (() => void) | null = null;

  const readHistory = (): History => { try { return sanitize(JSON.parse(ctx.storage.get('history') || '{}')); } catch { return {}; } };
  let history: History = readHistory();
  const savedKmh = () => kmhPick ?? ctx.storage.get('kmh');
  const kmh = () => {
    const s = savedKmh(), m = s === 'mine' && measuredKmh(history);
    if (m) return m;
    const v = Number(s);
    return v >= 5 && v <= 80 ? v : DEFAULT_PREFS.kmh;
  };
  const forgetStatus = () => { radarIndex = null; statusOf.clear(); known.clear(); };
  const getJSON = (url: string) => !busyOn ? Promise.reject(new Error('Lift busyness is off'))
    : !url.startsWith(RADAR) ? Promise.reject(new Error(`not LiftRadar: ${url}`))
      : fetch(url, { signal: AbortSignal.timeout(8000) }).then((r) => (r.ok ? r.json() : Promise.reject(new Error(`${url}: HTTP ${r.status}`))));

  function liftStatus(id: string, a: SkiArea): Promise<Status | null> {
    const now = Date.now(), have = statusOf.get(id);
    if (have && now < have.until) return have.p;
    if (!radarIndex || now >= radarIndex.until) {
      const ix: Kept<RadarResort[]> = radarIndex = {
        until: Infinity,
        p: getJSON(RADAR + 'json/index.json').then((j) => {
          if (!Array.isArray(j?.resorts)) throw new Error('LiftRadar: no resorts');
          ix.until = Date.now() + RADAR_TTL;
          return j.resorts.filter((r: RadarResort) => r?.location && typeof r.id === 'string' && typeof r.country === 'string');
        }).catch((e) => { ix.until = keepUntil(Date.now(), null); throw e; }),
      };
    }
    const kept: Kept<Status | null> = {
      until: Infinity,
      p: radarIndex.p.then(async (resorts): Promise<Status | null> => {
        const reads = await Promise.allSettled(resortsFor(id, a.b, resorts).map((r) =>
          getJSON(`${RADAR}json/${encodeURIComponent(r.country)}/${encodeURIComponent(r.id)}.json`)
            .then((j) => (typeof j?.details === 'string' ? getJSON(new URL(j.details, RADAR).href) : null))));
        const failed = reads.some((r) => r.status === 'rejected');
        if (failed && reads.every((r) => r.status === 'rejected')) throw new Error('LiftRadar: no resort read');
        const details: { updated_at: string; lifts: RadarLift[] }[] = reads.flatMap((r) =>
          (r.status === 'fulfilled' && Array.isArray(r.value?.lifts) && isFresh(r.value.updated_at) ? [r.value] : []));
        kept.until = Math.min(keepUntil(Date.now(), details.map((d) => d.updated_at)), failed ? keepUntil(Date.now(), null) : Infinity);
        if (!details.length) return null;
        const theirs = details.flatMap((d) => d.lifts.filter((l) => typeof l?.name === 'string'));
        const open = matchLifts(a.lifts, theirs).map((k) => (k < 0 ? null : theirs[k].status === 'open' ? true : theirs[k].status === 'closed' ? false : null));
        return { open, updated: details.map((d) => d.updated_at).sort((x, y) => Date.parse(x) - Date.parse(y))[0] };
      }).catch(() => { kept.until = keepUntil(Date.now(), null); return null; }).then((s) => {
        if (statusOf.get(id) !== kept) return s;
        const had = known.delete(id);
        if (s) {
          known.set(id, s);
          setTimeout(() => { if (known.get(id) === s && busyOn) api?.redrawAreas(); }, Date.parse(s.updated) + STALE_MS - Date.now());
        }
        if ((s || had) && busyOn) api?.redrawAreas();
        return s;
      }),
    };
    statusOf.set(id, kept);
    return kept.p;
  }

  const waits = (a: SkiArea, s: Status | null, now = new Date()) =>
    a.lifts.map((l, i) => (s?.open[i] === false ? Infinity : estimateWait(l.k, now) * 60));

  function asOf(iso: string) {
    const d = new Date(iso), tz = 'Europe/Zurich';
    if (isNaN(d.getTime())) return '';
    const day = (x: Date) => x.toLocaleDateString('en-CA', { timeZone: tz });
    return d.toLocaleString(undefined, { timeZone: tz, hour: '2-digit', minute: '2-digit', ...(day(d) === day(new Date()) ? {} : { day: 'numeric', month: 'short' }) });
  }

  function busyLine(id: string, a: SkiArea, i: number) {
    const line = attrs(mk('p', 'ski-busy', 'Checking whether it is open…'), { 'aria-live': 'polite' });
    liftStatus(id, a).then((s) => {
      const open = s?.open[i] ?? null, wait = estimateWait(a.lifts[i].k, new Date());
      const text = open === false ? 'Closed'
        : a.lifts[i].j ? [open ? 'Open' : '', 'no second wait: it goes on from the piece below'].filter(Boolean).join(' · ')
          : [open ? 'Open' : '', wait ? `about ${wait} min wait (estimate)` : open ? '' : 'outside the usual opening hours'].filter(Boolean).join(' · ');
      line.textContent = text[0].toUpperCase() + text.slice(1);
      const t = s && asOf(s.updated);
      if (s && open !== null) line.append(' ', mk('small', null, `infosnow via LiftRadar${t ? ` · ${t}` : ''}`));
    });
    return line;
  }

  function openMap(a: AreaInfo, m: PisteMap) {
    const img = Object.assign(mk('img'), { alt: `The piste map of ${a.n}, from its lift company`, width: m.w, height: m.h, draggable: false, referrerPolicy: 'no-referrer' });
    const dot = attrs(mk('div', 'ski-map-dot'), { role: 'img', 'aria-label': 'You are here' });
    const pic = h('div', 'ski-map-pic', img, dot);
    pic.style.cssText = `width:${m.w}px;height:${m.h}px`;
    const view = attrs(Object.assign(h('div', 'ski-map-view', pic), { tabIndex: 0 }), { role: 'group', 'aria-label': 'The map: arrow keys move it, + and − zoom' });
    const note = attrs(mk('p', 'ski-map-note'), { role: 'status' });
    const close = attrs(Object.assign(mk('button', 'fab ski-map-close'), { type: 'button', innerHTML: CLOSE_ICON }), { 'aria-label': 'Close' });
    const dialog = mapDialog = attrs(h('dialog', 'ski-map', view, close, note), { 'aria-label': `Piste map, ${a.n}` });
    close.addEventListener('click', () => dialog.close());

    let state: 'loading' | 'ok' | 'failed' = 'loading', s = 1, tx = 0, ty = 0;
    const place = () => {
      const p = api?.here(), xy = state === 'ok' && p ? onMap(m, p) : null;
      dot.hidden = !xy;
      if (xy) { dot.style.left = xy[0] + 'px'; dot.style.top = xy[1] + 'px'; }
      if (state !== 'failed') note.textContent = state === 'loading' ? 'Loading the piste map…' : xy ? '' : 'You are not on this map.';
    };
    const broken = () => {
      state = 'failed'; pic.hidden = true; place();
      note.replaceChildren('The piste map did not load. ', Object.assign(mk('a', null, 'Open it'), { href: m.url, target: '_blank', rel: 'noopener noreferrer' }));
    };
    img.addEventListener('load', () => { if (img.naturalWidth !== m.w || img.naturalHeight !== m.h) return broken(); state = 'ok'; place(); });
    img.addEventListener('error', broken);
    img.src = m.url;

    const limits = () => { const fx = view.clientWidth / m.w, fy = view.clientHeight / m.h; return [Math.min(fx, fy), Math.max(2, fx, fy)]; };
    const apply = () => {
      const [lo, hi] = limits(), vw = view.clientWidth, vh = view.clientHeight;
      s = Math.min(hi, Math.max(lo, s));
      const w = m.w * s, ht = m.h * s;
      tx = w <= vw ? (vw - w) / 2 : Math.min(0, Math.max(vw - w, tx));
      ty = ht <= vh ? (vh - ht) / 2 : Math.min(0, Math.max(vh - ht, ty));
      pic.style.transform = `translate(${tx}px, ${ty}px) scale(${s})`;
      dot.style.setProperty('--s', String(1 / s));
    };
    const zoom = (f: number, x: number, y: number) => {
      const [lo, hi] = limits(), s0 = s;
      s = Math.min(hi, Math.max(lo, s * f));
      tx = x - (x - tx) * s / s0; ty = y - (y - ty) * s / s0;
      apply();
    };
    const fingers = new Map<number, { x: number; y: number }>();
    view.addEventListener('pointerdown', (e) => { view.setPointerCapture(e.pointerId); fingers.set(e.pointerId, { x: e.clientX, y: e.clientY }); });
    view.addEventListener('pointermove', (e) => {
      const p = fingers.get(e.pointerId);
      if (!p) return;
      const other = [...fingers.values()].find((q) => q !== p);
      if (!other) { tx += e.clientX - p.x; ty += e.clientY - p.y; apply(); }
      else {
        tx += (e.clientX - p.x) / 2; ty += (e.clientY - p.y) / 2;
        const d0 = Math.hypot(p.x - other.x, p.y - other.y), d1 = Math.hypot(e.clientX - other.x, e.clientY - other.y), r = view.getBoundingClientRect();
        zoom(d0 ? d1 / d0 : 1, (e.clientX + other.x) / 2 - r.left, (e.clientY + other.y) / 2 - r.top);
      }
      p.x = e.clientX; p.y = e.clientY;
    });
    const lift = (e: PointerEvent) => { fingers.delete(e.pointerId); };
    view.addEventListener('pointerup', lift); view.addEventListener('pointercancel', lift);
    view.addEventListener('wheel', (e) => { e.preventDefault(); const r = view.getBoundingClientRect(); zoom(Math.exp(-e.deltaY / 300), e.clientX - r.left, e.clientY - r.top); }, { passive: false });
    view.addEventListener('keydown', (e) => {
      const mv = ({ ArrowLeft: [80, 0], ArrowRight: [-80, 0], ArrowUp: [0, 80], ArrowDown: [0, -80] } as Record<string, number[]>)[e.key];
      if (mv) { tx += mv[0]; ty += mv[1]; apply(); }
      else if (e.key === '+' || e.key === '=' || e.key === '-') zoom(e.key === '-' ? .8 : 1.25, view.clientWidth / 2, view.clientHeight / 2);
      else return;
      e.preventDefault();
    });
    addEventListener('resize', apply);
    dialog.addEventListener('close', () => {
      removeEventListener('resize', apply); dialog.remove(); mapDialog = mapDot = null; mapLayer?.closed();
      if (mapBtn && !mapBtn.hidden) mapBtn.focus({ preventScroll: true });
    });
    document.body.append(dialog); dialog.showModal(); mapLayer?.open(); mapDot = place; place();
    const [, hi] = limits(), p = api?.here(), xy = p && onMap(m, p);
    s = Math.min(hi, Math.max(view.clientWidth / m.w, view.clientHeight / m.h));
    tx = view.clientWidth / 2 - (xy ? xy[0] : m.w / 2) * s; ty = view.clientHeight / 2 - (xy ? xy[1] : m.h / 2) * s;
    apply();
  }

  function updatePisteMap(p: LL) {
    if (!api) return;
    const c = api.areasAt(p, MARGIN);
    api.ask(c);
    mapAt = pickMap(maps, c.map((a) => a.id), p);
    if (mapAt && !mapBtn) {
      const b = mapBtn = Object.assign(mk('button', 'fab ski-map-btn'), { type: 'button', innerHTML: MAP_ICON });
      b.addEventListener('click', () => {
        if (!mapAt || mapDialog) return;
        const { id, m } = mapAt;
        if ('p' in m) openMap(api!.areas().find((a) => a.id === id)!, m); else window.open(m.url, '_blank', 'noopener,noreferrer');
      });
      document.body.append(b);
    }
    if (mapBtn) {
      const link = !!mapAt && !('p' in mapAt.m);
      mapBtn.hidden = !mapAt;
      attrs(mapBtn, { 'aria-label': link ? 'Piste map (opens in a new tab)' : 'Piste map', 'aria-haspopup': link ? null : 'dialog' });
    }
    mapDot?.();
  }

  const byColour = (t: Partial<Record<Difficulty, Tally>>) => {
    const out = new Map<string, Tally & { d: Difficulty }>();
    for (const d of DIFFICULTIES) {
      const x = t[d], o = x && out.get(RUN_NAMES[d]);
      if (!x) continue;
      if (o) { o.s += x.s; o.m += x.m; o.top = Math.max(o.top, x.top); } else out.set(RUN_NAMES[d], { ...x, d });
    }
    return out;
  };
  const skiFrom = (area: SkiArea, id: string, f: LL, to: LL) => {
    const r = skiRouteOptions(area, f, to, kmh(), busyOn ? waits(area, known.get(id) ?? null) : undefined).at(-1);
    return r && r.legs.some((l) => l.kind === 'piste') ? r.s : null;
  };

  mapLayer = ctx.layer('ski-map', { close: () => mapDialog?.close() });
  await activateSportArea<SkiArea, Route>(ctx, {
    id: 'ski', otherId: 'mtb', icon: SKIER, mainKind: 'piste', verb: 'Ski', byMode: 'on skis',
    panelLabel: 'Ski route', placeAction: 'Ski route', goPlace: 'Ski here', goLift: 'Ski to this lift',
    pressFrom: 'Start here', pressTo: 'Ski here', startHint: 'Now tap a restaurant or a lift, or hold a spot on the slopes.',
    welcomeText: 'runs and lifts are on the map.',
    noStartText: (loc, area) => loc ? `You are not in ${area}. Tap a lift or a restaurant there and choose Start, or hold a spot on its slopes.`
      : 'Turn on your location, or tap a lift or a restaurant and choose Start, or hold a spot on the slopes.',
    noWayText: (from) => `No way there on skis from ${from.title}.`,
    noStartTimeline: 'No start for it on the slopes.',
    noRouteTimeline: (from) => `No runs${busyOn ? ' or open lifts' : ''} lead there from ${from.title}.`,
    noAreaError: 'That place is not in a ski area.', loadError: 'The ski area could not be loaded. Check your connection.',
    downBufferS: 5 * 60, thereBufferS: 2 * 60, snapM: SNAP_M, liftNames: LIFT_NAMES,
    underRoute: ['ski-pistes', 'ski-lifts'],
    dimLayers: [
      ['ski-pistes', ['line-opacity'], 1], ['ski-lifts', ['line-opacity'], 1],
      ['ski-places', ['circle-opacity', 'circle-stroke-opacity'], 1],
      ['ski-line-names', ['text-opacity'], 1], ['ski-place-names', ['text-opacity'], 1],
    ],
    dimOverride: (id, _, k) => (id === 'ski-lifts' ? ['*', k, ['case', ['get', 'x'], .3, 1]] : undefined),
    layers: (dark) => buildSportLayers('ski', dark, runColor(dark), '#FF7241', [
      {
        id: 'ski-pistes', type: 'line', source: 'ski', minzoom: 10, filter: ['==', ['get', 't'], 'p'],
        layout: { 'line-cap': 'round', 'line-join': 'round' },
        paint: { 'line-color': runColor(dark), 'line-width': ['interpolate', ['linear'], ['zoom'], 10, 1.2, 15, 4] },
      },
      {
        id: 'ski-lifts', type: 'line', source: 'ski', minzoom: 10, filter: ['==', ['get', 't'], 'l'],
        paint: {
          'line-color': dark ? '#d1d1d6' : '#2c2c2e', 'line-opacity': ['case', ['get', 'x'], .3, 1],
          'line-width': ['interpolate', ['linear'], ['zoom'], 10, .8, 15, 2],
        },
      },
    ]),
    featuresOf: (id, a) => [
      ...a.pistes.map((p): GeoJSON.Feature => ({ type: 'Feature', properties: { t: 'p', d: p.d || '', n: p.n || p.r || '' }, geometry: { type: 'LineString', coordinates: p.c } })),
      ...a.lifts.map((l, i): GeoJSON.Feature => ({
        type: 'Feature',
        properties: { t: 'l', a: id, i, n: l.n || '', x: busyOn && isFresh(known.get(id)?.updated) && known.get(id)?.open[i] === false },
        geometry: { type: 'LineString', coordinates: l.c },
      })),
      ...a.places.map((p, i): GeoJSON.Feature => ({ type: 'Feature', properties: { t: 'h', a: id, i, n: p.n }, geometry: { type: 'Point', coordinates: p.c } })),
    ],
    routeLegD: (l) => (l.kind === 'piste' ? l.what || '' : ''),
    areasAt,
    placeSub: (p, a) => `${p.k === 'restaurant' ? 'Restaurant' : p.k === 'cafe' ? 'Café' : p.k === 'bar' || p.k === 'pub' ? 'Bar' : 'Snack bar'} · ${shortName(a.n)}`,
    liftExtra: (id, a, i) => (busyOn ? [busyLine(id, a, i)] : []),
    pressTarget: (list, loaded, p) => { const a = list[0], d = a && loaded.get(a.id); return a && d && onSlopes(d, p) ? a.id : null; },
    async beforePlan(near, begin) {
      planStatus = new Map();
      if (busyOn && begin) {
        await Promise.race([
          Promise.all(near.filter((a) => inBox(begin, a.b, MARGIN)).map((a) => liftStatus(a.id, api!.loaded.get(a.id)!).then((s) => planStatus.set(a.id, s)))),
          new Promise((r) => setTimeout(r, 3000)),
        ]);
      }
    },
    routeOptions: (area, f, to, down, id) => skiRouteOptions(area, f, to, kmh(), busyOn ? waits(area, planStatus.get(id) ?? known.get(id) ?? null) : undefined, down),
    optionDot: (r) => (r.legs.some((l) => l.kind === 'piste') ? r.hardest : r.legs.some((l) => l.kind === 'lift') ? 'lift' : 'walk'),
    hardestLabel: (r) => OPTION_NAMES[r.hardest],
    describeLeg: (l) => ({
      what: l.kind === 'lift' ? LIFT_NAMES[l.what || ''] || 'Lift' : l.kind === 'walk' ? 'On foot' : l.what ? RUN_NAMES[l.what as Difficulty] : 'Run',
      dot: l.kind === 'piste' ? l.what || 'unknown' : l.kind, meta: fmtMin(l.s),
    }),
    stepsExtra: () => (busyOn ? mk('p', 'ski-note', BUSY_NOTE) : null),
    emptyExtra: () => (busyOn ? mk('p', 'ski-note', BUSY_NOTE) : null),
    presets: () => SPEEDS.map(([v, name]) => ({ v: String(v), name, select: () => { kmhPick = ctx.storage.set('kmh', String(v)) ? null : String(v); } })),
    mineLabel: () => { const m = measuredKmh(history); return m ? `Mine, ${m} km/h measured` : null; },
    selectMine: () => { kmhPick = ctx.storage.set('kmh', 'mine') ? null : 'mine'; },
    pickedSpeed: () => {
      const m = measuredKmh(history), now = kmh();
      return savedKmh() === 'mine' && m ? 'mine' : String(SPEEDS.reduce((a, b) => (Math.abs(b[0] - now) < Math.abs(a[0] - now) ? b : a))[0]);
    },
    offSeason: (q) => ctx.isOn('mtb') && !skiSeason(askedAt(q, nowMs())),
    async thereStations(c, loaded, destLL, gone, pause) {
      const info = c[0], area = info && loaded.get(info.id);
      if (!info || !area || !onSlopes(area, destLL)) return [];
      const w = busyOn ? waits(area, known.get(info.id) ?? null) : undefined;
      const ranked = skiStations(area, destLL, { kmh: kmh(), max: 'freeride', waits: w }, 6), tops: { ll: LL; area: string; s: number }[] = [];
      for (const x of ranked) {
        if (gone() || tops.length === 3) break;
        const s = skiFrom(area, info.id, x.ll, destLL);
        if (s != null) tops.push({ ll: x.ll, area: info.id, s });
        await pause();
      }
      return tops;
    },
    timeFromStop: skiFrom,
    track: {
      id: 'skiTrack', title: 'Track my skiing speed',
      note: 'In a ski area, your location measures how fast you ski on each kind of run. Kept only on this device.',
      delLabel: 'Delete my ski history', delConfirm: 'Delete the skiing speeds measured on this device?',
      delDone: 'Ski history deleted.', sectionTitle: 'Your skiing', where: 'ski-track',
      onFix(area, fix) {
        const x = trackFix(tracker, area, fix);
        if (!x) return false;
        history = readHistory();
        addStretch(history, swissDate(fix.t), x);
        ctx.storage.set('history', JSON.stringify(history));
        return true;
      },
      resetTracker: () => { tracker.last = null; },
      renderTable: () => sportStatsTable('ski-stats', 'Average and top speed', Object.keys(history).sort(), (last, addRow) => {
        const all = byColour(tally(history)), day = byColour(tally(history, [last]));
        const cell = (t?: Tally) => h('td', null, t ? `${Math.round(t.m / t.s * 3.6)} km/h` : '–', ...(t ? [mk('small', null, `top ${Math.round(t.top)}`)] : []));
        for (const [name, t] of all) addRow(`ski-dot ${t.d}`, name, cell(day.get(name)), cell(t));
      }),
      paceNote: () => { const m = measuredKmh(history); return m ? `Your pace: ${m} km/h on a blue run. Pick “Mine” under a ski route to use it.` : null; },
      hasHistory: () => Object.keys(history).length > 0,
      onDelete() {
        history = {}; tracker.last = null; ctx.storage.remove('history');
        if (ctx.storage.get('kmh') === 'mine') ctx.storage.remove('kmh');
        if (kmhPick === 'mine') kmhPick = null;
      },
      onRefresh: () => { history = readHistory(); },
    },
    onViewAreas: (ids) => { if (busyOn && api) for (const id of ids) liftStatus(id, api.loaded.get(id)!); },
    onPosition: updatePisteMap,
    onAreaLoaded: () => { const p = api?.here(); if (p) updatePisteMap(p); },
    async onInit(c, a) {
      api = a;
      maps = await fetch(atUrl('ski/maps.json'), { cache: 'no-cache', signal: c.signal }).then((r) => (r.ok ? r.json() : {})).catch(() => ({}));
      busyOn = c.storage.get('busy') === '1';
      const busyRow = switchRow({ id: 'skiBusy', title: 'Lift busyness', note: 'Which lifts are open, and about how long the wait is (an estimate).', icon: { path: 'M12 3a9 9 0 1 0 0 18 9 9 0 1 0 0-18zM12 7v5l3 2', color: 'var(--navy)' } });
      const busyInput = busyRow.querySelector('input')!;
      busyInput.addEventListener('change', () => {
        busyOn = busyInput.checked;
        if (!busyOn) forgetStatus();
        c.storage.set('busy', busyOn ? '1' : '0');
        a.redrawAreas(); a.replan(false);
      });
      c.contribute('settings.parts', { where: 'ski', element: busyRow, render: () => { busyInput.checked = busyOn; } });
    },
    onDispose() {
      busyOn = false; forgetStatus();
      mapLayer = null; mapDialog?.close(); mapBtn?.remove(); mapBtn = mapAt = mapDot = api = null;
    },
  });
}
