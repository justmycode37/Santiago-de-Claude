import { load } from '../lazy.ts';
import { isRailLayout } from '../station-layout.ts';
import { readStation } from '../station-data.ts';
import { KANTE, type KanteAsk } from '../engine.ts';
import { Stairs, coord, type PlaceRefSchema } from '../kante-api.ts';
import { routed } from '../engine-walk.ts';
import {
  StationRoute,
  loadRailLayout,
  stationJourneyRoute,
  type StationRouteEndpoint,
  type StationRoutePrefs,
} from '../station-route.ts';
import type { SolidChange, SolidView } from '../station3d-solid.ts';
import type { TrainCoach } from '../train-formation.ts';
declare global {
  var SOLID: SolidView | undefined;
}
type ElemMap = {
  view: HTMLElement;
  title: HTMLElement;
  journey: HTMLSelectElement;
  sum: HTMLElement;
  floors: HTMLElement;
  stepText: HTMLElement;
  stepMeta: HTMLElement;
  attrib: HTMLElement;
  fail: HTMLElement;
  prev: HTMLButtonElement;
  next: HTMLButtonElement;
  play: HTMLButtonElement;
  pov: HTMLButtonElement;
  wholeBtn: HTMLButtonElement;
  stretch: HTMLButtonElement;
};
type SolidPreset = [label: string, from: string, to: string, prefs: string];
const $ = <K extends keyof ElemMap>(id: K) => document.getElementById(id) as ElemMap[K];
const fail = (title: string, text: string, e: unknown): never => {
  [$('fail').querySelector('h2')!.textContent, $('fail').querySelector('p')!.textContent, $('fail').hidden] = [
    title,
    text,
    false,
  ];
  throw e;
};
const q = new URLSearchParams(location.search),
  metres = (z: number) => `${z < 0 ? '−' : ''}${Math.abs(z)} m`;
const tag = (l: number) => (l > 0 ? '+' : l < 0 ? '−' : '') + Math.abs(l),
  whole = (l: number) => Math.sign(l) * Math.round(Math.abs(l));
const key = new URLSearchParams(location.search).get('key') || 'zurich';
async function loadData() {
  if (isRailLayout(key)) return loadRailLayout(key);
  if (!/^[a-z0-9_-]+$/i.test(key)) throw new Error('Invalid station key');
  await Promise.all([
    readStation(key, 'model', `stations3d/${key}.js`),
    readStation(key, 'solid', `stations3d/${key}.solid.js`),
  ]);
}
const [{ open }] = await Promise.all([
  load(import.meta.url, () => import('../station3d-solid.ts')).catch((e) =>
    fail('The 3D view didn’t load', 'Check your connection, then try again.', e),
  ),
  loadData().catch((e) =>
    fail('No 3D model for this station', 'Its plan did not load. Check your connection, then try again.', e),
  ),
]);
const model = window.STATION3D![key],
  solid = window.STATION3D_SOLID![key];
const end1 = (t: string): StationRouteEndpoint | null => {
  const [k, a = '', b = ''] = t.split(':'),
    rest = t.slice(k.length + 1);
  if (k === 'stop')
    return (([ref = '', sector]) => ({ stop: sector ? { uic: a, ref, sector } : { uic: a, ref } }))(b.split('@'));
  if (k === 'entrance') return { entrance: rest };
  if (k === 'node') return { node: +a };
  const n = k === 'll' ? rest.split(',').map(Number) : [];
  return n.length >= 2 && n.every(isFinite) ? { ll: [n[0], n[1]], ...(n.length > 2 ? { level: n[2] } : {}) } : null;
};
const end = (t: string): StationRouteEndpoint | null =>
  !t
    ? null
    : !t.includes(';')
      ? end1(t)
      : ((ps) => (ps.every(Boolean) ? Object.assign({}, ...ps) : null))(t.split(';').map(end1));
const prefsOf = (s?: string): StationRoutePrefs =>
  Object.fromEntries(
    (s || '')
      .split(',')
      .filter(Boolean)
      .map((p) =>
        ((i) =>
          ((k, v) => [k, i < 0 ? true : k === 'date' ? v : Number.isFinite(+v) ? +v : v])(
            i < 0 ? p : p.slice(0, i),
            i < 0 ? '' : p.slice(i + 1),
          ))(p.indexOf(':')),
      ),
  );
const PRESETS: Record<string, SolidPreset[] | undefined> = {
  zurich: [
    ['Bahnhofplatz → platform 32 (Löwenstrasse, −5)', 'entrance:Bahnhofplatz', 'stop:8503000:32', ''],
    ['Platform 7 → platform 43 (Museumstrasse, −4)', 'stop:8503000:7', 'stop:8503000:43', ''],
    ['SZU platform 21 → platform 7', 'stop:8503088:21', 'stop:8503000:7', ''],
    ['Platform 43 → SZU platform 22, step-free', 'stop:8503000:43', 'stop:8503088:22', 'stepFree'],
    ['Platform 33 → platform 16, step-free', 'stop:8503000:33', 'stop:8503000:16', 'stepFree'],
    ['Platform 44 → tram at Bahnhofquai', 'stop:8503000:44', 'stop:8587349:', ''],
    ['Platform 31 → Sihlpost tram', 'stop:8503000:31', 'stop:8591367:', ''],
  ],
  bern: [
    ['Bahnhofplatz → RBS platform 23 (−2)', 'entrance:Bahnhofplatz (main hall)', 'stop:8507000:23', ''],
    ['Platform 7 → bus terminal on the Welle', 'stop:8507000:7', 'stop:8507785:U', ''],
  ],
};
const presets = PRESETS[key]?.slice() || [],
  platforms = solid.labels.filter((l) => l.kind === 'platform');
if (model.layoutNote && platforms.length > 1)
  ((first, last) =>
    last &&
    presets.push([
      `Platform ${first.text} → platform ${last.text}`,
      `stop:${model.uics[0]}:${first.text}`,
      `stop:${model.uics[0]}:${last.text}`,
      '',
    ]))(
    platforms[0],
    platforms.findLast((p) => p.text !== platforms[0].text),
  );
const initial: SolidPreset | undefined =
  q.get('from') && q.get('to') ? ['Your journey', q.get('from')!, q.get('to')!, q.get('prefs') || ''] : presets[0];
const opts = [...(initial && !presets.includes(initial) ? [initial] : []), ...presets];
$('journey').replaceChildren(
  ...opts.map((p, i) => new Option(p[0], String(i))),
  new Option('Explore the station', 'x'),
);
[$('title').textContent, $('attrib').textContent] = [
  model.name,
  [...new Set([...(model.attribution || []), ...(solid.attribution || [])])].join(' · '),
];
let selection = 0,
  layoutStatus = '';
const view: SolidView = await open({
  mount: $('view'),
  key,
  from: initial && end(initial[1]),
  to: initial && end(initial[2]),
  prefs: prefsOf(initial?.[3]),
  onChange: sync,
}).catch((e) =>
  fail(
    '3D isn’t available here',
    'This browser or device can’t draw 3D graphics. The walking route is still in the app.',
    e,
  ),
);
// (the floor names come from OpenStreetMap: set as properties, never as markup)
const floorButton = (l: string, title: string, text: string) => {
  const b = Object.assign(document.createElement('button'), { title, textContent: text });
  b.dataset.l = l;
  return b;
};
$('floors').replaceChildren(
  ...view.levels
    .slice()
    .reverse()
    .map((l) => floorButton(String(l.id), l.name, tag(l.id))),
  document.createElement('hr'),
  floorButton('all', 'Whole building', '⌂'),
);
$('floors').onclick = (e) =>
  ((b) => b && (b.dataset.l === 'all' ? view.whole() : view.floor(+b.dataset.l!)))(
    (e.target as HTMLElement).closest('button'),
  );
const layoutPlace = (ep: StationRouteEndpoint | null): KanteAsk<typeof PlaceRefSchema> | null =>
  ((label) =>
    ((ll) => (ll ? { pos: coord(ll), exact: true } : null))(
      ep?.ll || (label && StationRoute.toLngLat(model, [label.x, label.y])),
    ))(ep?.stop?.uic === model.uics[0] && platforms.find((p) => p.text === ep.stop?.ref));
async function selectJourney() {
  const req = ++selection,
    v = $('journey').value;
  layoutStatus = '';
  if (v === 'x') return void view.plan(null, null);
  const p = opts[+v],
    from = end(p[1]),
    to = end(p[2]),
    prefs = prefsOf(p[3]);
  if (!model.layoutNote) return void view.plan(from, to, prefs);
  layoutStatus = 'Finding the walking route…';
  view.plan(null, null);
  const a = layoutPlace(from),
    b = layoutPlace(to);
  let route = null,
    err = false;
  try {
    const walk =
      a && b
        ? routed(
            await KANTE.walk(
              {
                from: a,
                to: b,
                options: {
                  stairs: prefs.stepFree ? Stairs.NEVER : prefs.fewerStairs ? Stairs.AVOID : Stairs.OK,
                  wheelchair: !!prefs.wheelchair,
                  escalators: !prefs.noEscalators,
                  walkSpeed: prefs.walkKmh && prefs.walkKmh / 3.6,
                },
              },
              presets.includes(p),
            ),
          )
        : null;
    if (walk) route = stationJourneyRoute(model, { walks: [walk], boarding: true });
  } catch {
    err = true;
  }
  if (req !== selection) return;
  layoutStatus = err
    ? 'The walking route could not be loaded.'
    : route
      ? ''
      : 'No mapped walking path between these points.';
  view.plan(null, null, null, route);
}
$('journey').onchange = selectJourney;
(
  [
    ['prev', () => view.prev()],
    ['next', () => view.route && view.next()],
    ['wholeBtn', () => view.whole()],
    ['play', () => (view.playing ? view.pause() : view.play())],
    [
      'pov',
      () => {
        view.pov(!view.povOn);
        if (view.povOn) view.play();
      },
    ],
    [
      'stretch',
      () => {
        const s = view.stretch > 1.5 ? 1 : 2.2;
        view.setStretch(s);
        $('stretch').textContent = `↕ ${s}×`;
      },
    ],
  ] as [keyof ElemMap, () => void][]
).forEach(([id, fn]) => {
  $(id).onclick = fn;
});
function sync({ route, step, focusLevel, playing, pov }: SolidChange) {
  $('pov').setAttribute('aria-pressed', String(!!pov));
  $('pov').classList.toggle('on', !!pov);
  [$('pov').disabled, $('play').disabled, $('play').textContent] = [
    !route || !!route.same,
    !route || !!route.same,
    playing ? '❚❚' : '▶',
  ];
  $('play').setAttribute('aria-label', playing ? 'Pause' : 'Play the way');
  const used = new Set(route ? route.points.map((p) => Math.round(p[2])) : []),
    lvls = solid.levels;
  $('floors')
    .querySelectorAll<HTMLButtonElement>('button[data-l]')
    .forEach(
      (b) => (
        b.classList.toggle('used', used.has(+b.dataset.l!)),
        b.classList.toggle('on', b.dataset.l === 'all' ? step < 0 && focusLevel == null : focusLevel === +b.dataset.l!)
      ),
    );
  const lvName = (id: number) => `Level ${tag(id)}: ${lvls.find((l) => l.id === id)?.name || ''}`;
  if (!route)
    return void ([
      $('sum').textContent,
      $('stepText').textContent,
      $('prev').disabled,
      $('next').disabled,
      $('stepMeta').textContent,
    ] = [
      'Explore: pick a floor, drag to turn, pinch to zoom',
      focusLevel != null ? lvName(focusLevel) : model.name,
      true,
      true,
      (model.layoutNote && [layoutStatus, model.layoutNote].filter(Boolean).join(' · ')) ||
        (opts.length && $('journey').value !== 'x' ? 'No way found for this journey. ' : '') +
          `${lvls.length} levels, from ${metres(lvls[0].z)} to ${metres(lvls.at(-1)!.z)}`,
    ]);
  if (focusLevel != null)
    return void ([
      $('stepText').textContent,
      $('next').textContent,
      $('prev').disabled,
      $('next').disabled,
      $('stepMeta').textContent,
    ] = [
      lvName(focusLevel),
      'Start ›',
      true,
      false,
      `${metres(lvls.find((l) => l.id === focusLevel)?.z ?? 0)} · the floors above it are lifted away (their outlines stay). ⌂ shows the whole building.`,
    ]);
  const changes = route.steps.filter(
    (s) => s.kind !== 'walk' && s.kind !== 'arrive' && whole(s.toLevel) !== whole(s.level),
  );
  const mins = Math.max(1, Math.round(route.seconds / 60)),
    lv = (l: number) => tag(whole(l)),
    nCh = changes.length,
    s = step >= 0 ? route.steps[step] : null;
  const toLv = s && whole(s.toLevel) !== whole(s.level) ? ' → ' + lv(s.toLevel) : '';
  const chText = changes
    .map(
      (c) =>
        `${c.kind === 'elevator' ? 'Lift' : c.kind[0].toUpperCase() + c.kind.slice(1)} ${c.dir === 'down' ? '↓' : '↑'} ${lv(c.toLevel)}`,
    )
    .join('  ·  ');
  [
    $('sum').textContent,
    $('prev').disabled,
    $('next').disabled,
    $('next').textContent,
    $('stepText').textContent,
    $('stepMeta').textContent,
  ] = [
    `${Math.round(route.length)} m · ${mins} min · ${nCh} change${nCh === 1 ? '' : 's'} of floor${route.notice ? ' · ' + route.notice : ''}`,
    step <= 0,
    step >= route.steps.length - 1,
    s ? 'Next ›' : 'Start ›',
    s ? s.text : chText || (model.layoutNote ? 'Station walk' : 'All on one floor'),
    s
      ? `Step ${step + 1} of ${route.steps.length} · level ${lv(s.level)}${toLv}${s.len ? ' · ' + Math.round(s.len) + ' m' : ''}`
      : 'The whole way. Next › goes step by step.',
  ];
}
sync({ route: view.route, step: -1, focusLevel: null });
window.SOLID = view;
if (model.layoutNote && initial) await selectJourney();
if (q.get('train')) {
  const stopEnd = view.route?.toStop,
    ref = q.get('ref') || stopEnd?.ref || '',
    demo = q.get('train') === 'demo';
  const secs = [...new Set((model.sectors || []).filter((s) => String(s.ref) === ref).map((s) => s.name))].sort(),
    mid = secs[Math.floor(secs.length / 2)];
  const kinds: [TrainCoach['kind'], TrainCoach['cls']][] = [
    ['loco', null],
    ['coach', 1],
    ['coach', 1],
    ['restaurant', 1],
    ...Array<[TrainCoach['kind'], TrainCoach['cls']]>(6).fill(['coach', 2]),
  ];
  const coaches: TrainCoach[] = kinds.map(([kind, cls], i) => ({
    pos: i + 1,
    number: kind === 'loco' ? null : i + 1,
    sectors: secs.length ? [secs[Math.min(secs.length - 1, Math.floor((i * secs.length) / kinds.length))]] : [],
    cls,
    kind,
    len: kind === 'loco' ? 18.5 : 26.8,
    closed: false,
    declassed: false,
    wheelchair: i === 9,
    bike: i === 8,
    stroller: false,
    family: i === 7,
    business: i === 2,
    lowFloor: i === 9,
    goesTo: null,
    reaches: null,
    id: 'demo' + i,
  }));
  view.setTrain({
    role: 'board',
    kind: 'train',
    ref,
    coaches: demo ? coaches : null,
    crowd: { first: 1, second: 2 },
    cls: 2,
    sectors: demo ? secs : (q.get('sectors') || secs.join('')).split(/[^A-Z]+|(?=[A-Z])/).filter(Boolean),
    target: demo ? coaches.map((c, i) => (c.cls === 2 && c.sectors[0] === mid ? i : -1)).filter((i) => i >= 0) : [],
  });
  demo && mid && initial && stopEnd
    ? view.plan(end1(initial[1]), { stop: { uic: stopEnd.uic, ref, sector: mid } }, prefsOf(initial[3]))
    : view.whole();
}
if (q.get('step') && view.route) view.step(q.get('step') === 'last' ? view.route.steps.length - 1 : +q.get('step')!);
if (q.get('simulate') && view.route) {
  const r = view.route,
    k = Math.max(1, +q.get('simulate')! || 1);
  let m = 0;
  const fix = () => {
    const [x, y, l] = StationRoute.pointAt(r, m)!,
      [x2, y2] = StationRoute.pointAt(r, m + 3)!;
    view.setUser({
      xy: [x + (Math.random() - 0.5) * 3, y + (Math.random() - 0.5) * 3],
      level: Math.round(l),
      levelSure: true,
      accuracy: 5,
      heading: ((Math.atan2(x2 - x, y2 - y) * 180) / Math.PI + 360) % 360,
    });
    m = Math.min(r.length, m + 1.3 * k);
  };
  fix();
  if (q.get('follow')) view.follow(true);
  setInterval(fix, 1000);
}
