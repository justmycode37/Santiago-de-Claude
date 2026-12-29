import { mk } from '../../dom.ts';
import { h, kBtn, nameSpan } from '../../app/sheet.ts';
import { nowMs } from '../../now.ts';
import { swissDate } from '../../swiss-time.ts';
import { attrs, switchRow, type ExtensionContext } from '../host.ts';
import type { Layer } from '../../layers.ts';
import {
  addStretch,
  askedAt,
  COMMON_LIFT_NAMES,
  distM,
  inBox,
  liftHours,
  measuredKmh,
  REACH_M,
  sanitize,
  skiSeason,
  SNAP_M,
  tally,
  trackFix,
  type History,
  type LngLat as LL,
  type Tally,
  type Tracker,
} from '../sport-core.ts';
import {
  activateSportArea,
  atUrl,
  buildSportLayers,
  CLOSE_ICON,
  fmtMin,
  liftTopEnd as makeLiftTopEnd,
  MARGIN,
  sportStatsTable,
  startWords as makeStartWords,
  statsCell,
  zoomW,
  type AreaInfo,
  type End,
  type SportApi,
  type SportSpeed,
} from '../sport-area.ts';
import {
  areasAt,
  DEFAULT_PREFS,
  DIFFICULTIES,
  estimateWait,
  isFresh,
  keepUntil,
  matchLifts,
  onMap,
  pickMap,
  RADAR_TTL,
  reportTime,
  resortsFor,
  skiRouteOptions,
  skiStations,
  STALE_MS,
  estimateWaits,
  type AreaMaps,
  type Difficulty,
  type MapLink,
  type PisteMap,
  type RadarLift,
  type RadarResort,
  type Route,
  type SkiArea,
} from './route.ts';
import { startDay, type LiftStatus as Status } from './day-sheet.ts';
const LIFT_NAMES: Record<string, string> = {
  ...COMMON_LIFT_NAMES,
  drag_lift: 'Drag lift',
  't-bar': 'T-bar',
  'j-bar': 'Drag lift',
  platter: 'Button lift',
  rope_tow: 'Rope tow',
  magic_carpet: 'Magic carpet',
};
const RUN_NAMES: Record<Difficulty, string> = {
  novice: 'Beginners’ run',
  easy: 'Blue run',
  intermediate: 'Red run',
  advanced: 'Black run',
  expert: 'Black run',
  freeride: 'Ski route',
};
const OPTION_NAMES: Record<Difficulty, string> = {
  novice: 'Blue runs',
  easy: 'Blue runs',
  intermediate: 'With red',
  advanced: 'With black',
  expert: 'With expert runs',
  freeride: 'With ski routes',
};
const PLACE_NAMES: Record<string, string> = { restaurant: 'Restaurant', cafe: 'Café', bar: 'Bar', pub: 'Bar' };
const PRESETS = [
  { kmh: 15, name: 'Relaxed' },
  { kmh: 25, name: 'Steady' },
  { kmh: 40, name: 'Fast' },
];
const SKIER =
  '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M3 20l6.5-10 3.5 5 2.5-3.5L21 20zM3 7l18-4"/></svg>';
const MAP_ICON =
  '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.3" ' +
  'stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M3 6.5l6-2.5 6 2.5 6-2.5v13.5l-6 2.5-6-2.5-6 2.5zM9 4v13.5M15 6.5V20"/></svg>';
const BUSY_NOTE = 'Lift waits are estimates. Lifts infosnow says are closed are left out.',
  RADAR = 'https://liftradar.eu/';
const runColor = (dark: boolean): maplibregl.ExpressionSpecification => [
  'match',
  ['coalesce', ['get', 'd'], ''],
  ['novice', 'easy'],
  '#2a6fdb',
  'intermediate',
  '#d8312b',
  ['advanced', 'expert'],
  dark ? '#eeeeee' : '#111111',
  'freeride',
  '#e8a200',
  dark ? '#9a9a9f' : '#7a7a80',
];
const onSlopes = (a: SkiArea, p: LL) =>
  [...a.lifts.flatMap((l) => [l.c[0], l.c.at(-1)!]), ...a.pistes.flatMap((x) => x.c)].some(
    (c) => distM(c, p) <= REACH_M,
  );
export const liftTopEnd = (id: string, l: { n?: string; k: string }, top: LL): End =>
  makeLiftTopEnd(id, LIFT_NAMES, l, top);
export const startWords = (end: End) => makeStartWords(end, 'ski');
export async function activate(ctx: ExtensionContext): Promise<void> {
  type Kept<T> = { until: number; p: Promise<T> };
  let api: SportApi<SkiArea> | null = null,
    busyOn = false,
    dayAsked = false,
    radarIndex: Kept<RadarResort[]> | null = null,
    planStatus = new Map<string, Status | null>();
  let maps: Record<string, AreaMaps> = {},
    mapAt: { id: string; m: PisteMap | MapLink } | null = null;
  let mapBtn: HTMLButtonElement | null = null,
    mapDialog: HTMLDialogElement | null = null,
    mapLayer: Layer | null = null,
    mapDot: (() => void) | null = null;
  const tracker: Tracker = { last: null },
    statusOf = new Map<string, Kept<Status | null>>(),
    known = new Map<string, Status>();
  const readHistory = (): History => {
    try {
      return sanitize(JSON.parse(ctx.storage.get('history') || '{}'));
    } catch {
      return {};
    }
  };
  let history: History = readHistory();
  const forgetStatus = () => ((radarIndex = null), statusOf.clear(), known.clear());
  const getJSON = (url: string) =>
    !busyOn && !dayAsked
      ? Promise.reject(new Error('Lift busyness is off'))
      : !url.startsWith(RADAR)
        ? Promise.reject(new Error(`not LiftRadar: ${url}`))
        : fetch(url, { signal: AbortSignal.timeout(8000) }).then((r) =>
            r.ok ? r.json() : Promise.reject(new Error(`${url}: HTTP ${r.status}`)),
          );
  const cached = <T>(slot: Kept<T> | null, load: (k: Kept<T>) => Promise<T>): Kept<T> => {
    if (slot && Date.now() < slot.until) return slot;
    const k: Kept<T> = { until: Infinity, p: null! };
    k.p = load(k).catch((e) => {
      k.until = keepUntil(Date.now(), null);
      throw e;
    });
    return k;
  };
  function liftStatus(id: string, a: SkiArea): Promise<Status | null> {
    const have = statusOf.get(id);
    if (have && Date.now() < have.until) return have.p;
    radarIndex = cached(radarIndex, async (ix) => {
      const j = await getJSON(RADAR + 'json/index.json');
      if (!Array.isArray(j?.resorts)) throw new Error('LiftRadar: no resorts');
      ix.until = Date.now() + RADAR_TTL;
      return j.resorts.filter(
        (r: RadarResort) => r?.location && typeof r.id === 'string' && typeof r.country === 'string',
      );
    });
    const kept = cached<Status | null>(null, async (k) => {
      const reads = await Promise.allSettled(
        resortsFor(id, a.b, await radarIndex!.p).map((r) =>
          getJSON(`${RADAR}json/${encodeURIComponent(r.country)}/${encodeURIComponent(r.id)}.json`).then((j) =>
            typeof j?.details === 'string' ? getJSON(new URL(j.details, RADAR).href) : null,
          ),
        ),
      );
      const failed = reads.some((r) => r.status === 'rejected');
      if (failed && reads.every((r) => r.status === 'rejected')) throw new Error('LiftRadar: no resort read');
      const details: { at: string; own: boolean; lifts: RadarLift[] }[] = reads.flatMap((r) =>
        r.status === 'fulfilled' && Array.isArray(r.value?.lifts) && isFresh(reportTime(r.value).at)
          ? [{ ...reportTime(r.value), lifts: r.value.lifts }]
          : [],
      );
      k.until = Math.min(
        keepUntil(
          Date.now(),
          details.map((d) => d.at),
        ),
        failed ? keepUntil(Date.now(), null) : Infinity,
      );
      if (!details.length) return null;
      const theirs = details.flatMap((d) =>
        d.lifts.filter((l) => typeof l?.name === 'string').map((l) => ({ ...l, at: Date.parse(d.at), own: d.own })),
      );
      const match = matchLifts(a.lifts, theirs),
        open = match.map((idx) =>
          idx < 0 ? null : theirs[idx].status === 'open' ? true : theirs[idx].status === 'closed' ? false : null,
        );
      return {
        open,
        at: match.map((idx) => theirs[idx]?.at ?? 0),
        own: match.map((idx) => theirs[idx]?.own ?? true),
        updated: details.map((d) => d.at).sort((x, y) => Date.parse(x) - Date.parse(y))[0],
      };
    });
    kept.p = kept.p
      .catch(() => null)
      .then((s) => {
        if (statusOf.get(id) !== kept) return s;
        const had = known.delete(id);
        if (s) {
          known.set(id, s);
          setTimeout(
            () => {
              if (known.get(id) === s && busyOn) api?.redrawAreas();
            },
            Date.parse(s.updated) + STALE_MS - Date.now(),
          );
        }
        if ((s || had) && busyOn) api?.redrawAreas();
        return s;
      });
    return statusOf.set(id, kept).get(id)!.p;
  }
  const waits = (a: SkiArea, s: Status | null, now = new Date(nowMs())) =>
    estimateWaits(
      a.lifts.map((l) => l.k),
      now,
    ).map((m, i) => (s?.open[i] === false ? Infinity : (m || 2) * 60));
  const asOf = (t: number) =>
    Number.isNaN(t)
      ? ''
      : new Date(t).toLocaleString(undefined, {
          timeZone: 'Europe/Zurich',
          hour: '2-digit',
          minute: '2-digit',
          ...(swissDate(t) === swissDate(Date.now()) ? {} : { day: 'numeric', month: 'short' }),
        });
  function busyLine(id: string, a: SkiArea, i: number) {
    const line = attrs(mk('p', 'ski-busy', 'Checking whether it is open…'), { 'aria-live': 'polite' });
    liftStatus(id, a).then((s) => {
      const open = s?.open[i] ?? null,
        wait = estimateWait(a.lifts[i].k, new Date(nowMs())),
        t = s && asOf(s.at[i]);
      const detail = a.lifts[i].j
        ? 'no second wait: it goes on from the piece below'
        : wait
          ? `about ${wait} min wait (estimate)`
          : open
            ? ''
            : 'outside the usual opening hours';
      const text = open === false ? 'Closed' : [open ? 'Open' : '', detail].filter(Boolean).join(' · ');
      line.textContent = text[0].toUpperCase() + text.slice(1);
      if (s && open !== null)
        line.append(' ', mk('small', null, `infosnow via LiftRadar${t ? ` · ${s.own[i] ? '' : 'read '}${t}` : ''}`));
    });
    return line;
  }
  function openMap(a: AreaInfo, m: PisteMap) {
    const mapName = Object.assign(h('h2', 'sr-only', 'Piste map', ', ', nameSpan(a.n)), { id: 'skiMapName' });
    const imgSaid = Object.assign(h('span', null, 'The piste map of ', nameSpan(a.n), ', from its lift company'), {
      id: 'skiMapPicName',
      hidden: true,
    });
    const img = attrs(
      Object.assign(mk('img'), { width: m.w, height: m.h, draggable: false, referrerPolicy: 'no-referrer' }),
      { 'aria-labelledby': imgSaid.id },
    );
    const dot = attrs(mk('div', 'ski-map-dot'), { role: 'img', 'aria-label': 'You are here' }),
      pic = h('div', 'ski-map-pic', img, dot);
    pic.style.cssText = `width:${m.w}px;height:${m.h}px`;
    const view = attrs(Object.assign(h('div', 'ski-map-view', pic), { tabIndex: 0 }), {
      role: 'group',
      'aria-label': 'The map: arrow keys move it, + and − zoom',
    });
    const note = attrs(mk('p', 'ski-map-note'), { role: 'status' }),
      close = Object.assign(
        kBtn('fab ski-map-close', 'Close', () => dialog.close()),
        { innerHTML: CLOSE_ICON },
      );
    const dialog = (mapDialog = attrs(h('dialog', 'ski-map', mapName, view, close, note, imgSaid), {
      'aria-labelledby': mapName.id,
    }));
    let state: 'loading' | 'ok' | 'failed' = 'loading',
      s = 1,
      tx = 0,
      ty = 0;
    const place = () => {
      const p = api?.here(),
        xy = state === 'ok' && p ? onMap(m, p) : null;
      dot.hidden = !xy;
      if (xy) dot.style.cssText = `left:${xy[0]}px;top:${xy[1]}px;--s:${1 / s}`;
      if (state !== 'failed')
        note.textContent = state === 'loading' ? 'Loading the piste map…' : xy ? '' : 'You are not on this map.';
    };
    const broken = () => (
      ([state, pic.hidden] = ['failed', true]),
      place(),
      note.replaceChildren(
        'The piste map did not load. ',
        Object.assign(mk('a', null, 'Open it'), { href: m.url, target: '_blank', rel: 'noopener noreferrer' }),
      )
    );
    img.addEventListener('load', () =>
      img.naturalWidth !== m.w || img.naturalHeight !== m.h ? broken() : ((state = 'ok'), place()),
    );
    img.addEventListener('error', broken);
    img.src = m.url;
    const limits = () => [
      Math.min(view.clientWidth / m.w, view.clientHeight / m.h),
      Math.max(2, view.clientWidth / m.w, view.clientHeight / m.h),
    ];
    const clamp = (v: number, box: number, size: number) =>
      size <= box ? (box - size) / 2 : Math.min(0, Math.max(box - size, v));
    const apply = () => {
      const [lo, hi] = limits();
      s = Math.min(hi, Math.max(lo, s));
      [tx, ty] = [clamp(tx, view.clientWidth, m.w * s), clamp(ty, view.clientHeight, m.h * s)];
      pic.style.transform = `translate(${tx}px, ${ty}px) scale(${s})`;
      dot.style.setProperty('--s', String(1 / s));
    };
    const zoom = (f: number, x: number, y: number) => {
      const [lo, hi] = limits(),
        s0 = s;
      s = Math.min(hi, Math.max(lo, s * f));
      [tx, ty] = [x - ((x - tx) * s) / s0, y - ((y - ty) * s) / s0];
      apply();
    };
    const fingers = new Map<number, { x: number; y: number }>();
    view.addEventListener(
      'pointerdown',
      (e) => (view.setPointerCapture(e.pointerId), fingers.set(e.pointerId, { x: e.clientX, y: e.clientY })),
    );
    view.addEventListener('pointermove', (e) => {
      const p = fingers.get(e.pointerId);
      if (!p) return;
      const other = [...fingers.values()].find((q) => q !== p),
        k = other ? 2 : 1;
      [tx, ty] = [tx + (e.clientX - p.x) / k, ty + (e.clientY - p.y) / k];
      if (other) {
        const d0 = Math.hypot(p.x - other.x, p.y - other.y),
          d1 = Math.hypot(e.clientX - other.x, e.clientY - other.y),
          r = view.getBoundingClientRect();
        zoom(d0 ? d1 / d0 : 1, (e.clientX + other.x) / 2 - r.left, (e.clientY + other.y) / 2 - r.top);
      } else apply();
      Object.assign(p, { x: e.clientX, y: e.clientY });
    });
    for (const ev of ['pointerup', 'pointercancel'] as const)
      view.addEventListener(ev, (e) => void fingers.delete(e.pointerId));
    view.addEventListener(
      'wheel',
      (e) => {
        e.preventDefault();
        const r = view.getBoundingClientRect();
        zoom(Math.exp(-e.deltaY / 300), e.clientX - r.left, e.clientY - r.top);
      },
      { passive: false },
    );
    view.addEventListener('keydown', (e) => {
      const mv = (
        { ArrowLeft: [80, 0], ArrowRight: [-80, 0], ArrowUp: [0, 80], ArrowDown: [0, -80] } as Record<string, number[]>
      )[e.key];
      if (mv) ([tx, ty] = [tx + mv[0], ty + mv[1]]), apply();
      else if (e.key === '+' || e.key === '=' || e.key === '-')
        zoom(e.key === '-' ? 0.8 : 1.25, view.clientWidth / 2, view.clientHeight / 2);
      else return;
      e.preventDefault();
    });
    addEventListener('resize', apply);
    dialog.addEventListener('close', () => {
      removeEventListener('resize', apply);
      dialog.remove();
      mapDialog = mapDot = null;
      mapLayer?.closed();
      if (mapBtn && !mapBtn.hidden) mapBtn.focus({ preventScroll: true });
    });
    document.body.append(dialog);
    dialog.showModal();
    mapLayer?.open();
    mapDot = place;
    place();
    const [, hi] = limits(),
      p = api?.here(),
      xy = p && onMap(m, p);
    s = Math.min(hi, Math.max(view.clientWidth / m.w, view.clientHeight / m.h));
    [tx, ty] = [view.clientWidth / 2 - (xy ? xy[0] : m.w / 2) * s, view.clientHeight / 2 - (xy ? xy[1] : m.h / 2) * s];
    apply();
  }
  function updatePisteMap(p: LL) {
    if (!api) return;
    const c = api.areasAt(p, MARGIN);
    api.ask(c);
    mapAt = pickMap(
      maps,
      c.map((a) => a.id),
      p,
    );
    if (mapAt && !mapBtn) {
      mapBtn = Object.assign(
        kBtn('fab ski-map-btn', null, () => {
          if (!mapAt || mapDialog) return;
          const { id, m } = mapAt;
          if ('p' in m) openMap(api!.areas().find((a) => a.id === id)!, m);
          else window.open(m.url, '_blank', 'noopener,noreferrer');
        }),
        { innerHTML: MAP_ICON },
      );
      document.body.append(mapBtn);
    }
    if (mapBtn) {
      const link = !!mapAt && !('p' in mapAt.m);
      mapBtn.hidden = !mapAt;
      attrs(mapBtn, {
        'aria-label': link ? 'Piste map (opens in a new tab)' : 'Piste map',
        'aria-haspopup': link ? null : 'dialog',
      });
    }
    mapDot?.();
  }
  const byColour = (t: Partial<Record<Difficulty, Tally>>) => {
    const out = new Map<string, Tally & { d: Difficulty }>();
    for (const d of DIFFICULTIES) {
      const x = t[d],
        o = x && out.get(RUN_NAMES[d]);
      if (x)
        o
          ? Object.assign(o, { s: o.s + x.s, m: o.m + x.m, top: Math.max(o.top, x.top) })
          : out.set(RUN_NAMES[d], { ...x, d });
    }
    return out;
  };
  const skiFrom = (area: SkiArea, id: string, f: LL, to: LL, sp: SportSpeed) =>
    ((r) => (r && r.legs.some((l) => l.kind === 'piste') ? r.s : null))(
      skiRouteOptions(area, f, to, sp.kmh, busyOn ? waits(area, known.get(id) ?? null) : undefined).at(-1),
    );
  const busyNote = () => (busyOn ? mk('p', 'ski-note', BUSY_NOTE) : null);
  mapLayer = ctx.layer('ski-map', { close: () => mapDialog?.close() });
  await activateSportArea<SkiArea, Route>(ctx, {
    id: 'ski',
    icon: SKIER,
    snapM: SNAP_M,
    liftNames: LIFT_NAMES,
    mainLayersIds: ['ski-pistes'],
    dimLines: [['ski-pistes', 1]],
    noRoutePrefix: () => `No runs${busyOn ? ' or open lifts' : ''} lead there from `,
    dimOverride: (id, _, k) => (id === 'ski-lifts' ? ['*', k, ['case', ['get', 'x'], 0.3, 1]] : undefined),
    layers: (dark) =>
      buildSportLayers(
        'ski',
        dark,
        runColor(dark),
        '#FF7241',
        [
          {
            id: 'ski-pistes',
            type: 'line',
            source: 'ski',
            minzoom: 10,
            filter: ['==', ['get', 't'], 'p'],
            layout: { 'line-cap': 'round', 'line-join': 'round' },
            paint: { 'line-color': runColor(dark), 'line-width': zoomW(10, 1.2, 15, 4) },
          },
        ],
        ['case', ['get', 'x'], 0.3, 1],
      ),
    mainFeatures: (a) =>
      a.pistes.map(
        (p): GeoJSON.Feature => ({
          type: 'Feature',
          properties: { t: 'p', d: p.d || '', n: p.n || p.r || '' },
          geometry: { type: 'LineString', coordinates: p.c },
        }),
      ),
    liftClosed: (id, i) => busyOn && isFresh(known.get(id)?.updated) && known.get(id)?.open[i] === false,
    routeLegD: (l) => (l.kind === 'piste' ? l.what || '' : ''),
    areasAt,
    placeKind: (p) => PLACE_NAMES[p.k] || 'Snack bar',
    liftExtra: (id, a, i) => (busyOn ? [busyLine(id, a, i)] : []),
    pressTarget: (list, loaded, p) =>
      list[0] && loaded.get(list[0].id) && onSlopes(loaded.get(list[0].id)!, p) ? list[0].id : null,
    async beforePlan(near, begin) {
      planStatus = new Map();
      if (busyOn && begin)
        await Promise.race([
          Promise.all(
            near
              .filter((a) => inBox(begin, a.b, MARGIN))
              .map((a) => liftStatus(a.id, api!.loaded.get(a.id)!).then((s) => planStatus.set(a.id, s))),
          ),
          new Promise((r) => setTimeout(r, 3000)),
        ]);
    },
    routeOptions: (area, f, to, down, id, sp) =>
      skiRouteOptions(
        area,
        f,
        to,
        sp.kmh,
        busyOn ? waits(area, planStatus.get(id) ?? known.get(id) ?? null) : undefined,
        down,
      ),
    hardestDot: (r) => r.hardest,
    hardestLabel: (r) => OPTION_NAMES[r.hardest],
    describeMain: (l) => ({
      what: l.what ? RUN_NAMES[l.what as Difficulty] : 'Run',
      dot: l.what || 'unknown',
      meta: fmtMin(l.s),
    }),
    stepsExtra: busyNote,
    emptyExtra: busyNote,
    presets: PRESETS,
    defaultSpeed: DEFAULT_PREFS,
    maxKmh: 80,
    measured: () => ((m) => (m ? { kmh: m, label: `Mine, ${m} km/h measured` } : null))(measuredKmh(history)),
    offSeason: (q) => ctx.isOn('mtb') && !skiSeason(askedAt(q, nowMs())),
    openAt: liftHours,
    closedNote: () => (liftHours(nowMs()) ? null : mk('p', 'ski-note', 'Lifts are usually closed now.')),
    async thereStations(c, loaded, destLL, gone, pause, sp) {
      const info = c[0],
        area = info && loaded.get(info.id);
      if (!info || !area || !onSlopes(area, destLL)) return [];
      const w = busyOn ? waits(area, known.get(info.id) ?? null) : undefined;
      const tops: { ll: LL; area: string; s: number }[] = [];
      for (const x of skiStations(area, destLL, { kmh: sp.kmh, max: 'freeride', waits: w }, 6)) {
        if (gone() || tops.length === 3) break;
        const s = skiFrom(area, info.id, x.ll, destLL, sp);
        if (s != null) tops.push({ ll: x.ll, area: info.id, s });
        await pause();
      }
      return tops;
    },
    timeFromStop: skiFrom,
    track: {
      title: 'Track my skiing speed',
      sectionTitle: 'Your skiing',
      note: 'In a ski area, your location measures how fast you ski on each kind of run. Kept only on this device.',
      delConfirm: 'Delete the skiing speeds measured on this device?',
      onFix(area, fix) {
        const x = trackFix(tracker, area, fix);
        if (!x) return false;
        addStretch((history = readHistory()), swissDate(fix.t), x);
        ctx.storage.set('history', JSON.stringify(history));
        return true;
      },
      resetTracker: () => {
        tracker.last = null;
      },
      renderTable: () =>
        sportStatsTable('ski-stats', 'Average and top speed', Object.keys(history).sort(), (last, addRow) => {
          const all = byColour(tally(history)),
            day = byColour(tally(history, [last]));
          const pair = (t?: Tally): [string, string] | null =>
            t ? [`${Math.round((t.m / t.s) * 3.6)} km/h`, `top ${Math.round(t.top)}`] : null;
          for (const [name, t] of all)
            addRow(`ski-dot ${t.d}`, name, statsCell(pair(day.get(name))), statsCell(pair(t)));
        }),
      paceNote: () =>
        ((m) => (m ? `Your pace: ${m} km/h on a blue run. Pick “Mine” under a ski route to use it.` : null))(
          measuredKmh(history),
        ),
      hasHistory: () => Object.keys(history).length > 0,
      onDelete: () => (([history, tracker.last] = [{}, null]), ctx.storage.remove('history')),
      onRefresh: () => {
        history = readHistory();
      },
    },
    onViewAreas: (ids) => {
      if (busyOn && api) for (const id of ids) liftStatus(id, api.loaded.get(id)!);
    },
    onPosition: updatePisteMap,
    onAreaLoaded: () => {
      if (api?.here()) updatePisteMap(api.here()!);
    },
    async onInit(c, a) {
      api = a;
      busyOn = c.storage.get('busy') === '1'; // (before the sheet: a reload opens it at once)
      startDay(c, {
        areas: a.areas,
        load: a.load,
        busy: () => busyOn,
        liftNames: LIFT_NAMES,
        status: (id, area) => ((dayAsked = true), liftStatus(id, area)),
      });
      const readMaps = (): Promise<void> =>
        fetch(atUrl('ski/maps.json'), { cache: 'no-cache', signal: c.signal })
          .then((r) => (r.ok ? r.json() : {}))
          .then(
            (m) => {
              maps = m;
            },
            () =>
              c.listen(
                window,
                'online',
                () =>
                  void readMaps().then(() => {
                    const p = api?.here();
                    if (p) updatePisteMap(p);
                  }),
                { once: true },
              ),
          );
      await readMaps();
      const busyRow = switchRow({
        id: 'skiBusy',
        title: 'Lift busyness',
        note: 'Which lifts are open, and about how long the wait is (an estimate).',
        icon: { path: 'M12 3a9 9 0 1 0 0 18 9 9 0 1 0 0-18zM12 7v5l3 2', color: 'var(--navy)' },
      });
      const busyInput = busyRow.querySelector('input')!;
      busyInput.addEventListener('change', () => {
        if (!(busyOn = busyInput.checked)) (dayAsked = false), forgetStatus();
        c.storage.set('busy', busyOn ? '1' : '0');
        a.redrawAreas();
        a.replan(false);
      });
      c.contribute('settings.parts', {
        where: 'ski',
        element: busyRow,
        render: () => {
          busyInput.checked = busyOn;
        },
      });
    },
    onDispose: () => (
      (busyOn = dayAsked = false),
      forgetStatus(),
      mapDialog?.close(),
      mapBtn?.remove(),
      (mapLayer = mapBtn = mapAt = mapDot = api = null)
    ),
  });
}
