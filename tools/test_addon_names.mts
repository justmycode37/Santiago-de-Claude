// Test that the ski and bike add-ons (src/extensions/ski/index.ts, src/extensions/mtb/index.ts) never send a stop's or
// a place's name to Google Translate (src/translate.ts): the stop at a lift's top a journey gets off at, the place the
// way goes to, the via, the area (docs/development.md: no place name in an aria-label, names kept out of the page's
// translation). As tools/test_translate_names.mts does it: German picked as the app keeps it, translate.ts as it is on
// a small stand-in for the page, the app's own German (src/i18n/de.json) served, every request to Google kept. Each
// add-on is switched on in an area of its own made up here, and a trip to a hut in it is planned as the journey list
// does it (KanteJourney.plans(), the engine answering below): its Ski there / Ride there row, tapped; the way on skis or
// by bike in the journey's timeline (journey.ends); its card (the route panel, from the lift's top stop); no way from
// there; the piste map; the panel from outside the area. And the row's arrival with a via at the lift's top: the
// journeys get off at a platform 100 m away, so the row times them through the via, as a tap plans them.
// And the 3D stations add-on's "3D station layout" on a platform, which names its station; the 3D view opened, named by
// its station; a station's places and ways out, our words in them translated, the names not (src/place-words.ts).
// Where a name is said to a screen reader, it is said from text kept from the translation (tools/a11y-name.mts).
// Offline; exit code 1 on any failure.
//
//   node --experimental-test-module-mocks tools/test_addon_names.mts
import fs from 'node:fs';
import { mock } from 'node:test';
import { create, type MessageInitShape } from '@bufbuild/protobuf';
import { LiveState, Mode, QuayNoun, QuayPrecision, WalkKind, WalkStepKind, coord, pathOf, type Leg, type Quay, type WalkPointSchema } from '../src/kante-api.ts';
import { LegSchema, PlanResponseSchema, QuaySchema, RideLegSchema, WalkSchema } from '../src/gen/kante/v1/engine_pb.js';
import { useBackend } from '../src/store.ts';
import { LANGUAGE } from '../src/storage-names.ts';
import { DEFAULT_PREFS as SKI_PREFS, skiRouteOptions, type SkiArea } from '../src/extensions/ski/route.ts';
import { DEFAULT_PREFS as MTB_PREFS, mtbRouteOptions, type MtbArea } from '../src/extensions/mtb/route.ts';
import { namesKept } from './a11y-name.mts';
import { placeWords } from '../src/place-words.ts';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };
const nothing = () => {};

// ---- the page: elements, text, attributes, events, and the changes a MutationObserver is told of (as
//      tools/test_translate_names.mts has it, with what the add-ons use besides) ----
type Record_ = { type: 'childList'; addedNodes: FNode[] } | { type: 'characterData'; target: FNode } | { type: 'attributes'; target: FEl; attributeName: string };
class Observer {
  static all: Observer[] = [];
  records: Record_[] = [];
  root: FEl | null = null;
  filter: string[] = [];
  queued = false;
  cb: (list: Record_[]) => void;
  constructor(cb: (list: Record_[]) => void) { this.cb = cb; }
  observe(root: FEl, opts: { attributeFilter?: string[] }) { this.root = root; this.filter = opts.attributeFilter || []; Observer.all.push(this); }
  takeRecords() { const r = this.records; this.records = []; return r; }
  note(at: FNode, r: Record_) {
    if (!this.root || !this.root.contains(at) || (r.type === 'attributes' && !this.filter.includes(r.attributeName))) return;
    this.records.push(r);
    if (this.queued) return;
    this.queued = true;
    queueMicrotask(() => { this.queued = false; const list = this.takeRecords(); if (list.length) this.cb(list); });
  }
}
const changed = (at: FNode, r: Record_) => Observer.all.forEach((o) => o.note(at, r));

class FNode {
  nodeType = 0;
  parentNode: FEl | null = null;
  get parentElement() { return this.parentNode; }
  get isConnected(): boolean { return body.contains(this); }
  get textContent(): string { return ''; }
  remove() { if (this.parentNode) this.parentNode.childNodes.splice(this.parentNode.childNodes.indexOf(this), 1); this.parentNode = null; }
}
class FText extends FNode {
  nodeType = 3;
  text: string;
  constructor(text: string) { super(); this.text = text; }
  get data() { return this.text; }
  set data(v: string) { this.text = v; changed(this, { type: 'characterData', target: this }); }
  get textContent() { return this.text; }
}
/** A selector as translate.ts and the add-ons write them: tag, .class, [attr], [attr="v"], ' ' and '>', comma lists. */
const selectors = new Map<string, string[][]>();
function parsed(sel: string) {
  let list = selectors.get(sel);
  if (!list) {
    list = sel.split(',').map((one) => one.trim().replace(/\s*>\s*/g, ' > ').split(/\s+/));
    for (const part of list.flat()) {
      if (part !== '>' && !/^[a-z][a-z0-9]*$|^([a-z][a-z0-9]*)?(\.[\w-]+|\[[\w-]+(="[^"]*")?\])+$/i.test(part)) throw new Error(`the test's page does not know the selector "${sel}"`);
    }
    selectors.set(sel, list);
  }
  return list;
}
function isA(el: FEl, part: string) {
  const tag = /^[a-z][a-z0-9]*/i.exec(part);
  if (tag && tag[0].toLowerCase() !== el.tagName) return false;
  for (const m of part.matchAll(/\.([\w-]+)|\[([\w-]+)(?:="([^"]*)")?\]/g)) {
    if (m[1] ? !el.classList.contains(m[1]) : m[3] === undefined ? !el.hasAttribute(m[2]) : el.getAttribute(m[2]) !== m[3]) return false;
  }
  return true;
}
function fits(el: FEl, parts: string[], i = parts.length - 1): boolean {
  if (!isA(el, parts[i])) return false;
  if (!i) return true;
  if (parts[i - 1] === '>') return !!el.parentNode && fits(el.parentNode, parts, i - 2);
  for (let p = el.parentNode; p; p = p.parentNode) if (fits(p, parts, i - 1)) return true;
  return false;
}
type Handler = (e: object) => void;
class FEl extends FNode {
  nodeType = 1;
  tagName: string;
  childNodes: FNode[] = [];
  attrs = new Map<string, string>();
  listeners = new Map<string, Handler[]>();
  // shortcut: data-… and style are not attributes here (no selector of the test reads them), mirror them if one does
  dataset: Record<string, string> = {};
  style = { setProperty: nothing, removeProperty: nothing } as Record<string, unknown>;
  /** A <template>'s content (sheet.ts kIcon()). */
  content: { firstChild: FNode | null } = { firstChild: null };
  constructor(tag: string) { super(); this.tagName = tag.toLowerCase(); }
  getAttribute(name: string) { return this.attrs.get(name) ?? null; }
  hasAttribute(name: string) { return this.attrs.has(name); }
  setAttribute(name: string, value: string) { this.attrs.set(name, String(value)); changed(this, { type: 'attributes', target: this, attributeName: name }); }
  removeAttribute(name: string) { this.attrs.delete(name); }
  // (the properties the browser keeps as attributes, of those the page's translation reads)
  get className() { return this.getAttribute('class') || ''; }
  set className(v: string) { this.setAttribute('class', v); }
  get id() { return this.getAttribute('id') || ''; }
  set id(v: string) { this.setAttribute('id', v); }
  get title() { return this.getAttribute('title') || ''; }
  set title(v: string) { this.setAttribute('title', v); }
  get placeholder() { return this.getAttribute('placeholder') || ''; }
  set placeholder(v: string) { this.setAttribute('placeholder', v); }
  get alt() { return this.getAttribute('alt') || ''; }
  set alt(v: string) { this.setAttribute('alt', v); }
  get translate() { return this.getAttribute('translate') !== 'no'; }
  set translate(v: boolean) { this.setAttribute('translate', v ? 'yes' : 'no'); }
  get classList() {
    const names = () => this.className.split(/\s+/).filter(Boolean), put = (list: string[]) => { this.className = list.join(' '); };
    const has = (c: string) => names().includes(c);
    const add = (c: string) => { if (!has(c)) put([...names(), c]); }, remove = (c: string) => { if (has(c)) put(names().filter((x) => x !== c)); };
    return { contains: has, add, remove, toggle: (c: string, on = !has(c)) => { if (on) add(c); else remove(c); return on; } };
  }
  append(...kids: (FNode | string)[]) { this.put(this.childNodes.length, kids); }
  /** `kids` put in at `at` (a fragment gives its children). */
  put(at: number, kids: (FNode | string)[]) {
    const nodes = kids.flatMap((k) => (typeof k === 'string' ? [new FText(k)] : k instanceof FEl && k.tagName === '#fragment' ? [...k.childNodes] : [k]));
    for (const n of nodes) n.remove();
    for (const n of nodes) n.parentNode = this;
    this.childNodes.splice(Math.min(at, this.childNodes.length), 0, ...nodes);
    if (nodes.length) changed(this, { type: 'childList', addedNodes: nodes });
  }
  after(...kids: (FNode | string)[]) { const p = this.parentNode!; p.put(p.childNodes.indexOf(this) + 1, kids); }
  appendChild(kid: FNode) { this.append(kid); return kid; }
  replaceChildren(...kids: (FNode | string)[]) {
    for (const n of this.childNodes) n.parentNode = null;
    this.childNodes = [];
    this.append(...kids);
  }
  get children() { return this.childNodes.filter((n): n is FEl => n instanceof FEl); }
  get firstChild() { return this.childNodes[0] || null; }
  get textContent() { return this.childNodes.map((n) => n.textContent).join(''); }
  set textContent(v: string) { this.replaceChildren(...(v ? [String(v)] : [])); }
  // Only what kIcon() and the add-ons write: one element (an <svg>, which the page's translation never reads into)
  set innerHTML(html: string) {
    const m = /^<([a-z]+)(?: class="([^"]*)")?/.exec(html);
    if (!m) throw new Error(`the test's page does not read this HTML: ${html.slice(0, 60)}`);
    const e = new FEl(m[1]);
    if (m[2]) e.className = m[2];
    this.content = { firstChild: e };
  }
  contains(n: FNode | null) { for (let p = n; p; p = p.parentNode) if (p === this) return true; return false; }
  matches(sel: string) { return parsed(sel).some((parts) => fits(this, parts)); }
  closest(sel: string) { for (let p: FEl | null = this; p; p = p.parentNode) if (p.matches(sel)) return p; return null; }
  /** Every node below this one, in the page's order; `skip`: not into these. */
  below(skip?: (n: FNode) => boolean): FNode[] {
    return this.childNodes.flatMap((n) => (skip && skip(n) ? [] : [n, ...(n instanceof FEl ? n.below(skip) : [])]));
  }
  querySelectorAll(sel: string) { return this.below().filter((n): n is FEl => n instanceof FEl && n.matches(sel)); }
  querySelector(sel: string) { return this.querySelectorAll(sel)[0] || null; }
  addEventListener(type: string, fn: Handler) { this.listeners.set(type, [...(this.listeners.get(type) || []), fn]); }
  removeEventListener() {}
  dispatch(type: string) { for (const fn of this.listeners.get(type) || []) fn({ type, target: this, currentTarget: this, preventDefault: nothing, stopPropagation: nothing }); }
  click() { this.dispatch('click'); }
  showModal() {}
  close() { this.dispatch('close'); }
  focus() {}
  getBoundingClientRect() { return { top: 0, bottom: 0, left: 0, right: 0, width: 0, height: 0 }; }
}
const html = new FEl('html'), body = new FEl('body');
html.append(body);
const byId = new Map<string, FEl>();
const el = (tag: string, id: string, attrs: Record<string, string> = {}) => {
  const e = new FEl(tag);
  e.id = id;
  for (const k in attrs) e.setAttribute(k, attrs[k]);
  byId.set(id, e);
  return e;
};
// (as index.html has them: the journey sheet's parts, and the live region, which is marked translate="no")
const jHead = el('div', 'jHead'), jBody = el('div', 'jBody'), jFoot = el('div', 'jFoot'), journeyEl = el('section', 'journey');
journeyEl.append(jHead, jBody, jFoot);
body.append(journeyEl, el('p', 'srSay', { class: 'sr-only', role: 'status', translate: 'no' }));
const NodeFilter = { SHOW_ELEMENT: 1, SHOW_TEXT: 4, FILTER_ACCEPT: 1, FILTER_REJECT: 2 };
const page = {
  body, documentElement: html, activeElement: body, currentScript: null, baseURI: 'https://app.test/',
  createElement: (tag: string) => new FEl(tag),
  createElementNS: (_ns: string, tag: string) => new FEl(tag),
  createDocumentFragment: () => new FEl('#fragment'),
  getElementById: (id: string) => byId.get(id) || el('div', id),
  querySelector: (sel: string) => body.querySelector(sel),
  // shortcut: the nodes are listed when the walker is made (translate.ts changes none while it walks)
  createTreeWalker: (root: FEl, _show: number, filter?: { acceptNode(n: FNode): number }) => {
    const list = root.below(filter && ((n) => filter.acceptNode(n) === NodeFilter.FILTER_REJECT));
    let i = 0;
    return { currentNode: root as FNode, nextNode() { return (this.currentNode = list[i++] || null!) || null; } };
  },
  addEventListener: nothing, removeEventListener: nothing,
};

// ---- Google Translate, the app's own German, and the add-ons' data: every request to Google kept ----
/** Each text asked of Google Translate (a request's q values). */
const asked: string[] = [];
const DE: Record<string, string> = JSON.parse(fs.readFileSync(new URL('../src/i18n/de.json', import.meta.url), 'utf8'));
/** The add-ons' files (ski/areas.json, …), by path. */
const files = new Map<string, unknown>();
const fetched = async (url: unknown, init?: { body?: URLSearchParams }) => {
  const u = String(url);
  if (u.endsWith('/i18n/de.json')) return { ok: true, status: 200, json: async () => DE };
  const file = files.get(u.replace('https://app.test/', ''));
  if (file) return { ok: true, status: 200, json: async () => file };
  if (!u.startsWith('https://translate.googleapis.com/')) return { ok: false, status: 404, json: async () => ({}) };
  const q = new URLSearchParams(init!.body).getAll('q');
  asked.push(...q);
  return { ok: true, status: 200, json: async () => q.map((t) => `de: ${t}`) };
};
const stored = new Map<string, string>();
useBackend({ getItem: (k) => stored.get(k) ?? null, setItem: (k, v) => void stored.set(k, v), removeItem: (k) => void stored.delete(k) });
stored.set(LANGUAGE, 'de'); // German, as Settings › Language keeps it
Object.assign(globalThis, { document: page, window: globalThis, location: { href: 'https://app.test/' }, Node: { TEXT_NODE: 3, ELEMENT_NODE: 1 }, NodeFilter,
  MutationObserver: Observer, HTMLElement: FEl, HTMLButtonElement: FEl, Element: FEl, fetch: fetched, addEventListener: nothing, removeEventListener: nothing,
  STATION_LAYOUT_IDS: ['8599999'], innerHeight: 800, requestAnimationFrame: (f: () => void) => f(), getComputedStyle: () => ({ getPropertyValue: () => '', bottom: '' }),
  ResizeObserver: class { observe() {} disconnect() {} } });

// ---- the page around the add-ons, stubbed (as tools/test_translate_names.mts, with what the add-ons import besides) ----
const APP = new URL('../src/app/', import.meta.url);
const [major, minor] = process.versions.node.split('.').map(Number);
const hasExports = major > 25 || (major === 25 && minor >= 9) || (major === 24 && minor >= 15);
const fake = (file: string, exports: Record<string, unknown>) => mock.module(new URL(file, APP).href,
  (hasExports ? { exports } : { namedExports: exports }) as Parameters<typeof mock.module>[1]);
const marker = { remove: nothing, setLngLat: nothing, _map: null };
// (the map: whatever the add-ons ask of it does nothing; zoomed out, so no area is drawn)
const mapOf = { getZoom: () => 5, getLayersOrder: () => [], getSource: () => undefined, getLayer: () => undefined, isZooming: () => false } as Record<string, unknown>;
const map = new Proxy(mapOf, { get: (t, k: string) => t[k] ?? nothing });
fake('map.ts', { map, dropPadding: nothing, CH_BOUNDS: [[5.9, 45.8], [10.5, 47.9]], LAST_LOCATION_KEY: { set: nothing } });
fake('overlays.ts', { refreshOverlays: nothing });
fake('menu.ts', { menu: { getBoundingClientRect: () => ({ bottom: 0 }) } });
fake('search.ts', { destMarker: { ...marker, getLngLat: () => ({ toArray: () => [0, 0] }) }, startMarker: marker, inputs: { from: {} }, wrap: null });
fake('search-pins.ts', { clearPlacePins: nothing, render: nothing });
/** The trip planned to the stop Ski there or Ride there picked, as trip-ends.ts would: the journey's destination. */
const showDestinationJourney = (d: object) => { S.journey.dest = d; return true; };
const G: { sameEnds(a: object, b: object): boolean; lengthKm(cs: LngLat[]): number } = await import(new URL('../src/geo.ts', import.meta.url).href);
/** Each via setVia() was given (Ski there and Ride there keep the trip's: none). */
const viaSet: unknown[] = [];
fake('trip-ends.ts', { dropVia: nothing, blurSearch: nothing, setField: nothing, setFollowing: nothing, setPlanOpen: nothing, setVia: (v: unknown) => { viaSet.push(v); }, topUiBottom: () => 0,
  sameEnds: G.sameEnds, showDestinationJourney });
const platformPopup = { setLngLat: () => platformPopup, setDOMContent: () => platformPopup, addTo: () => platformPopup, remove: nothing, getElement: () => null };
// (a station of the 3D stations add-on's: by its UIC number)
const STATION = 'Zqxbahnhof Nord';
fake('platforms.ts', { platformKey: () => '', addMapTap: () => nothing, platformPopup, PLATFORMS: new Map([['8599999', { mode: 'train', name: STATION }]]) });
fake('pins.ts', { armPin: nothing, pinMenu: marker });
fake('journey-map.ts', { jBody, jFoot, jHead, jHandle: el('div', 'jHandle'), journeyEl, setRoute: nothing, refreshRouteHighlight: nothing });
fake('sprites.ts', { INK: '#000' });
fake('terrain.ts', { overDraped: () => undefined });
fake('live-engine.ts', { rideTrip: () => null, livePoll: nothing, liveStale: () => null });
fake('live-vehicles.ts', { vehShowsTrip: () => false, levelShort: String, platformOf: (c: { quay?: Quay }) => c.quay?.label || '–', platformWord: () => 'Platform',
  splitPlatform: (s: string) => ({ num: s }), vehUpdate: nothing, cap: (s: string) => s, compassWord: () => 'north' });
fake('station-walk.ts', { s3Plan: () => null, s3Prefs: () => ({}) });
fake('pill.ts', { candidateOf: () => null, fitJourney: nothing, fitStep: nothing, goToStep: nothing, nearTrips: async () => null, renderBar: nothing,
  renderJourney: nothing, retryJourney: nothing, startJourney: nothing, tripKey: () => '', updatePillTimes: nothing, updateProgress: nothing });
fake('time-picker.ts', { closeTimeSheet: nothing, updateWhenChip: nothing, rememberMode: nothing });
fake('journey-nav.ts', { planClosed: nothing, tripClosed: nothing, tripOpened: nothing, followLayer: { isOpen: () => false, close: nothing }, planLayer: { isOpen: () => false } });
fake('heading.ts', { noteFix: nothing, startHeading: nothing, walkCourse: () => null });
fake('boarding-strip.ts', { boardingStrip: () => null });
fake('ride-detect.ts', { RIDE_DETECT: { rank: () => ({ ranked: [], pace: 'still' }), recentFixes: () => [], headingOf: () => null, snapshot: () => null } });
fake('journey-actions.ts', { fareRow: () => null, focusDir: nothing, journeyHeadline: () => '', overview: nothing, shareJourney: nothing, sharedWhen: () => '', showQuay: nothing,
  startFollowing: nothing, ticketLink: () => null });
fake('journey-copy.ts', { copyFor: () => null, planChanged: nothing });
fake('vehicle-follow.ts', { followsRide: () => false, stopFollowing: nothing, toggleRide: nothing, vehicleFollowing: () => false });
fake('follow-cam.ts', { followCamOn: () => false });
fake('saved-journeys-ui.ts', { refreshSave: nothing, saveButton: () => null });
fake('leeway.ts', { ladderBlock: () => null, ladderOf: () => [], laddersAround: () => ({ before: null, after: null }), ownStops: (s: { stops: unknown[] }) => [0, s.stops.length - 1], rideWays: () => null });
fake('trip-reminders.ts', { leaveSet: () => false, offerLeave: () => false, toggleLeave: async () => null, syncLeave: nothing, syncOngoing: nothing, cancelReminders: nothing });
fake('../alight-buzz.ts', { buzzAtStop: nothing });
fake('../pricing-history.ts', { PRICING_HISTORY: { onChange: nothing } });
fake('../layers.ts', { LAYERS: { kind: () => ({ isOpen: () => false, open: nothing, opened: nothing, close: nothing, closed: nothing }), top: () => '', onChange: () => nothing } });
/** What the add-ons' toasts said (showToast()'s text: words, and { asIs } names as written). */
const toasts: unknown[] = [];
fake('../toast.ts', { showToast: (t: unknown) => { toasts.push(t); return 0; }, hideToast: nothing, appSettingsAction: () => null });
fake('../walk-pace.ts', { WALK_PACE: { fix: nothing, attach: nothing } });
fake('../live.ts', { KANTE_LIVE: { runOrWait: () => ({ text: 'Time to spare', level: 'ok' }), liveInfoOf: () => null, advance: () => null, rideKm: () => null, depMeasured: () => false,
  journeyLike: (line: object) => line } });
const prefs = { walkKmh: 4.68, stepFree: false, fewerStairs: false, noEscalators: false, wheelchair: false, extraChangeMin: 0, maxWalkMin: 20 };
fake('../settings.ts', { SETTINGS: { prefs: () => prefs, transportations: () => [], journey: () => ({}) } });
/** The engine's answers: a plan to `to` (through a via or not) answered with `res`. */
const answers: { to: LngLat; via: boolean; res: object }[] = [];
const plan = async (q: { to: { pos: { lonE7: number; latE7: number } }; via?: unknown[] }) => {
  const to: LngLat = [q.to.pos.lonE7 / 1e7, q.to.pos.latE7 / 1e7];
  return answers.find((a) => Math.hypot(a.to[0] - to[0], a.to[1] - to[1]) < 1e-6 && a.via === !!q.via?.length)?.res ?? null;
};
fake('../engine.ts', { KANTE: { base: '', available: () => true, has: () => true, uicOf: () => null, failure: () => null, plan, walk: () => new Promise(nothing) } });
fake('../station3d.ts', { Station3D: { loadData: () => Promise.resolve({}), preload: nothing, setUser: nothing, has: () => null, on: () => nothing, open: nothing, close: nothing }, indoor: { nav: null },
  stationRouter: () => ({ route: () => null, toLngLat: nothing }) });
class Marker { _map: object | null = null; setLngLat() { return this; } addTo() { this._map = {}; return this; } remove() { return this; } }
mock.module('maplibre-gl', (hasExports ? { exports: { Marker } } : { namedExports: { Marker } }) as Parameters<typeof mock.module>[1]);

// ---- the modules tested ----
const load = (file: string) => import(new URL(file, APP).href);
type Options = { list: object[]; best: object };
const J: { plans(fromLL: LngLat, dest: { lngLat: LngLat }, query?: object): Promise<Options | null> } = (await load('../engine-journey.ts')).KanteJourney;
const JS: { fmtTime(t: number): string } = await load('journey-steps.ts');
const LOC: { onPosition(pos: { coords: { longitude: number; latitude: number; accuracy: number }; timestamp: number }): void } = await load('location.ts');
const S: { journey: Record<string, unknown> } = await load('state.ts');
await load('../translate.ts');
const lang = (globalThis as { APP_LANG?: { code: string } }).APP_LANG;

let clock = Math.floor(Date.now() / 60000) * 60000;
Date.now = () => clock;
/** Lets the page's translation take what was drawn (its observer), send it (30 ms after the first text) and write the
 *  answers; and the add-ons' plans (a station at a time, off the drawing) be done. */
const settle = () => new Promise((r) => setTimeout(r, 250));
type Slot = (...a: never[]) => unknown;
/** An add-on switched on: what it contributes, by slot (each slot's last), and its layer. */
async function switchOn(file: string) {
  const slots = new Map<string, Slot[]>();
  backs.length = 0;
  const storage = new Map<string, string>();
  const ctx = {
    storage: { get: (k: string) => storage.get(k) ?? null, set: (k: string, v: string) => { storage.set(k, v); return true; }, remove: (k: string) => void storage.delete(k) },
    isOn: () => false, signal: new AbortController().signal, onDispose: nothing, listen: nothing,
    contribute: (slot: string, fn: Slot) => { slots.set(slot, [...(slots.get(slot) || []), fn]); },
    layer: (kind: string, o: { close: () => void }) => {
      let open = false;
      backs.push(o.close);
      return { kind, isOpen: () => open, open: () => { open = true; }, opened: nothing, out: nothing, closed: () => { open = false; }, close: () => { open = false; o.close(); } };
    },
  };
  await (await import(new URL(file, import.meta.url).href)).activate(ctx);
  return slots;
}
/** The add-on's layers' close(), as Back runs them. */
const backs: (() => void)[] = [];
/** What a screen reader says of an element: its aria-label, else its text, less what is hidden from it. */
const said = (e: FEl): string => e.getAttribute('aria-label') ?? e.childNodes.map((n) => (n instanceof FEl ? (n.getAttribute('aria-hidden') === 'true' ? '' : said(n)) : n.textContent)).join('');
/** The requests since the section began (each section's own: a leak earlier fails only its own checks), and the
 *  attributes the page's translation reads, that hold a word of a name (all of them start "Zqx"). */
let mark = 0;
const section = (title: string) => { console.log(title); mark = asked.length; };
const leaks = () => [...new Set(asked.slice(mark).filter((q) => /zqx/i.test(q)))];
const labelled = () => body.querySelectorAll('[aria-label], [title], [alt], [placeholder], [aria-valuetext]')
  .flatMap((e) => ['aria-label', 'title', 'alt', 'placeholder', 'aria-valuetext'].map((a) => e.getAttribute(a) || '')).filter((v) => /zqx/i.test(v));
const none = (what: string) => {
  check(!leaks().length, `${what}: no name in a translation request${leaks().length ? ` (asked: ${leaks().map((q) => JSON.stringify(q)).join(', ')})` : ''}`);
  check(!labelled().length, `${what}: no name in an aria-label, title or alt${labelled().length ? ` (${labelled().map((v) => JSON.stringify(v)).join(', ')})` : ''}`);
};
/** Somewhere on the page for what an add-on gives the journey sheet. */
const shelf = (...kids: unknown[]) => { const ol = new FEl('ol'); ol.append(...(kids as FNode[])); journeyEl.append(ol); return ol; };

// ---- an area: a valley station V, a lift's top TOP 2 km north, a run or trail down past a hut H. The journeys there
//      get off at a platform P 100 m east of TOP; the trip's via is a pin 8 m west of TOP ----
const O: LngLat = [7.4405, 46.9485]; // where the trip starts (Bern)
const KX = 111195 * Math.cos(46 * Math.PI / 180), KY = 111195;
const off = (ll: LngLat, e: number, n: number): LngLat => [ll[0] + e / KX, ll[1] + n / KY];
const V: LngLat = [8, 46], TOP: LngLat = [8, 46.0178], P = off(TOP, 100, 0), VIA = off(TOP, -8, 0);
const quay = (id: string, ll: LngLat, name: string): Quay => create(QuaySchema, { id, sloid: id, stationId: `st:${id}`, stationName: name, label: '', noun: QuayNoun.STOP,
  pos: coord(ll), precision: QuayPrecision.STATION, level: 0, modes: [Mode.BUS] });
type PointInit = MessageInitShape<typeof WalkPointSchema>;
const walkLeg = (kind: WalkKind, g: LngLat[], from: PointInit, to: PointInit, dep: number, durationS: number): Leg => create(LegSchema, { kind: { case: 'walk', value: create(WalkSchema, {
  kind, from, to, dep, arr: dep + durationS, durationS, distanceM: Math.round(G.lengthKm(g) * 1000), stairsUp: 0, stairsDown: 0, lifts: 0,
  escalators: 0, stepFree: true, approximate: false, geometry: pathOf(g), levels: g.map(() => ({ level: 0 })),
  steps: [{ kind: WalkStepKind.DEPART, text: 'Head north', distM: 50, durS: 40, from: 0, to: g.length - 1 }] }) } });
const rideLeg = (a: Quay, b: Quay, dep: number, arr: number): Leg => create(LegSchema, { kind: { case: 'ride', value: create(RideLegSchema, { tripId: '10', serviceDate: '2026-12-17',
  line: { name: '10', category: 'B', mode: Mode.BUS, operator: 'PostAuto' }, headsign: 'x', from: { seq: 1, quay: a, dep, aimedDep: dep, live: true }, intermediate: [],
  to: { seq: 2, quay: b, arr, aimedArr: arr, live: true }, geometry: '', live: LiveState.PREDICTED }) } });
const answer = (id: string, legs: Leg[], dep: number, arr: number) => create(PlanResponseSchema, { journeys: [{ id, dep, arr, durationS: arr - dep, transfers: 0, walkS: 0, walkM: 0, legs }] } as MessageInitShape<typeof PlanResponseSchema>);
const NOW = Math.floor(clock / 1000), DEP = NOW + 600, ARR = NOW + 1800, WALK = 300, STAY = 600;
/** The trip from O to the hut, through the via (`n`: the add-on's word in the names), as the journey list has it, and
 *  the engine's answers: to the valley and a long walk up (the list's own journeys); to the lift's top, getting off at
 *  P; and to P through the via, which walks there and back after the ride (WALK each way, STAY there). `atVia`: that
 *  journey's ride gets off at a stop A at the via instead, the engine with no walk to it, then STAY there and WALK on
 *  to P. */
async function trip(n: string, hut: LngLat, atVia = false) {
  const qO = quay('o' + n, O, `Zqx${n}ab Platz`), qV = quay('v' + n, V, `Zqx${n}tal Halt`), qP = quay('p' + n, P, `Zqx${n}Top Station`);
  answers.length = 0;
  answers.push({ to: hut, via: false, res: answer('direct', [rideLeg(qO, qV, DEP, ARR), walkLeg(WalkKind.EGRESS, [V, hut], { name: qV.stationName, pos: coord(V), quay: qV },
    { name: 'Hut', pos: coord(hut) }, ARR, 3600)], DEP, ARR + 3600) });
  answers.push({ to: TOP, via: false, res: answer('top', [rideLeg(qO, qP, DEP, ARR), walkLeg(WalkKind.EGRESS, [P, TOP], { name: qP.stationName, pos: coord(P), quay: qP },
    { name: 'Top', pos: coord(TOP) }, ARR, 60)], DEP, ARR + 60) });
  const qA = quay('a' + n, VIA, `Zqx${n}rast Halt`), on = walkLeg(WalkKind.FROM_VIA, [VIA, P], { name: qA.stationName, pos: coord(VIA), quay: qA },
    { name: qP.stationName, pos: coord(P), quay: qP }, ARR + STAY, WALK); // (leaving STAY after the ride: its wait)
  answers.push({ to: P, via: true, res: atVia ? answer('thru', [rideLeg(qO, qA, DEP, ARR), on], DEP, ARR + STAY + WALK) : answer('thru', [rideLeg(qO, qP, DEP, ARR),
    walkLeg(WalkKind.TO_VIA, [P, VIA], { name: qP.stationName, pos: coord(P), quay: qP }, { name: 'Via', pos: coord(VIA) }, ARR, WALK),
    walkLeg(WalkKind.FROM_VIA, [VIA, P], { name: 'Via', pos: coord(VIA) }, { name: qP.stationName, pos: coord(P), quay: qP }, ARR + WALK + STAY, WALK)], DEP, ARR + 2 * WALK + STAY) });
  const query = { mode: 'dep', date: '', time: '' }, origin = { ll: O, label: 'Zqxheim Weg 1' }, dest = { title: `Zqx${n}ziel Hütte`, lngLat: hut };
  const options = await J.plans(O, dest, query);
  Object.assign(S.journey, { origin, dest, query, options, via: { title: `Zqx${n}via Rast`, lngLat: VIA, stayS: STAY }, list: false, conn: null });
  return { origin, dest, query, options: options!, stop: qP.stationName };
}
/** The way on skis or by bike from P to the hut, with buffer and whole minutes, s (as the row times it). */
const upS = (s: number) => Math.ceil((s + 120) / 60) * 60;

console.log('German is on');
check(lang?.code === 'de', `the language kept is the app's (${lang?.code})`);

for (const kind of ['ski', 'mtb'] as const) {
  const ski = kind === 'ski', n = kind, Kind = ski ? 'Ski' : 'Ride';
  const AREA = `Zqx${n} Arena`;
  // the area: test_ski.mts's and test_mtb.mts's, a gondola up (it takes bikes), its names made up
  const H: LngLat = ski ? [8.012, 46.009] : [8.004, 46.009];
  const area = ski
    ? { n: AREA, b: [7.99, 46, 8.02, 46.02], places: [{ n: `Zqx${n}hut`, k: 'restaurant', c: H }], lifts: [{ n: `Zqx${n}lift`, k: 'gondola', c: [V, [8, 46.009], TOP] }],
      pistes: [{ n: 'Red', d: 'intermediate', c: [[8.0003, 46.018], ...[0, .25, .5, .75].map((t) => [8.012, 46.018 - t * .018]), [8.0003, 46.0001]] }] } as SkiArea
    : { n: AREA, b: [7.99, 46, 8.04, 46.02], places: [{ n: `Zqx${n}hut`, k: 'restaurant', c: H }], lifts: [{ n: `Zqx${n}lift`, k: 'gondola', c: [V, TOP] }],
      trails: [{ n: 'Flow', k: 'path', d: 2, o: 1, c: [[8, 46.018, 1400], [8.004, 46.009, 1200], [8, 46, 1000]] }] } as MtbArea;
  files.set(`${kind}/areas.json`, [{ id: 'zqx', n: AREA, b: area.b }]);
  files.set(`${kind}/zqx.json`, area);
  const trails0 = ski ? [] : [...(area as MtbArea).trails]; // (the trails, for a start picked at the end)
  files.set('ski/maps.json', { zqx: { url: 'https://lifts.test/map.jpg', w: 1000, h: 800, p: [[8, 46, 100, 700], [8.012, 46.009, 600, 400], [8, 46.0178, 200, 100]] } });
  const slots = await switchOn(`../src/extensions/${kind}/index.ts`);
  const thereRow = slots.get('journey.optionRows')![1] as unknown as (t: object) => FEl | null;
  const ends = slots.get('journey.ends')![0] as unknown as (e: object) => FEl[] | null;

  section(`${Kind} there (${kind}): the journeys to the lift's top, its stop 100 m off, the via at the top`);
  const t = await trip(n, H);
  check(!!t.options, 'the journeys to the hut planned');
  let row: FEl | null = null;
  for (let i = 0; i < 40 && !row; i++) { row = thereRow(t); if (!row) await settle(); }
  check(!!row && said(row).includes(`${Kind} there from ${t.stop}`), `the row offers it from the stop (${row && said(row)})`);
  // the arrival: the journey to P through the via (its walks there and back, its stay), then the way from P
  const way = ski ? skiRouteOptions(area as SkiArea, P, H, SKI_PREFS.kmh).at(-1)! : mtbRouteOptions(area as MtbArea, P, H, MTB_PREFS.kmh, MTB_PREFS.climb).at(-1)!;
  const arr = JS.fmtTime(Math.ceil(((ARR + 2 * WALK + STAY) * 1000 + upS(way.s) * 1000) / 60_000) * 60_000);
  const early = JS.fmtTime(Math.ceil(((ARR + STAY) * 1000 + upS(way.s) * 1000) / 60_000) * 60_000);
  check(!!row && said(row).includes(`arrive ${arr}`), `it arrives as the journeys through the via do, the walks to it and back in: ${arr} (not ${early}; the row: ${row && said(row)})`);
  {
    // the journey through the via getting off at A, by the via (the engine with no walk to it), its stay, then the walk
    // on to P: the row from P (where the way starts, and the tap goes), arriving with that walk in
    const keep = { ...S.journey }, kept = [...answers];
    const ta = await trip(n, H, true);
    let r2: FEl | null = null;
    for (let i = 0; i < 40 && !r2; i++) { r2 = thereRow(ta); if (!r2) await settle(); }
    const arr2 = JS.fmtTime(Math.ceil(((ARR + STAY + WALK) * 1000 + upS(way.s) * 1000) / 60_000) * 60_000);
    check(!!r2 && said(r2).includes(`${Kind} there from ${t.stop}`) && said(r2).includes(`arrive ${arr2}`),
      `getting off by the via, walking on to P after the stay: from P, arriving ${arr2} (the row: ${r2 && said(r2)})`);
    // (a via 15 m from P, a pin by the platform: kept, all of its stay; whether the trip to P can go through it is the
    // engine's to say)
    const pin = { title: 'Pin', lngLat: off(P, 15, 0), stayS: STAY };
    (S.journey as { via: object | null }).via = pin;
    viaSet.length = 0;
    r2?.querySelector('button')?.click();
    const to = (S.journey.dest as { lngLat?: LngLat } | null)?.lngLat;
    check(!!to && G.lengthKm([to, P]) < 0.001, `tapped: the trip to P (${to && Math.round(G.lengthKm([to, P]) * 1000)} m from it)`);
    check(viaSet.length === 0 && (S.journey as { via: object | null }).via === pin, `…a via 15 m from P kept, all of its stay, not set aside (${JSON.stringify(viaSet)})`);
    Object.assign(S.journey, keep);
    answers.splice(0, answers.length, ...kept);
  }
  shelf(row);
  await settle();
  none('the row');

  section(`${Kind} there tapped: the way in the journey's timeline`);
  row?.querySelector('button')?.click();
  await settle();
  const time = (ARR + 2 * WALK + STAY) * 1000;
  const got = ends({ conn: t.options.best, at: 'end', time }) || [];
  const card = got[0]?.querySelector('.walk-sum');
  check(!!card && !card.hasAttribute('aria-label'), 'its card: no aria-label (it would hold the name)');
  const text = card ? said(card) : '';
  const going = ski ? `Ski to ${t.dest.title}, ` : `Ride to ${t.dest.title}, `, tail = ski ? '. Show the way on skis' : '. Show the way by bike';
  check(text.startsWith(going) && text.endsWith(tail) && / min, /.test(text), `said whole: the name, the time, the kind, what it does (${text})`);
  check(!!card && namesKept(card, body, t.dest.title).ok, 'a screen reader hears the name from text kept from the translation');
  check(got.at(-1)?.querySelector('.tl-name strong')?.textContent === t.dest.title, 'the hut\'s row by its name');
  shelf(...got);
  await settle();
  none('the timeline');

  section(`its card opened: the route panel, from the lift's top stop`);
  card?.click();
  await settle();
  const panel = body.querySelector(`.${kind}-panel`);
  const head = panel?.querySelector(`.${kind}-title small`)?.textContent ?? '';
  check(head.includes(t.stop), `the panel says where from (${head})`);
  none('the panel');

  section('no way from there (its runs or trails gone): the panel and the timeline say why');
  if (ski) (area as SkiArea).pistes = []; else (area as MtbArea).trails = [];
  panel?.querySelector(`.${kind}-speed button`)?.click(); // (another speed: planned again)
  await settle();
  const note = panel?.querySelector(`.${kind}-note`)?.textContent ?? '';
  check(note.includes(t.stop), `the panel: no way there from the stop (${note})`);
  const why = (ends({ conn: t.options.best, at: 'end', time }) || []).map((e) => e.textContent).join(' | ');
  check(why.includes(t.stop), `the timeline: none from it (${why})`);
  shelf(...(ends({ conn: t.options.best, at: 'end', time }) || []));
  await settle();
  none('no way');

  if (ski) {
    section('the piste map, in the area');
    (slots.get('position')![0] as unknown as (f: object) => void)({ ll: H, t: clock, acc: 10 });
    await settle();
    body.querySelector('.ski-map-btn')?.click();
    const dialog = body.querySelector('dialog.ski-map');
    const name = dialog?.querySelector(`[id="${dialog.getAttribute('aria-labelledby')}"]`);
    check(!!dialog && !!name && name.textContent.includes(AREA), `the map named by its area (${name?.textContent})`);
    const img = dialog?.querySelector('img');
    const pic = img ? namesKept(img, body, AREA) : { ok: false, said: '' };
    check(pic.ok && !img!.getAttribute('alt'), `the map's picture: a screen reader hears the area's name, as written (${pic.said})`);
    await settle();
    none('the piste map');
    dialog?.close();
  }

  section('a route to the hut from outside the area: the panel says which area');
  LOC.onPosition({ coords: { longitude: O[0], latitude: O[1], accuracy: 10 }, timestamp: clock });
  const go = (slots.get('place.actions')![0] as unknown as (p: object) => FEl | null)({ title: t.dest.title, lngLat: H, where: 'popup' });
  go?.click();
  await settle();
  const out = body.querySelector(`.${kind}-panel .${kind}-note`)?.textContent ?? '';
  check(out.includes(AREA), `not in the area: by its name (${out})`);
  none('outside the area');

  section('a start picked: the toast says its names as written, our words ("Dropped pin", "Gondola, top", "top") translated');
  {
    if (!ski) (area as MtbArea).trails = trails0;
    const M: { startWords(e: object): unknown[]; liftTopEnd(id: string, l: { n?: string; k: string }, top: LngLat): object } = await import(new URL(`../src/extensions/${kind}/index.ts`, import.meta.url).href);
    const tap = ski ? 'Now tap a restaurant or a lift, or hold a spot on the slopes.' : 'Now tap a place or a lift, or hold a spot near a trail.';
    const want = (...p: unknown[]) => JSON.stringify(['Start:', ...p, tap]);
    const named = JSON.stringify(M.startWords(M.liftTopEnd('zqx', { n: `Zqx${n}bahn`, k: 'gondola' }, TOP)));
    const unnamed = JSON.stringify(M.startWords(M.liftTopEnd('zqx', { k: 'gondola' }, TOP)));
    check(named === want({ asIs: `Zqx${n}bahn,` }, 'top.'), `a named lift's top: its name as written, "top" ours (${named})`);
    check(unnamed === want('Gondola, top.'), `an unnamed lift's top: all ours (${unnamed})`);
    backs[0](); // (the route panel closed: no route, so a start picked is said in a toast)
    toasts.length = 0;
    const at = (ll: LngLat) => LOC.onPosition({ coords: { longitude: ll[0], latitude: ll[1], accuracy: 10 }, timestamp: clock += 5000 });
    at(ski ? TOP : H); // (you on the slopes: from Bern, core's menu, its To here)
    const press = (slots.get('map.press')![0] as unknown as (ll: LngLat) => { pin: string; run(): void }[] | null)(ski ? TOP : H);
    press?.find((x) => x.pin === 'from')?.run();
    const pin = JSON.stringify(toasts.at(-1));
    check(pin === want('Dropped pin.'), `a spot held on the map: "Dropped pin" ours (${pin})`);
    at(O);
  }
}

section('the 3D stations add-on: a platform\'s "3D station layout", which names its station');
{
  const slots = await switchOn('../src/extensions/station-3d/index.ts');
  const b = (slots.get('platform.views')![0] as unknown as (p: object) => FEl | null)({ uic: '8599999', edge: { ref: '7', ll: O }, whole: false });
  check(!!b && !b.hasAttribute('aria-label') && said(b) === `Show the 3D station layout of ${STATION}`, `said whole, in no aria-label (${b && said(b)})`);
  check(!!b && b.textContent.endsWith('3D station layout'), 'what it shows: "3D station layout"');
  check(!!b && namesKept(b, b, STATION).ok, `a screen reader hears the station's name, as written (${b && namesKept(b, b, STATION).said})`);
  shelf(b);
  await settle();
  none('the 3D station layout');
}

section('the 3D view opened: named by its station, as written');
let SV: { StationView: { open(o: object): void }; stopTile(s: object, same: boolean): unknown[]; fromOption(k: string, name: string): FEl };
{
  (globalThis as Record<string, unknown>).STATION3D = { zqx: { name: STATION, levels: [] } };
  fake('../lazy.ts', { load: () => new Promise(nothing), reloadNote: () => '' }); // (the page's bundle: none here)
  SV = await import(new URL('../src/station-view.ts', import.meta.url).href);
  SV.StationView.open({ key: 'zqx' }); // (no WebGL here: it says so, named all the same)
  await settle();
  const root = body.querySelector('.stv');
  const n = root ? namesKept(root, body, STATION) : { ok: false, said: '' };
  check(!!root && n.ok && !root.hasAttribute('aria-label'), `a screen reader hears "3D view of" the station, its name as written (${n.said})`);
  none('the 3D view');
}

section('the 3D view\'s "Find your way": the stops and ways out of Samstagern, Winterthur Hegi, Bern Bümpliz Nord and Aathal');
{
  // the stations' own models (stations3d/*.js), their tram and bus stops' tiles as the picker draws them (stopTile())
  for (const key of ['samstagern', 'winterthur-hegi', 'buempliz-nord', 'aathal']) {
    new Function(fs.readFileSync(new URL(`../stations3d/${key}.js`, import.meta.url), 'utf8'))();
  }
  const models = (globalThis as unknown as { STATION3D: Record<string, { stops: { mode: string; ref?: string; name: string }[]; entrances?: { name: string }[] }> }).STATION3D;
  const cases: [string, string, string][] = [['samstagern', 'Samstagern, Bahnhof', '(eastbound)'], ['samstagern', 'Samstagern, Bahnhof', '(westbound)'],
    ['winterthur-hegi', 'Winterthur Hegi, St. Gallerstr', '(eastbound)'], ['winterthur-hegi', 'Winterthur Hegi, St. Gallerstr', '(westbound)'],
    ['buempliz-nord', 'Bern Bümpliz Nord, Bahnhof', '(across the road)']];
  for (const [key, name, words] of cases) {
    const s = models[key].stops.find((x) => x.mode !== 'train' && x.name === `${name} ${words}`);
    check(!!s, `${key}: its stop "${name} ${words}"`);
    if (!s) continue;
    mark = asked.length;
    const tiles = [true, false].map((same) => { const b = new FEl('button'); b.append(...(SV.stopTile(s, same) as unknown as FNode[])); return b; });
    shelf(...tiles);
    await settle();
    const sent = asked.slice(mark);
    // (the stand-in for Google puts "de: " before what it translates; one translated before comes from the cache)
    check(tiles.every((b) => b.textContent.includes(`de: ${words}`)) && !sent.some((q) => q.includes(name.split(',')[0])),
      `${key}: "${words}" translated whole, the names not (${tiles[0].textContent}; asked: ${sent.map((q) => JSON.stringify(q)).join(', ')})`);
    check(tiles.every((b) => namesKept(b, body, name).ok), `${key}: its whole name said, as written (${tiles.map((b) => namesKept(b, body, name).said).join(' | ')})`);
  }
  // Aathal's way out all in our words: its "From" option translated; one with a street's name in it: as written
  const ways = (models.aathal.entrances || []).map((e) => e.name);
  check(ways.includes('Station forecourt (parking)') && SV.fromOption('e:Station forecourt (parking)', 'Station forecourt (parking)').getAttribute('translate') !== 'no'
    && SV.fromOption('e:Bahnhof Süd (south underpass)', 'Bahnhof Süd (south underpass)').getAttribute('translate') === 'no', 'Aathal: "Station forecourt (parking)" translated in From; a way out with a street\'s name: as written');
}

section('a station\'s places and ways out (stations3d/*.solid.js): our words in them translated, the names not');
{
  const parts = (s: string) => placeWords(s).map((p) => (typeof p === 'string' ? `[${p}]` : p.name)).join('');
  for (const [text, want] of [
    ['Main underpass', '[Main underpass]'], ['RBS station', 'RBS [station]'], ['Bahnhofshalle', 'Bahnhofshalle'],
    ['Bahnhof Süd (south underpass)', 'Bahnhof Süd [(south underpass)]'], ['Rue de la Gare underpass', 'Rue de la Gare [underpass]'],
    ['Passage des Grottes', 'Passage des Grottes'], ['Bahnhofplatz / Main underpass (north)', 'Bahnhofplatz / [Main underpass (north)]'],
    ['Bahnhof West (ASm Platform 7/8)', 'Bahnhof West (ASm [Platform 7/8)]'], ['Lower Bahnhofplatz', 'Lower Bahnhofplatz'],
    // (a stop's side, the 3D view's stops to pick: Rikon's; a way out all in our words: Aathal's)
    ['Rikon im Tösstal, Bahnhof (towards south-east)', 'Rikon im Tösstal, Bahnhof [(towards south-east)]'], ['Station forecourt (parking)', '[Station forecourt (parking)]'],
  ]) check(parts(text) === want, `${text}: ${parts(text)}`);
}

console.log(`${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
