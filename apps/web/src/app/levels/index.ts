// The levels of the station the map is near: which there are, which one it shows, and whether somebody chose that; after the iPhone's MapLevels.swift and LevelsMapLayer.swift.
// Loaded once the map comes near enough to the ground for it to matter (places.ts); a station's model only at that station. See docs/station-levels-web.md.
import { rulesUrl } from '../../rules.ts';
import { announce } from '../../announce.ts';
import { lengthKm } from '../../geo.ts';
import { hasSolid, readySolid } from '../../station3d.ts';
import { rideLegs } from '../../engine-journey.ts';
import { showToast } from '../../toast.ts';
import { pauseFollowCam } from '../follow-cam.ts';
import { modeOf } from '../journey-steps.ts';
import { map } from '../map.ts';
import { journey, tracking } from '../state.ts';
import { aboardNow, journeyProgress } from '../tracking.ts';
import { stopFollowing } from '../vehicle-follow.ts';
import * as button from './button.ts';
import { fieldsOf, type Field, type P } from './field.ts';
import { Guide, walkHere, type Play, type WalkHere } from './guide.ts';
import * as labels from './labels.ts';
import * as pit from './pit.ts';
import { near } from './near.ts';
import { nearest, stations } from './places.ts';
import { boardingLevel, type Scene } from './scene.ts';
import * as vehicles from './vehicles.ts';
import { wordsIn } from './words.ts';
import type { LevelsAnswer, LevelsAsk } from './worker.ts';
declare const __LEVELS_WORKER__: string | undefined, __STATION_LAYOUTS__: string | undefined;

const AGAIN_MS = 20_000,
  KEPT = 2;

export interface Level {
  id: number;
  tag: string;
  name: string;
}
export interface Shown {
  station: { key: string; name: string /** The uppermost first. */; floors: Level[] } | null;
  /** The level that is shown; null: the station as it is seen from outside. */
  level: number | null;
  /** The one the traveller is on. */
  here: number | null;
  isByHand: boolean;
}
/** With the outlines of its levels. */
type Standing = { scene: Scene; fields: Field[] };

let worker: Worker | null = null,
  asked = 0,
  standing: Standing | null = null,
  guide = new Guide([]),
  state: Shown = { station: null, level: null, here: null, isByHand: false },
  clock = 0,
  /** The station somebody chose in the list, until it is there. */
  sought: string | null = null,
  started = false;
const waiting = new Map<number, { key: string; done: (s: Scene | null) => void; failed: (e: Error) => void }>(),
  /** The last ones, to come back to. */
  kept = new Map<string, Standing>(),
  missed = new Map<string, number>(),
  fetching = new Set<string>(),
  told = new Set<(s: Shown) => void>();

export const levels = () => state;
/** Another station, another level, or another place of the traveller. */
export const onLevels = (fn: (s: Shown) => void) => (told.add(fn), () => void told.delete(fn));
// The station that is near

const address = (file: string) => new URL(file, document.baseURI).href;
async function urlsOf(key: string): Promise<string[]> {
  if (key.startsWith('rail-'))
    return [
      address(
        `${typeof __STATION_LAYOUTS__ === 'string' ? __STATION_LAYOUTS__ : 'stations3d/layouts'}/${key.slice(5)}.json`,
      ),
    ];
  await readySolid();
  if (!hasSolid(key)) throw new Error(`No solid model for ${key}`);
  return [address(`stations3d/${key}.js`), address(window.STATION3D_SOLID_INDEX![key].file)];
}
function sceneFrom(key: string, urls: string[]): Promise<Scene | null> {
  if (typeof __LEVELS_WORKER__ !== 'string' || !window.Worker) return Promise.reject(new Error('No worker'));
  if (!worker) {
    worker = new Worker(new URL(__LEVELS_WORKER__, document.baseURI));
    worker.onmessage = ({ data }: MessageEvent<LevelsAnswer>) => {
      const w = waiting.get(data.id);
      waiting.delete(data.id);
      if ('error' in data) w?.failed(new Error(data.error));
      else w?.done(data.scene);
    };
    worker.onerror = (e) => {
      const all = [...waiting.values()];
      waiting.clear();
      worker?.terminate();
      worker = null;
      all.forEach((w) => w.failed(new Error(e.message || 'The worker did not start')));
    };
  }
  return new Promise((done, failed) => {
    waiting.set(++asked, { key, done, failed });
    worker!.postMessage({ id: asked, key, urls, rules: rulesUrl() } satisfies LevelsAsk);
  });
}
async function bring(key: string) {
  if (fetching.has(key) || Date.now() - (missed.get(key) ?? -Infinity) < AGAIN_MS) return;
  fetching.add(key);
  try {
    const scene = await sceneFrom(key, await urlsOf(key));
    if (!scene) return (missed.set(key, Infinity), failed(key));
    const all = fieldsOf(scene.grid, scene.masks);
    kept.set(key, { scene, fields: scene.floors.map((f) => all[f.field]) });
    for (const k of [...kept.keys()].slice(0, -KEPT)) if (k !== standing?.scene.key) kept.delete(k);
  } catch (e) {
    missed.set(key, Date.now());
    console.warn(`The levels of ${key}:`, e);
    failed(key);
  } finally {
    fetching.delete(key);
  }
  look();
}
function seek(key: string | null) {
  sought = key;
  button.openAt(key);
}
/** The station somebody waits for does not come: that is said, and it does not open by itself later on. */
function failed(key: string) {
  if (sought !== key) return;
  seek(null);
  showToast('The levels of this station could not be loaded.');
}
/** Metres from the box round its floors. */
function away({ scene, fields }: Standing, p: LngLat): number {
  const [x, y] = pit.metresIn(scene, p),
    [a, b] = fields[0].corner,
    [w, h] = fields[0].size;
  return Math.hypot(Math.max(a - x, 0, x - a - w), Math.max(b - y, 0, y - b - h));
}
/** Which station the map is at now. */
function look() {
  const c = map.getCenter(),
    at: LngLat = [c.lng, c.lat],
    key = nearest(at),
    own = key && key !== standing?.scene.key ? kept.get(key) : undefined,
    now = near({
      zoom: map.getZoom(),
      standing: standing ? away(standing, at) : undefined,
      other: own && away(own, at),
    });
  if (standing && (pit.isBroken() || !(now.stays || now.comes))) leave();
  if (pit.isBroken() || !now.asks || !key || key === standing?.scene.key) return;
  if (!own) return void (kept.has(key) || bring(key));
  if (!now.comes) return;
  // (the last to be used is the last to go)
  kept.delete(key), kept.set(key, own);
  come(own);
}
function come(s: Standing) {
  standing = s;
  guide = new Guide(s.scene.floors.map((f) => f.id));
  walks = new WeakMap();
  pit.stand(s.scene);
  const { key, name, floors } = s.scene;
  state = {
    ...{ level: null, here: null, isByHand: false },
    station: { key, name, floors: floors.map(({ id, tag, name }) => ({ id, tag, name })).reverse() },
  };
  clearInterval(clock);
  clock = window.setInterval(follow, 1000);
  follow(true);
  if (sought === key) sought = null;
}
function leave() {
  if (!standing) return;
  clearInterval(clock);
  standing = null;
  pit.stand(null);
  state = { station: null, level: null, here: null, isByHand: false };
  told.forEach((fn) => fn(state));
}

// The level

function tell(always = false, byItself = false) {
  if (!standing) return;
  const { level, byHand: isByHand, here } = guide.shown,
    was = state;
  if (!always && was.level === level && was.isByHand === isByHand && was.here === here) return;
  state = { ...was, level, isByHand, here };
  if (was.level !== level || always) {
    pit.show(level === null ? null : standing.scene.floors.findIndex((f) => f.id === level));
    const f = level !== null && state.station!.floors.find((x) => x.id === level);
    if (byItself && f)
      announce([`Level ${f.tag}`, ...wordsIn(f.name).map((p) => (typeof p === 'string' ? p : { asIs: p.name }))]);
  }
  told.forEach((fn) => fn(state));
}
/** A level somebody tapped; null: the station from outside. */
export function choose(level: number | null) {
  guide.choose(level);
  tell();
}
/** Shows a station on the map, where its levels then are to be chosen. */
export async function goTo(key: string) {
  const p = (await stations()).find((x) => x[0] === key);
  if (!p) return;
  // (the map stays where it is sent, and does not go back to the traveller or a vehicle)
  pauseFollowCam();
  stopFollowing();
  missed.delete(key);
  // (a small one fills the picture as well as a large one)
  const zoom = Math.max(16.3, Math.min(17.6, 17.6 - Math.log2(Math.max(1, p[4] / 110))));
  map.flyTo({ center: [p[2], p[3]], zoom, speed: 2.4, maxDuration: 3500 });
  map.getCanvas().focus({ preventScroll: true });
  seek(key);
  if (pit.isBroken()) failed(key);
  else if (standing?.scene.key === key) sought = null;
  else if (!kept.has(key)) void bring(key);
}

// The journey that is open

let walks = new WeakMap<object, { version: string; walk: WalkHere | null }>();
/** On or beside one of its levels. */
const holds = (s: Standing, [x, y]: P) => s.fields.some((f) => f.holds(x, y));
function walkOf(s: Standing, i: number): WalkHere | null {
  const st = journey.steps[i];
  if (!st || st.type === 'ride' || !st.lines?.length) return null;
  const version = `${tracking.geoVersion}/${st.walkRev ?? 0}/${st.lines.length}`,
    had = walks.get(st);
  if (had?.version === version) return had.walk;
  const walk = walkHere(
    s.scene,
    st.lines.map((l, k) => ({ ...st.walks?.[k], line: l.map((p) => pit.metresIn(s.scene, p)) })),
    (p) => holds(s, p),
  );
  walks.set(st, { version, walk });
  return walk;
}
/** Another journey, and what was chosen by hand on the last one is over; the same one brought up to date stays what it is. */
const nameOf = new WeakMap<object, string>();
function journeyName(): string {
  const { conn } = journey;
  if (!conn) return '';
  if (!nameOf.has(conn))
    nameOf.set(
      conn,
      rideLegs(conn)
        .map((l) => `${l.tripId}/${l.serviceDate}`)
        .join(' ') || `on foot at ${conn.dep}`,
    );
  return nameOf.get(conn)!;
}
/** What the traveller does here, by the journey that is followed, or by the step of it that is looked at. */
function playNow(s: Standing): Play | null {
  const { steps } = journey;
  if (!steps.length || journey.list) return null;
  const followed = document.body.classList.contains('following'),
    place = followed ? journeyProgress() : null,
    i = place?.i ?? (journey.overview ? -1 : journey.step),
    st = steps[i];
  if (!st || (followed && !place)) return null;
  const step = `${i} of ${journeyName()}`;
  if (st.type !== 'ride') {
    const walk = walkOf(s, i);
    if (!walk) return null;
    const before = (st.walked ?? []).reduce((km, w) => km + lengthKm(w.coords), 0);
    return { step, followed, walk, metres: Math.max(0, ((place?.kmIn || 0) - before) * 1000) };
  }
  const at = st.depAt?.ll ?? st.depLL;
  if (!at || (followed && aboardNow())) return null;
  const p = pit.metresIn(s.scene, at);
  if (!holds(s, p)) return null;
  const mode = modeOf(st.s.line.category),
    level = boardingLevel(s.scene, mode, st.depAt?.edge?.ref ?? '', p, walkOf(s, i - 1)?.end ?? null);
  return level === null ? null : { step, followed, level };
}
function follow(always?: boolean) {
  if (!standing) return;
  guide.go(playNow(standing));
  tell(always === true, true);
}

export function start() {
  if (started) return;
  started = true;
  pit.start();
  button.start();
  labels.start();
  vehicles.start();
  pit.onShown(() => {
    if (!pit.isBroken()) return;
    if (sought) failed(sought);
    else if (state.level !== null) showToast('The levels of this station could not be loaded.');
    leave();
  });
  addEventListener('online', () => {
    for (const [key, at] of missed) if (at !== Infinity) missed.delete(key);
    look();
  });
  // (somebody who goes on elsewhere does not wait for it any more)
  map.on('movestart', (e) => {
    if (sought && (e as { originalEvent?: Event }).originalEvent) seek(null);
  });
  map.on('move', look);
  map.on('idle', look);
  look();
}
