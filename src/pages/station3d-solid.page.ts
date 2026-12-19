import { load } from '../lazy.ts';
import { KANTE, type KanteAsk } from '../engine.ts';
import { Stairs, coord, type PlaceRefSchema } from '../kante-api.ts';
import { routed } from '../engine-walk.ts';
import { StationRoute, type StationRouteEndpoint, type StationRoutePrefs } from '../station-route.ts';
import { stationJourneyRoute } from '../station-journey-route.ts';
import type { SolidChange, SolidView } from '../station3d-solid.ts';
import type { TrainCoach } from '../train-formation.ts';
declare global {
  /** The view, for the console. */
  var SOLID: SolidView | undefined;
}
/** The page's elements, by id. */
interface SolidPageElements {
  view: HTMLElement; title: HTMLElement; journey: HTMLSelectElement; sum: HTMLElement; floors: HTMLElement;
  stepText: HTMLElement; stepMeta: HTMLElement; attrib: HTMLElement; fail: HTMLElement;
  prev: HTMLButtonElement; next: HTMLButtonElement; play: HTMLButtonElement; pov: HTMLButtonElement; wholeBtn: HTMLButtonElement; stretch: HTMLButtonElement;
}
/** A journey of the menu: its label, its two ends and its preferences (comma-separated), as in the page's address. */
type SolidPreset = [label: string, from: string, to: string, prefs: string];
const $ = <K extends keyof SolidPageElements>(id: K) => document.getElementById(id) as SolidPageElements[K];
// something it cannot do without (the station's data, three.js, WebGL): say so instead of an empty view
const fail = (title: string, text: string, e: unknown): never => {
  $('fail').querySelector('h2')!.textContent = title;
  $('fail').querySelector('p')!.textContent = text;
  $('fail').hidden = false;
  throw e;
};
const q = new URLSearchParams(location.search);
/** A height as the view says it: "−4.9 m" (a minus sign, not a hyphen). */
const metres = (z: number) => `${z < 0 ? '−' : ''}${Math.abs(z)} m`;
// a level's number as the app writes it: +1, 0, −0.5, −1 (a minus sign, not a hyphen; declared before open(), which
// calls sync() at once)
const tag = (l: number) => (l > 0 ? '+' : l < 0 ? '−' : '') + Math.abs(l);
const key = await window.SOLID_READY.catch((e) => fail('No 3D model for this station', 'Its plan did not load. Check your connection, then try again.', e));
const { open } = await load(import.meta.url, () => import('../station3d-solid.ts'))
  .catch((e) => fail('The 3D view didn’t load', 'Check your connection, then try again.', e));
const model = window.STATION3D![key];
// "stop:uic:ref[@sector]" | "entrance:Name" | "node:i" | "ll:lon,lat[,level]", or a stop with its position as
// well, "stop:…;ll:…" (the router then falls back to the position for a platform the model does not know)
const end = (t: string): StationRouteEndpoint | null => {
  if (!t) return null;
  if (t.includes(';')) { const parts = t.split(';').map(end1); return parts.every(Boolean) ? Object.assign({}, ...parts) : null; }
  return end1(t);
};
const end1 = (t: string): StationRouteEndpoint | null => {
  const [k, ...rest] = t.split(':');
  if (k === 'stop') { let ref = rest[1] || '', sector: string | undefined; if (ref.includes('@')) [ref, sector] = ref.split('@'); return { stop: Object.assign({ uic: rest[0], ref }, sector ? { sector } : {}) }; }
  if (k === 'entrance') return { entrance: rest.join(':') };
  if (k === 'node') return { node: +rest[0] };
  if (k === 'll') { const n = rest.join(':').split(',').map(Number); return n.length >= 2 && n.every(isFinite) ? Object.assign({ ll: [n[0], n[1]] as LngLat }, n.length > 2 ? { level: n[2] } : {}) : null; }
  return null;
};
const presets = ({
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
} as Record<string, SolidPreset[] | undefined>)[key] || [];
const platforms = window.STATION3D_SOLID![key].labels.filter(l => l.kind === 'platform');
if (model.layoutNote && platforms.length > 1) {
  const first = platforms[0], last = platforms.findLast(p => p.text !== first.text);
  if (last) presets.push([`Platform ${first.text} → platform ${last.text}`, 'stop:' + model.uics[0] + ':' + first.text,
    'stop:' + model.uics[0] + ':' + last.text, '']);
}
// "stepFree,walkKmh:3.5,date:2026-12-24": a bare name is true; walkKmh a number, date the journey's day
const prefsOf = (s: string | undefined): StationRoutePrefs => Object.fromEntries((s || '').split(',').filter(Boolean).map((p) => {
  const i = p.indexOf(':');
  if (i < 0) return [p, true];
  const k = p.slice(0, i), v = p.slice(i + 1);
  return [k, k === 'date' ? v : Number.isFinite(+v) ? +v : v];
}));
let initial: SolidPreset | undefined = q.get('from') && q.get('to') ? ['Your journey', q.get('from')!, q.get('to')!, q.get('prefs') || ''] : presets[0];
const opts = [...(initial && !presets.includes(initial) ? [initial] : []), ...presets];
$('journey').replaceChildren(...opts.map((p, i) => new Option(p[0], String(i))), new Option('Explore the station', 'x'));
$('title').textContent = model.name;
$('attrib').textContent = [...new Set([...(model.attribution || []), ...(window.STATION3D_SOLID![key].attribution || [])])].join(' · ');

let selection = 0, layoutStatus = '';
let view: SolidView | null = null;
try {
  view = await open({
    mount: $('view'), key,
    from: initial && end(initial[1]), to: initial && end(initial[2]), prefs: prefsOf(initial && initial[3]),
    onChange: sync,
  });
} catch (e) {
  fail('3D isn’t available here', 'This browser or device can’t draw 3D graphics. The walking route is still in the app.', e);
}
const levels = view!.levels.slice().reverse();
// (the floor names come from OpenStreetMap: set as properties, never as markup)
const floorButton = (id: string, title: string, text: string) => {
  const b = document.createElement('button');
  b.dataset.l = id; b.title = title; b.textContent = text;
  return b;
};
$('floors').replaceChildren(...levels.map((l) => floorButton(String(l.id), l.name, tag(l.id))), document.createElement('hr'), floorButton('all', 'Whole building', '⌂'));
$('floors').onclick = (e) => { const b = (e.target as HTMLElement).closest('button'); if (!b) return; b.dataset.l === 'all' ? view!.whole() : view!.floor(+b.dataset.l!); };
function layoutPlace(endpoint: StationRouteEndpoint | null): KanteAsk<typeof PlaceRefSchema> | null {
  const label = endpoint?.stop?.uic === model.uics[0] && platforms.find(p => p.text === endpoint.stop?.ref);
  const ll = endpoint?.ll || (label && StationRoute.toLngLat(model, [label.x, label.y]));
  return ll ? { pos: coord(ll), exact: true } : null;
}
async function selectJourney() {
  const request = ++selection;
  layoutStatus = '';
  const v = $('journey').value;
  if (v === 'x') { view!.plan(null, null); return; }
  const p = opts[+v], from = end(p[1]), to = end(p[2]), prefs = prefsOf(p[3]);
  if (!model.layoutNote) { view!.plan(from, to, prefs); return; }
  layoutStatus = 'Finding the walking route…';
  view!.plan(null, null);
  const a = layoutPlace(from), b = layoutPlace(to);
  let route = null;
  try {
    if (a && b) {
      const walk = routed(await KANTE.walk({ from: a, to: b, options: {
        stairs: prefs.stepFree ? Stairs.NEVER : prefs.fewerStairs ? Stairs.AVOID : Stairs.OK, wheelchair: !!prefs.wheelchair,
        escalators: !prefs.noEscalators, walkSpeed: prefs.walkKmh && prefs.walkKmh / 3.6 } }));
      if (walk) route = stationJourneyRoute(model, { walks: [walk], boarding: true });
    }
    if (request !== selection) return;
    layoutStatus = route ? '' : 'No mapped walking path between these points.';
  } catch {
    if (request !== selection) return;
    layoutStatus = 'The walking route could not be loaded.';
  }
  view!.plan(null, null, null, route);
}
$('journey').onchange = selectJourney;
$('prev').onclick = () => view!.prev();
$('next').onclick = () => view!.route && view!.next();
$('wholeBtn').onclick = () => view!.whole();
$('play').onclick = () => (view!.playing ? view!.pause() : view!.play());
$('pov').onclick = () => { if (view!.povOn) view!.pov(false); else { view!.pov(true); view!.play(); } };
$('stretch').onclick = () => { const s = view!.stretch > 1.5 ? 1 : 2.2; view!.setStretch(s); $('stretch').textContent = `↕ ${s}×`; };

function sync({ route, step, focusLevel, playing, pov }: SolidChange) {
  $('pov').setAttribute('aria-pressed', pov ? 'true' : 'false');
  $('pov').classList.toggle('on', !!pov);
  $('pov').disabled = !route || !!route.same;
  $('play').textContent = playing ? '❚❚' : '▶';
  $('play').setAttribute('aria-label', playing ? 'Pause' : 'Play the way');
  $('play').disabled = !route || !!route.same;
  const used = new Set(route ? route.points.map((p) => Math.round(p[2])) : []);
  for (const b of $('floors').querySelectorAll<HTMLButtonElement>('button[data-l]')) {
    b.classList.toggle('used', used.has(+b.dataset.l!));
    b.classList.toggle('on', b.dataset.l === 'all' ? (step < 0 && focusLevel == null) : focusLevel === +b.dataset.l!);
  }
  if (!route) {
    $('sum').textContent = 'Explore: pick a floor, drag to turn, pinch to zoom';
    const lvls = window.STATION3D_SOLID![key].levels;
    $('stepText').textContent = focusLevel != null ? `Level ${tag(focusLevel)}: ${(lvls.find((l) => l.id === focusLevel) || {} as Partial<StationLevel>).name || ''}` : model.name;
    $('stepMeta').textContent = (model.layoutNote && [layoutStatus, model.layoutNote].filter(Boolean).join(' · ')) || (opts.length && $('journey').value !== 'x' ? 'No way found for this journey. ' : '') + `${lvls.length} levels, from ${metres(lvls[0].z)} to ${metres(lvls[lvls.length - 1].z)}`;
    $('prev').disabled = $('next').disabled = true;
    return;
  }
  // (whole levels, as the app's view says them: a station's floors between levels are at fractions, "−0.58"; a half
  // away from 0, as −0.5 is no street level)
  const whole = (l: number) => Math.sign(l) * Math.round(Math.abs(l));
  const changes = route.steps.filter((s) => s.kind !== 'walk' && s.kind !== 'arrive' && whole(s.toLevel) !== whole(s.level));
  if (focusLevel != null) {
    const lv: Partial<StationLevel> = window.STATION3D_SOLID![key].levels.find((l) => l.id === focusLevel) || {};
    $('stepText').textContent = `Level ${tag(focusLevel)}: ${lv.name || ''}`;
    $('stepMeta').textContent = `${metres(lv.z ?? 0)} · the floors above it are lifted away (their outlines stay). ⌂ shows the whole building.`;
    $('next').textContent = 'Start ›'; $('prev').disabled = true; $('next').disabled = false;
    return;
  }
  $('sum').textContent = `${Math.round(route.length)} m · ${Math.max(1, Math.round(route.seconds / 60))} min · ${changes.length} change${changes.length === 1 ? '' : 's'} of floor`
    + (route.notice ? ' · ' + route.notice : '');
  $('prev').disabled = step <= 0; $('next').disabled = step >= route.steps.length - 1;
  const lv = (l: number) => (whole(l) > 0 ? '+' : whole(l) < 0 ? '−' : '') + Math.abs(whole(l));
  if (step < 0) {
    $('stepText').textContent = changes.map((s) => `${s.kind === 'elevator' ? 'Lift' : s.kind[0].toUpperCase() + s.kind.slice(1)} ${s.dir === 'down' ? '↓' : '↑'} ${lv(s.toLevel)}`).join('  ·  ') || (model.layoutNote ? 'Station walk' : 'All on one floor');
    $('stepMeta').textContent = 'The whole way. Next › goes step by step.';
    $('next').textContent = 'Start ›';
  } else {
    const s = route.steps[step];
    $('stepText').textContent = s.text;
    const moves = whole(s.toLevel) !== whole(s.level);
    $('stepMeta').textContent = `Step ${step + 1} of ${route.steps.length} · level ${lv(s.level)}${moves ? ' → ' + lv(s.toLevel) : ''}${s.len ? ' · ' + Math.round(s.len) + ' m' : ''}`;
    $('next').textContent = 'Next ›';
  }
}
sync({ route: view!.route, step: -1, focusLevel: null });
window.SOLID = view!;
if (model.layoutNote && initial) await selectJourney();

// ?train=demo (&ref=7): a made-up IC 2000 (Re 460, two 1st class coaches, a restaurant, 2nd class, a driving trailer)
// at the platform the way ends at, to see the train without formation data. ?train=sectors&sectors=A-C: only the
// sectors, as the timetable gives them.
if (q.get('train')) {
  const end = view!.route && view!.route.toStop;
  const ref = q.get('ref') || (end && end.ref) || '';
  const secs = [...new Set((model.sectors || []).filter((s) => String(s.ref) === ref).map((s) => s.name))].sort();
  const kinds: [TrainCoach['kind'], TrainCoach['cls']][] = [['loco', null], ['coach', 1], ['coach', 1], ['restaurant', 1], ['coach', 2], ['coach', 2], ['coach', 2], ['coach', 2], ['coach', 2], ['coach', 2]];
  const coaches: TrainCoach[] = kinds.map(([kind, cls], i) => ({
    pos: i + 1, number: kind === 'loco' ? null : i + 1, sectors: secs.length ? [secs[Math.min(secs.length - 1, Math.floor(i * secs.length / kinds.length))]] : [],
    cls, kind, len: kind === 'loco' ? 18.5 : 26.8, closed: false, declassed: false, wheelchair: i === 9, bike: i === 8, stroller: false,
    family: i === 7, business: i === 2, lowFloor: i === 9, goesTo: null, reaches: null, id: "demo" + i,
  }));
  const demo = q.get('train') === 'demo';
  const mid = secs[Math.floor(secs.length / 2)];
  view!.setTrain({
    role: "board", kind: "train",
    ref, coaches: demo ? coaches : null, sectors: demo ? secs : (q.get('sectors') || secs.join('')).split(/[^A-Z]+|(?=[A-Z])/).filter(Boolean),
    target: demo ? coaches.map((c, i) => (c.cls === 2 && c.sectors[0] === mid ? i : -1)).filter((i) => i >= 0) : [],
    crowd: { first: 1, second: 2 }, cls: 2,
  });
  // the way to the sector to get on in, as the app aims it
  if (demo && mid && initial && end) view!.plan(end1(initial[1]), { stop: { uic: end.uic, ref, sector: mid } }, prefsOf(initial[3]));
  else view!.whole();
}
// ?step=last (or a number): open at that step of the way
if (q.get('step') && view!.route) view!.step(q.get('step') === 'last' ? view!.route.steps.length - 1 : +q.get('step')!);
// ?simulate=4: a made-up position walks the way at 1.3 m/s × 4, a fix a second with 3 m of noise, as the indoor
// position would feed it (the step card and the sign follow it); &follow=1 has the camera follow it too.
if (q.get('simulate') && view!.route) {
  const r = view!.route, k = Math.max(1, +q.get('simulate')! || 1);
  let m = 0;
  const at = (d: number): [number, number, number] => {
    const D = r.dists, p = r.points;
    let i = 0;
    while (i + 2 < D.length && D[i + 1] < d) i++;
    const t = D[i + 1] > D[i] ? Math.min(1, Math.max(0, (d - D[i]) / (D[i + 1] - D[i]))) : 1;
    return [p[i][0] + (p[i + 1][0] - p[i][0]) * t, p[i][1] + (p[i + 1][1] - p[i][1]) * t, Math.round(p[i][2] + (p[i + 1][2] - p[i][2]) * t)];
  };
  const fix = () => {
    const [x, y, l] = at(m), [x2, y2] = at(m + 3);
    const heading = (Math.atan2(x2 - x, y2 - y) * 180 / Math.PI + 360) % 360;
    view!.setUser({ xy: [x + (Math.random() - 0.5) * 3, y + (Math.random() - 0.5) * 3], level: l, levelSure: true, accuracy: 5, heading });
    m = Math.min(r.length, m + 1.3 * k);
  };
  fix();
  if (q.get('follow')) view!.follow(true);
  setInterval(fix, 1000);
}
