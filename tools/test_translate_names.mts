// Test that a place's name never goes to Google Translate (src/translate.ts) from the journey sheet: a via or a
// destination can be a home address or a place of your own (docs/development.md: no place name in an aria-label, names
// kept out of the page's translation). German is picked as the app keeps it (its stored key), translate.ts runs as it
// is against a small stand-in for the page (below: only what translate.ts and the sheet use of the DOM), and a journey
// through a via place is planned and drawn as the app does it (KanteJourney.plans(), buildSteps(), renderSheet(),
// a GPS fix through onPosition(), a walking direction stepped to and said by announce()). The app's own German
// (src/i18n/de.json) is served as the app has it: what it does not know goes to Google, and a name would show. What
// is checked: no request holds a word of the names; the words around them come from the app's own German (offline,
// never Google); and a card to a platform is still one text that German knows ("Zu Gleis 7 gehen"). The vehicle to
// pick, the ladder's change and the Follow button still say their names to a screen reader, from text kept from the
// translation (tools/a11y-name.mts).
// The modules are imported as they are, with the parts of the page they import stubbed. Offline; exit code 1 on any
// failure.
//
//   node --experimental-test-module-mocks tools/test_translate_names.mts
import fs from 'node:fs';
import { mock } from 'node:test';
import { create, type MessageInitShape } from '@bufbuild/protobuf';
import { LiveState, Mode, QuayNoun, QuayPrecision, WalkKind, WalkStepKind, coord, pathOf, type Leg, type Quay, type WalkPointSchema } from '../src/kante-api.ts';
import { LegSchema, PlanResponseSchema, QuaySchema, RideLegSchema, TripSchema, WalkSchema } from '../src/gen/kante/v1/engine_pb.js';
import { useBackend } from '../src/store.ts';
import { LANGUAGE } from '../src/storage-names.ts';
import { namesKept } from './a11y-name.mts';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

// The names: made up, so that no word of them is in the app's own text
const VIA = 'Zqxvia Privatweg 7', DEST = 'Yqwziel Geheimgasse 3', FROM = 'Xqwstart Heimweg 1';
const NAME_WORDS = [VIA, DEST, FROM].flatMap((n) => n.toLowerCase().split(' ').filter((w) => w.length > 3));

// ---- the page: elements, text, attributes, and the changes a MutationObserver is told of ----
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
}
class FText extends FNode {
  nodeType = 3;
  text: string;
  constructor(text: string) { super(); this.text = text; }
  get data() { return this.text; }
  set data(v: string) { this.text = v; changed(this, { type: 'characterData', target: this }); }
  get textContent() { return this.text; }
}
/** A selector as translate.ts and the sheet write them: tag, .class, [attr], [attr="v"], ' ' and '>', comma lists. */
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
class FEl extends FNode {
  nodeType = 1;
  tagName: string;
  childNodes: FNode[] = [];
  attrs = new Map<string, string>();
  // shortcut: data-… and style are not attributes here (no selector of the test reads them), mirror them if one does
  dataset: Record<string, string> = {};
  style = { setProperty: () => {}, removeProperty: () => {} } as Record<string, unknown>;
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
  append(...kids: (FNode | string)[]) {
    // (a fragment gives its children)
    const nodes = kids.flatMap((k) => (typeof k === 'string' ? [new FText(k)] : k instanceof FEl && k.tagName === '#fragment' ? [...k.childNodes] : [k]));
    for (const n of nodes) {
      if (n.parentNode) n.parentNode.childNodes.splice(n.parentNode.childNodes.indexOf(n), 1);
      n.parentNode = this;
      this.childNodes.push(n);
    }
    if (nodes.length) changed(this, { type: 'childList', addedNodes: nodes });
  }
  prepend(...kids: (FNode | string)[]) {
    const had = this.childNodes;
    this.childNodes = [];
    this.append(...kids);
    this.childNodes.push(...had);
  }
  remove() {
    if (this.parentNode) this.parentNode.childNodes.splice(this.parentNode.childNodes.indexOf(this), 1);
    this.parentNode = null;
  }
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
  // Only what kIcon() writes: one element (an <svg>, which the page's translation never reads into)
  set innerHTML(html: string) {
    const m = /^<([a-z]+)(?: class="([^"]*)")?/.exec(html);
    if (!m) throw new Error(`the test's page does not read this HTML: ${html.slice(0, 60)}`);
    const e = new FEl(m[1]);
    if (m[2]) e.className = m[2];
    this.content = { firstChild: e };
  }
  get outerHTML(): string {
    const attrs = [...this.attrs].map(([k, v]) => ` ${k}="${v}"`).join('');
    return `<${this.tagName}${attrs}>${this.childNodes.map((n) => (n instanceof FEl ? n.outerHTML : n.textContent)).join('')}</${this.tagName}>`;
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
  addEventListener() {}
  focus() {}
  getBoundingClientRect() { return { top: 0, bottom: 0, left: 0, right: 0, width: 0, height: 0 }; }
}
class FButton extends FEl {}
const html = new FEl('html'), body = new FEl('body');
html.append(body);
/** The page's elements with an id: those of index.html the modules ask for, made as they are asked for (the language
 *  picker's of translate.ts stay outside the page: it only fills them). */
const byId = new Map<string, FEl>();
const el = (tag: string, id: string, attrs: Record<string, string> = {}) => {
  const e = new FEl(tag);
  e.id = id;
  for (const k in attrs) e.setAttribute(k, attrs[k]);
  byId.set(id, e);
  return e;
};
// (as index.html has them: the sheet's three parts, and the live region, which is marked translate="no")
const jHead = el('div', 'jHead'), jBody = el('div', 'jBody'), jFoot = el('div', 'jFoot'), journeyEl = el('section', 'journey');
journeyEl.append(jHead, jBody, jFoot);
const srSay = el('p', 'srSay', { class: 'sr-only', role: 'status', translate: 'no' });
body.append(journeyEl, srSay);
const NodeFilter = { SHOW_ELEMENT: 1, SHOW_TEXT: 4, FILTER_ACCEPT: 1, FILTER_REJECT: 2 };
const page = {
  body, documentElement: html, activeElement: body, currentScript: null,
  createElement: (tag: string) => (tag === 'button' ? new FButton(tag) : new FEl(tag)),
  createDocumentFragment: () => new FEl('#fragment'),
  getElementById: (id: string) => byId.get(id) || el('div', id),
  // shortcut: the nodes are listed when the walker is made (translate.ts changes none while it walks)
  createTreeWalker: (root: FEl, _show: number, filter?: { acceptNode(n: FNode): number }) => {
    const list = root.below(filter && ((n) => filter.acceptNode(n) === NodeFilter.FILTER_REJECT));
    let i = 0;
    return { currentNode: root as FNode, nextNode() { return (this.currentNode = list[i++] || null!) || null; } };
  },
  addEventListener: () => {},
};

// ---- Google Translate, and the app's own German: every request kept ----
/** Each text asked of Google Translate (a request's q values). */
const asked: string[] = [];
const DE: Record<string, string> = JSON.parse(fs.readFileSync(new URL('../src/i18n/de.json', import.meta.url), 'utf8'));
/** What a text becomes: the app's own German, else Google's answer here. */
const tr = (en: string) => DE[en] ?? `de: ${en}`;
const fetched = async (url: unknown, init?: { body?: URLSearchParams }) => {
  if (String(url).endsWith('/i18n/de.json')) return { ok: true, status: 200, json: async () => DE };
  if (!String(url).startsWith('https://translate.googleapis.com/')) return { ok: false, status: 404, json: async () => ({}) };
  const q = new URLSearchParams(init!.body).getAll('q');
  asked.push(...q);
  return { ok: true, status: 200, json: async () => q.map((t) => `de: ${t}`) };
};
const stored = new Map<string, string>();
useBackend({ getItem: (k) => stored.get(k) ?? null, setItem: (k, v) => void stored.set(k, v), removeItem: (k) => void stored.delete(k) });
stored.set(LANGUAGE, 'de'); // German, as Settings › Language keeps it
const nothing = () => {};
Object.assign(globalThis, { document: page, window: globalThis, location: { href: 'https://app.test/' }, Node: { TEXT_NODE: 3, ELEMENT_NODE: 1 }, NodeFilter,
  MutationObserver: Observer, HTMLElement: FEl, HTMLButtonElement: FButton, Element: FEl, fetch: fetched, addEventListener: nothing, innerHeight: 800,
  requestAnimationFrame: (f: () => void) => f() });

// ---- the page around the modules tested, stubbed ----
const APP = new URL('../src/app/', import.meta.url);
const [major, minor] = process.versions.node.split('.').map(Number);
const hasExports = major > 25 || (major === 25 && minor >= 9) || (major === 24 && minor >= 15);
const fake = (file: string, exports: Record<string, unknown>) => mock.module(new URL(file, APP).href,
  (hasExports ? { exports } : { namedExports: exports }) as Parameters<typeof mock.module>[1]);
const O: LngLat = [7.4405, 46.9485];
const KX = 111195 * Math.cos(O[1] * Math.PI / 180), KY = 111195;
const at = (e: number, n: number): LngLat => [O[0] + e / KX, O[1] + n / KY];
const marker = { remove: nothing, setLngLat: nothing, _map: null };
const dest = { _map: {} as object | null, at: O, getLngLat: () => ({ toArray: () => dest.at }), remove: nothing };
let follow = nothing;
fake('map.ts', { map: { flyTo: nothing, jumpTo: nothing, getZoom: () => 16, isZooming: () => false, on: nothing }, dropPadding: nothing, CH_BOUNDS: [[5.9, 45.8], [10.5, 47.9]], LAST_LOCATION_KEY: { set: nothing } });
fake('overlays.ts', { refreshOverlays: nothing });
fake('menu.ts', { menu: { getBoundingClientRect: () => ({ bottom: 0 }) } }); // (where the sheet stands: sheet.ts placeSheet())
fake('search.ts', { destMarker: dest, startMarker: marker, inputs: { from: {} }, wrap: null });
fake('search-pins.ts', { clearPlacePins: nothing, render: nothing });
fake('trip-ends.ts', { blurSearch: nothing, setField: nothing, setFollowing: nothing, setPlanOpen: nothing, setVia: nothing, dropVia: nothing, topUiBottom: () => 0 });
fake('pins.ts', { armPin: nothing, pinMenu: marker });
fake('journey-map.ts', { jBody, jFoot, jHead, jHandle: el('div', 'jHandle'), journeyEl, setRoute: nothing, refreshRouteHighlight: nothing });
fake('platforms.ts', { PLATFORMS: new Map(), platformKey: () => '' });
fake('sprites.ts', { INK: '#000' });
fake('live-engine.ts', { rideTrip: () => null, livePoll: nothing, liveStale: () => null });
fake('live-vehicles.ts', { vehShowsTrip: () => false, levelShort: String, platformOf: (c: { quay?: Quay }) => c.quay?.label || '–', platformWord: () => 'Platform',
  splitPlatform: (s: string) => ({ num: s }), vehUpdate: nothing,
  cap: (s: string) => s, compassWord: () => 'north' });
fake('station-walk.ts', { s3Plan: () => null, s3Prefs: () => ({}) });
/** The vehicles found near you (pill.ts nearTrips()), and how they rank as the one you are on (ride-detect.ts rank()). */
let near: object | null = null, ranking: object = { ranked: [], pace: 'still' };
fake('pill.ts', { candidateOf: () => null, fitJourney: nothing, fitStep: nothing, goToStep: nothing, nearTrips: async () => near, renderBar: nothing,
  // (a journey opened: on show, its steps built, as pill.ts has it; the sheet is drawn by the test)
  renderJourney: (conn: object, title: string) => Object.assign(S.journey, { conn, steps: JS.buildSteps(conn, title) }), retryJourney: nothing,
  startJourney: nothing, tripKey: (t?: { tripId?: string }) => t?.tripId ?? '', updatePillTimes: nothing, updateProgress: () => follow() });
fake('time-picker.ts', { closeTimeSheet: nothing, updateWhenChip: nothing, rememberMode: nothing });
fake('journey-nav.ts', { planClosed: nothing, tripClosed: nothing, tripOpened: nothing, followLayer: { isOpen: () => false, close: nothing } });
fake('heading.ts', { noteFix: nothing, startHeading: nothing, walkCourse: () => null });
fake('boarding-strip.ts', { boardingStrip: () => null });
fake('ride-detect.ts', { RIDE_DETECT: { rank: () => ranking, recentFixes: () => [], headingOf: () => null, snapshot: () => null } });
fake('journey-actions.ts', { fareRow: () => null, focusDir: nothing, journeyHeadline: () => '', overview: nothing, shareJourney: nothing, sharedWhen: () => '', showQuay: nothing,
  startFollowing: nothing, ticketLink: () => null });
fake('journey-copy.ts', { copyFor: () => null, planChanged: nothing });
fake('vehicle-follow.ts', { followsRide: () => false, stopFollowing: nothing, toggleRide: nothing, vehicleFollowing: () => false });
fake('follow-cam.ts', { followCamOn: () => false });
fake('saved-journeys-ui.ts', { refreshSave: nothing, saveButton: () => null });
// (leeway.ts: stubbed, until section 9 draws its ladder and other ways with the real one, put in `lw`)
const LW: Record<string, (...a: never[]) => unknown> = { ladderBlock: () => null, ladderOf: () => [], laddersAround: () => ({ before: null, after: null }),
  ownStops: (s: { stops: unknown[] }) => [0, s.stops.length - 1], rideWays: () => null };
let lw = LW;
fake('leeway.ts', Object.fromEntries(Object.keys(LW).map((k) => [k, (...a: never[]) => lw[k](...a)])));
fake('trip-reminders.ts', { leaveSet: () => false, offerLeave: () => false, toggleLeave: async () => null, syncLeave: nothing, syncOngoing: nothing, cancelReminders: nothing });
fake('../alight-buzz.ts', { buzzAtStop: nothing });
fake('../pricing-history.ts', { PRICING_HISTORY: { onChange: nothing } });
fake('../layers.ts', { LAYERS: { kind: () => ({ isOpen: () => false, open: nothing, opened: nothing, close: nothing, closed: nothing, out: nothing }) } });
/** What each toast said. */
const toasts: string[] = [];
fake('../toast.ts', { showToast: (m: unknown) => { toasts.push(typeof m === 'string' ? m : JSON.stringify(m)); }, appSettingsAction: () => null });
fake('../walk-pace.ts', { WALK_PACE: { fix: nothing, attach: nothing } });
fake('../live.ts', { KANTE_LIVE: { runOrWait: () => ({ text: 'Time to spare', level: 'ok' }), liveInfoOf: () => null, advance: () => null, rideKm: () => null, depMeasured: () => false,
  journeyLike: (line: object) => line } });
const prefs = { walkKmh: 4.68, stepFree: false, fewerStairs: false, noEscalators: false, wheelchair: false, extraChangeMin: 0, maxWalkMin: 20 };
fake('../settings.ts', { SETTINGS: { prefs: () => prefs, transportations: () => [], journey: () => ({}) } });
let planned: object | null = null;
/** What the engine was asked to plan (the via, as a journey from on board asks for it). */
const plansAsked: { via?: { stayS: number }[] }[] = [];
/** The engine down for the next request. */
let downNext = false;
/** The engine's meta (its timetable's last day). */
let meta: object | null = null;
fake('../engine.ts', { KANTE: { base: '', available: () => true, has: () => true, uicOf: () => null, failure: () => null, ok: () => true, ready: async () => meta,
  plan: async (body: (typeof plansAsked)[number]) => {
    plansAsked.push(body);
    if (downNext) { downNext = false; throw Object.assign(new Error('down'), { reason: 'down' }); }
    return planned;
  }, walk: () => new Promise(nothing) } });
fake('../station3d.ts', { Station3D: { loadData: () => Promise.resolve({}), preload: nothing, setUser: nothing }, indoor: { nav: null },
  stationRouter: () => ({ route: () => null, toLngLat: nothing }) });
class Marker { _map: object | null = null; setLngLat() { return this; } addTo() { this._map = {}; return this; } remove() { return this; } }
mock.module('maplibre-gl', (hasExports ? { exports: { Marker } } : { namedExports: { Marker } }) as Parameters<typeof mock.module>[1]);

// ---- the modules tested ----
const load = (file: string) => import(new URL(file, APP).href);
const J: { plans(fromLL: LngLat, dest: { lngLat: LngLat }): Promise<{ best: object } | null> } = (await load('../engine-journey.ts')).KanteJourney;
const JS: { buildSteps(conn: object, destTitle: string): { type: string; via?: string }[]; applyLiveTimes(steps: object[]): void } = await load('journey-steps.ts');
const LOC: { onPosition(pos: { coords: { longitude: number; latitude: number; accuracy: number }; timestamp: number }): void } = await load('location.ts');
const TR: { trackJourney(): void } = await load('tracking.ts');
const SH: { openDirs: Set<number>; openWays: Set<string> } = await load('sheet.ts');
const SC: { renderSheet(): void; renderHead(force?: boolean): void; walkDirections(st: object): { text: string; name?: string }[]; findOnboard(): Promise<void>;
  pickOnboard(p: object): Promise<void>; onboardState(): { kind: string; picks?: object[] }; loadMoreJourneys(dir: string): Promise<void> } = await load('sheet-content.ts');
const G: { lengthKm(cs: LngLat[]): number } = await load('../geo.ts');
const S: { journey: { steps: object[]; conn: object | null; list: boolean; from: string; dest: object | null; via: object | null; options: object | null; req: number }; tracking: { track: { i: number } | null; geoVersion: number };
  sheet: { focus: { step: number; dir: number } | null } } = await load('state.ts');
follow = () => TR.trackJourney();
// translate.js, the plain script beside the page's modules: it finds German kept, and watches the page from here on
await load('../translate.ts');
const lang = (globalThis as { APP_LANG?: { code: string } }).APP_LANG;

let clock = Math.floor(Date.now() / 60000) * 60000;
Date.now = () => clock;
/** Lets the page's translation take what was drawn (its observer), send it (30 ms after the first text) and write the
 *  answers; and what is said be said (announce(): 120 ms). */
const settle = () => new Promise((r) => setTimeout(r, 250));

// ---- the journey: on foot to the via place (120 m east), on from it to the stop Q, a bus to R, on foot to the pin ----
const V = at(120, 0), Q = at(300, 0), R0 = at(300, -500), PIN = at(300, -520);
const quay = (id: string, ll: LngLat, name: string, label = ''): Quay => create(QuaySchema, { id, sloid: id, stationId: `st:${id}`, stationName: name, label, noun: QuayNoun.STOP,
  pos: coord(ll), precision: QuayPrecision.STATION, level: 0, modes: [Mode.BUS] });
type PointInit = MessageInitShape<typeof WalkPointSchema>;
const walkLeg = (kind: WalkKind, g: LngLat[], from: PointInit, to: PointInit, dep: number, durationS: number): Leg => create(LegSchema, { kind: { case: 'walk', value: create(WalkSchema, {
  kind, from, to, dep, arr: dep + durationS, durationS, distanceM: Math.round(G.lengthKm(g) * 1000), stairsUp: 0, stairsDown: 0, lifts: 0,
  escalators: 0, stepFree: true, approximate: false, geometry: pathOf(g), levels: g.map(() => ({ level: 0 })),
  steps: [{ kind: WalkStepKind.DEPART, text: 'Head east', distM: 50, durS: 40, from: 0, to: g.length - 1 }] }) } });
const qQ = quay('q', Q, 'Bern, Zytglogge', '7'), qR = quay('r', R0, 'Bern, Kornhausplatz');
const NOW = Math.floor(clock / 1000) + 120, STAY = 600, DEP = NOW + 100 + STAY + 200;
planned = create(PlanResponseSchema, { journeys: [{ id: 'j1', dep: NOW, arr: DEP + 320, durationS: DEP + 320 - NOW, transfers: 0, walkS: 260, walkM: 320, legs: [
  walkLeg(WalkKind.TO_VIA, [O, at(60, 0), V], { name: 'Start', pos: coord(O) }, { name: VIA, pos: coord(V) }, NOW, 100),
  walkLeg(WalkKind.FROM_VIA, [V, Q], { name: VIA, pos: coord(V) }, { name: qQ.stationName, pos: coord(Q), quay: qQ }, NOW + 100 + STAY, 140),
  create(LegSchema, { kind: { case: 'ride', value: create(RideLegSchema, { tripId: '10', serviceDate: '2026-11-24', line: { name: '10', category: 'B', mode: Mode.BUS, operator: 'BERNMOBIL' }, headsign: 'x',
    from: { seq: 1, quay: qQ, dep: DEP, aimedDep: DEP, live: true }, intermediate: [], to: { seq: 2, quay: qR, arr: DEP + 300, aimedArr: DEP + 300, live: true },
    geometry: '', live: LiveState.PREDICTED }) } }),
  walkLeg(WalkKind.EGRESS, [R0, PIN], { name: qR.stationName, pos: coord(R0), quay: qR }, { name: DEST, pos: coord(PIN) }, DEP + 300, 20),
] }] } as MessageInitShape<typeof PlanResponseSchema>);
const via = { title: VIA, lngLat: V, stayS: STAY };
Object.assign(S.journey, { via, dest: { title: DEST, lngLat: PIN }, from: FROM });
const o = await J.plans(O, { lngLat: PIN });
Object.assign(S.journey, { conn: o!.best, steps: JS.buildSteps(o!.best, DEST), list: false });
S.tracking.geoVersion++;
dest.at = PIN;
const steps = S.journey.steps as { type: string; via?: string }[];
/** The texts of the elements `sel` finds in the sheet. */
const shown = (sel: string) => journeyEl.querySelectorAll(sel).map((e) => e.textContent);
/** The requests that hold a word of a name. */
const leaks = () => [...new Set(asked.filter((q) => NAME_WORDS.some((w) => q.toLowerCase().includes(w))))];
/** The stops' names made up for sections 5 on (none of their words in the app's own text), and a check that no request
 *  holds a word of one, nor an aria-label or title in the page (those go to the translation). */
const STOP = 'Zqxhalt Eckweg', names = [STOP];
let checked = 0; // (the requests checked so far: a failure is said where it was asked)
const noStop = (what: string) => {
  const words = names.flatMap((n) => n.toLowerCase().split(/[\s,]+/).filter((w) => /^zqx/.test(w)));
  const has = (s: string) => words.some((w) => s.toLowerCase().includes(w));
  const got = [...new Set(asked.slice(checked).filter(has))];
  checked = asked.length;
  check(!got.length, `${what}: no stop's name in a translation request${got.length ? ` (asked: ${got.map((q) => JSON.stringify(q)).join(', ')})` : ''}`);
  const attrs = body.querySelectorAll('[aria-label],[title]').flatMap((e) => [e.getAttribute('aria-label') || '', e.getAttribute('title') || '']).filter(has);
  check(!attrs.length, `${what}: no stop's name in an aria-label or title${attrs.length ? ` (${attrs.map((a) => JSON.stringify(a)).join(', ')})` : ''}`);
};
const none = (what: string) => check(!leaks().length, `${what}: no name in a translation request${leaks().length ? ` (asked: ${leaks().map((q) => JSON.stringify(q)).join(', ')})` : ''}`);

console.log('1. German is on, and what the page shows goes to Google Translate');
{
  check(lang?.code === 'de', `the language kept is the app's (${lang?.code})`);
  check(steps[0].type === 'walk' && steps[0].via === 'to' && steps[1].via === 'from', `the journey walks to the via place and on from it (${steps.map((s) => s.type + (s.via ? ':' + s.via : '')).join(' ')})`);
}

console.log('2. the journey opened: its chain of badges, the walks\' cards and their directions');
{
  SH.openDirs.add(0); // the directions of the walk to the via, opened
  SC.renderSheet();
  await settle();
  check(shown('.chain .chain-via').some((t) => t.includes(VIA)), `the chain marks the via by its name (${shown('.chain .chain-via').join(' | ')})`);
  check(shown('.walk-sum strong').includes(`${tr('Walk to')} ${VIA}`), `the walk's card leads to the via (${shown('.walk-sum strong').join(' | ')})`);
  check(shown('.steps .step-text').includes(`${tr('Arrive at')} ${VIA}`), `its last direction arrives there (${shown('.steps .step-text').join(' | ')})`);
  check(shown('.tl-place.via .tl-name strong').join() === VIA && shown('.tl-place.to .tl-name strong').join() === DEST && shown('.tl-place.from .tl-name strong').join() === FROM,
    'the timeline has the start, the via and the destination by name');
  none('drawn');
  check(journeyEl.querySelectorAll('[aria-label]').every((e) => !NAME_WORDS.some((w) => e.getAttribute('aria-label')!.toLowerCase().includes(w))), 'no aria-label holds a name');
  check(asked.includes('Head east'), '"Head east" (not in the app\'s own German) was asked of Google');
  for (const text of ['Via', 'Walk to', 'Arrive at', 'Close journey']) check(!asked.includes(text), `"${text}" from the app's own German, not Google`);
  // a walk to a platform, no name in it: one text, as the app's own German has it (not "Fussweg nach Gleis 7")
  check(shown('.walk-sum strong').includes(tr('Walk to Platform {1}').replace('{1}', '7')), `the card to a platform: "${tr('Walk to Platform {1}').replace('{1}', '7')}"`);
  check(!asked.some((q) => q.startsWith('Walk to Platform')), `its title and label not asked of Google (${asked.filter((q) => q.startsWith('Walk to')).join(' | ')})`);
  // the journey on show planned without the via (the engine taking it for an end): no via in the timeline, nor its
  // stay; another on offer planned without it, this one through it: its via and stay shown
  const optsWas = S.journey.options, connWas = S.journey.conn;
  S.journey.conn = { ...connWas, viaLeftOut: true };
  SC.renderSheet();
  check(!shown('.tl-place.via').length && !shown('.tl-place .tl-name').join(' ').includes(VIA), `planned without the via: not in the timeline (${shown('.tl-place.via').join(' | ')})`);
  check(!shown('.chain .chain-via').length, `…nor in its chain of badges (${shown('.chain .chain-via').join(' | ')})`);
  // in the list: its row without the via's ring, the row through it with it
  const listWas0 = S.journey.list;
  S.journey.list = true;
  S.journey.options = { list: [{ ...connWas, id: 'left', viaLeftOut: true }], walk: null };
  SC.renderSheet();
  const leftRow = shown('.chain .chain-via').length;
  S.journey.options = { list: [{ ...connWas, id: 'through' }], walk: null };
  SC.renderSheet();
  check(leftRow === 0 && shown('.chain .chain-via').length > 0, `the list: no via ring on a row planned without it, on one through it (${leftRow})`);
  S.journey.list = listWas0;
  S.journey.conn = connWas;
  S.journey.options = { list: [{ ...connWas, id: 'other', viaLeftOut: true }], walk: null };
  SC.renderSheet();
  check(shown('.tl-place.via .tl-name strong').join() === VIA, `another on offer without it, this one through it: the via in the timeline (${shown('.tl-place.via').join(' | ')})`);
  S.journey.options = optsWas;
  SC.renderSheet();
  // Earlier failing once another trip is planned, or a journey of the list opened: nothing said of it (a question on
  // the via is not pushed aside); the list still on show, said
  const o = { list: [], request: { body: { to: {}, options: {} }, earlier: 'p1' } }, other = { list: [] }, listWas = S.journey.list;
  for (const meanwhile of ['another trip', 'a journey opened', '']) {
    S.journey.options = o; S.journey.list = true; toasts.length = 0; downNext = true;
    const p = SC.loadMoreJourneys('earlier');
    if (meanwhile === 'another trip') S.journey.options = other;
    if (meanwhile === 'a journey opened') S.journey.list = false;
    await p;
    const said = toasts.some((t) => t.toLowerCase() === 'earlier journeys could not be loaded.');
    check(said === !meanwhile, `Earlier failing${meanwhile ? `, ${meanwhile} meanwhile: not said` : ': said'} (${toasts.join(' | ')})`);
    (S.journey as { more?: unknown }).more = null;
  }
  // Later finding none, the timetable ending: said while the list is on show; a journey of it opened meanwhile, not
  const plannedWas = planned;
  planned = { journeys: [] };
  meta = { validTo: '2000-01-01' };
  for (const opened of [true, false]) {
    const lo = { list: [{ id: 'z', t0: clock, dep: clock / 1000, legs: [], parts: [] }], request: { body: { to: {}, options: {} }, later: 'p2' } };
    S.journey.options = lo; S.journey.list = true; toasts.length = 0;
    const p = SC.loadMoreJourneys('later');
    if (opened) S.journey.list = false;
    await p;
    const ended = toasts.some((t) => t.toLowerCase().startsWith('no later journeys'));
    check(ended === !opened, `Later, the timetable ending${opened ? ', a journey opened meanwhile: not said' : ': said'} (${toasts.join(' | ')})`);
    (S.journey as { more?: unknown }).more = null;
  }
  planned = plannedWas; meta = null;
  S.journey.options = optsWas; S.journey.list = listWas;
  SC.renderSheet();
}

console.log('3. following by GPS on the walk to the via: the live line in the header');
{
  clock = (NOW + 15) * 1000;
  body.classList.add('following');
  SC.renderHead(true);
  await settle();
  check(shown('.guide-title').some((t) => t.includes(VIA)), 'without GPS the walk leads to the via before the next boarding');
  none('timetable guidance');
  body.classList.remove('following');
  LOC.onPosition({ coords: { longitude: at(20, 0)[0], latitude: at(20, 0)[1], accuracy: 10 }, timestamp: clock });
  await settle();
  SC.renderHead(true);
  await settle();
  const live = shown('.jhead-act .jrow-act').join(' | ');
  check(S.tracking.track?.i === 0 && live.includes(VIA) && / m /.test(live), `it counts the metres to the via (${live})`);
  none('followed');
  check(!asked.includes('{1} m to') && live.includes(`${tr('{1} m to').replace('{1} ', '')} ${VIA}`), '"{1} m to" from the app\'s own German');
}

console.log('4. a walking direction stepped to: shown in the header, and said');
{
  const dirs = SC.walkDirections(steps[0]);
  check(dirs.length === 2 && dirs[1].text === 'Arrive at' && dirs[1].name === VIA, `the walk's last direction: "${dirs[1]?.text}" + the name (${dirs[1]?.name})`);
  S.sheet.focus = { step: 0, dir: 1 };
  SC.renderHead(true);
  await settle();
  check(shown('.stepnav-text strong').join().includes(VIA), `the header has it (${shown('.stepnav-text').join(' | ')})`);
  check(srSay.textContent.includes(`${tr('Arrive at')} ${VIA}`), `a screen reader is told it, the name as written (${srSay.textContent})`);
  none('said');
  check(asked.includes('{1} of {2}.'), '"{1} of {2}." was asked for');
}

console.log('5. on the walk on to a stop with no platform number: the live line names the stop, not sent to Google');
{
  // (its name made up too: the live line falls back to the stop's name where it has no platform to name)
  const ride = steps.find((s) => s.type === 'ride') as unknown as { s: { from: { quay: { stationName: string; label: string } } } };
  Object.assign(ride.s.from.quay, { stationName: STOP, label: '' });
  S.sheet.focus = null;
  clock = (NOW + 100 + STAY + 40) * 1000;
  LOC.onPosition({ coords: { longitude: at(200, 0)[0], latitude: at(200, 0)[1], accuracy: 10 }, timestamp: clock });
  await settle();
  SC.renderHead(true);
  await settle();
  const live = shown('.jhead-act .jrow-act').join(' | ');
  check(S.tracking.track?.i === 1 && live.includes(STOP) && / m /.test(live), `it counts the metres to the stop, by its name (${live})`);
  noStop('counted to');
  // (index.html .live-lead: a flex row with gaps, the words and the name one item of it beside the badge)
  const lead = journeyEl.querySelectorAll('.jhead-act .live-lead');
  check(lead.length === 1 && lead[0].childNodes.length === 2 && lead[0].childNodes[0].textContent.includes(STOP),
    `the metres and the stop one item beside the badge (${lead.map((e) => e.childNodes.length).join()} items)`);
  check(live.includes(`${tr('{1} m to').replace('{1} ', '')} ${STOP}`), '"{1} m to" from the app\'s own German, the name after it');
}

console.log('6. the onward ride from the via leaving before you can get there: the warning names its stop, not sent to Google');
{
  // (the bus 5 min earlier than planned, before the walk on gets there: missed; no GPS on the trip, the live line says so)
  const ride = steps.find((s) => s.type === 'ride') as unknown as { s: { from: { dep: number } } };
  ride.s.from.dep = DEP - 100;
  JS.applyLiveTimes(steps);
  S.tracking.track = null;
  clock = (NOW + 100 + STAY + 60) * 1000;
  SC.renderHead(true);
  await settle();
  const live = shown('.jhead-act .jrow-act').join(' | ');
  check(live.includes(`${tr('Not enough time to change at')} ${STOP}`), `the warning, by the stop's name (${live})`);
  noStop('warned');
  ride.s.from.dep = DEP;
  JS.applyLiveTimes(steps);
}

console.log('7. a journey from on board: the vehicles to pick from, the ride you are on, and where to get off');
{
  // the bus 10 found near you, to HEAD: it was at SINCE, OFF next (where the journey from on board gets off, and walks on)
  const SINCE = 'Zqxseit Platz', OFF = 'Zqxaus Halt', HEAD = 'Zqxrichtung Nord';
  names.push(SINCE, OFF, HEAD);
  const t = Math.floor(clock / 1000) + 30;
  clock = t * 1000;
  LOC.onPosition({ coords: { longitude: Q[0], latitude: Q[1], accuracy: 10 }, timestamp: clock });
  await settle();
  const qS = quay('s', Q, SINCE), qO = quay('o', R0, OFF);
  const line = { name: '10', category: 'B', mode: Mode.BUS, operator: 'BERNMOBIL' };
  const call1 = { seq: 1, quay: qS, dep: t - 60, aimedDep: t - 60, live: true }, call2 = { seq: 2, quay: qO, arr: t + 40, aimedArr: t + 40, live: true };
  const trip = create(TripSchema, { tripId: 'b10', serviceDate: '2026-11-24', line, headsign: HEAD, calls: [call1, call2], live: LiveState.PREDICTED });
  near = { trips: [{ trip, at: clock }], missing: false };
  ranking = { ranked: [{ cand: { key: 'b10' }, match: { lastSeq: 1, nextSeq: 2 }, distM: 40, track: true, turn: null, toward: true }], pace: 'ride' };
  await SC.findOnboard();
  await settle();
  const pick = shown('.ob-next').join(' | ');
  check(pick.includes(`${tr('Next:')} ${OFF}`), `the vehicle to pick says its next stop (${pick})`);
  check(shown('.ob-head').includes(HEAD), `and where it goes (${shown('.ob-head').join(' | ')})`);
  const pb = journeyEl.querySelectorAll('.ob-pick').find((b) => b.textContent.includes(HEAD));
  const pn = pb ? namesKept(pb, body, HEAD) : { ok: false, said: '' };
  check(pn.ok && !!pb && namesKept(pb, body, OFF).ok, `a screen reader hears where it goes and its next stop, as written (${pn.said})`);
  noStop('picked from');
  planned = create(PlanResponseSchema, { journeys: [{ id: 'j2', dep: t - 60, arr: t + 60, durationS: 120, transfers: 0, walkS: 20, walkM: 20, legs: [
    create(LegSchema, { kind: { case: 'ride', value: create(RideLegSchema, { tripId: 'b10', serviceDate: '2026-11-24', line, headsign: HEAD,
      from: call1, intermediate: [], to: call2, geometry: '', live: LiveState.PREDICTED }) } }),
    walkLeg(WalkKind.EGRESS, [R0, PIN], { name: OFF, pos: coord(R0), quay: qO }, { name: DEST, pos: coord(PIN) }, t + 40, 20),
  ] }] } as MessageInitShape<typeof PlanResponseSchema>);
  const picks = SC.onboardState().picks || [];
  check(picks.length === 1, `one vehicle to pick (${SC.onboardState().kind})`);
  // another trip planned while the pick is asked, to the same destination, the plan still without journeys (its key
  // the same): the late answer does not replace it, and the card asks afresh (not "Planning…" for good)
  const optsWas = S.journey.options;
  const late = SC.pickOnboard(picks[0]);
  S.journey.req++;
  await late;
  check(SC.onboardState().kind === 'idle' && S.journey.options === optsWas, `a newer plan meanwhile: the pick's late answer not shown, the card asks afresh (${SC.onboardState().kind})`);
  // (the journey from on board goes through the via, all of its stay, as every journey planned asks for it)
  plansAsked.length = 0;
  await SC.pickOnboard(picks[0]);
  check(plansAsked.at(-1)?.via?.[0]?.stayS === STAY, `the journey from on board goes through the via, all of its stay (${JSON.stringify(plansAsked.at(-1)?.via?.map((v) => v.stayS))})`);
  // the via changed (another stay) once chosen: that choice was for the via as it was, the card asks afresh
  const viaWas = S.journey.via;
  check(SC.onboardState().kind === 'chosen', `chosen (${SC.onboardState().kind})`);
  S.journey.via = { ...via, stayS: STAY + 300 };
  check(SC.onboardState().kind === 'idle', `the via's stay changed: the choice not kept, asked afresh (${SC.onboardState().kind})`);
  S.journey.via = viaWas;
  await SC.pickOnboard(picks[0]);
  await settle();
  SC.renderSheet();
  await settle();
  const since = shown('.tl-cue').join(' | ');
  check(since.includes(`${tr('since')} ${SINCE}`), `the ride you are on, since its last stop (${since})`);
  noStop('on board');
  // its arrival just past, GPS gone quiet: the header says where to get off
  clock = (t + 95) * 1000;
  S.tracking.track = null;
  SC.renderHead(true);
  await settle();
  const head = shown('.jhead-act .jrow-act').join(' | ');
  check(head.includes(`${tr('On board · get off at')} ${OFF}`), `the header: where to get off (${head})`);
  noStop('told where to get off');
}

console.log('8. a shared journey while it is planned: the sender\'s description and the destination\'s address, as written');
{
  const A = 'Zqxvon Halt', B = 'Zqxnach Halt', SUB = 'Zqxgasse 12, 3000 Bern';
  names.push(A, B, SUB);
  Object.assign(S.journey, { conn: null, steps: [], options: null, list: false,
    shared: { mode: 'dep', at: Math.floor(clock / 1000) + 600, to: { title: DEST, subtitle: SUB }, description: `12:00 – 12:30 · B 10\n12:05 ${A} → 12:20 ${B} · B 10` } });
  SC.renderSheet();
  await settle();
  const sum = shown('.shared-summary').join(' | ');
  check(sum.includes(A) && sum.includes(B) && sum.includes(SUB), `its description and the address shown (${sum})`);
  noStop('shared');
}

console.log('9. a change on a shared stretch (a ladder), the other ways under a ride, its Follow button, staying on board into another line');
{
  lw = await load('leeway.ts?real'); // (the real one: another URL than the one stubbed)
  // the bus 10 (to HA) through S1–S4; the bus 20 (to HB) behind it on that stretch, boarded at S4 as planned (at S2 and at
  // GLEIS, by S3, it would do too; at S1 it leaves first), and going on at TURN as the bus 21 (to HB2) to END. Other ways
  // to do the bus 10: the bus 11 from WB to WA, or staying on the ride before to WS
  const [HA, HB, HB2, H11, S0, S1, S2, S3, S4, GLEIS, TURN, END, WB, WA, WS] = ['Zqxende Ost', 'Zqxweit Dorf', 'Zqxfern Tal', 'Zqxquer Weg', 'Zqxanfang',
    'Zqxnull Platz', 'Zqxeins Platz', 'Zqxzwei Platz', 'Zqxdrei Platz', 'Zqxzwei Gleis', 'Zqxwende Platz', 'Zqxletzt Halt', 'Zqxneben Platz', 'Zqxziel Platz', 'Zqxbleib Platz'];
  names.push(HA, HB, HB2, H11, S0, S1, S2, S3, S4, GLEIS, TURN, END, WB, WA, WS);
  const t = Math.floor(clock / 1000) + 600;
  const call = (seq: number, name: string, s: number) => ({ seq, quay: quay(name, Q, name), arr: t + s, aimedArr: t + s, dep: t + s, aimedDep: t + s, live: true });
  const bus = (name: string) => ({ name, category: 'B', mode: Mode.BUS, operator: 'BERNMOBIL' });
  const a = [call(1, S0, 0), call(2, S1, 120), call(3, S2, 240), call(4, S3, 360), call(5, S4, 480)];
  const b = [call(11, S1, 100), call(12, S2, 300), call(13, GLEIS, 460), call(14, S4, 600), call(15, TURN, 700)];
  const ride = (tripId: string, line: string, headsign: string, calls: ReturnType<typeof call>[], more: object = {}) => create(LegSchema, { kind: { case: 'ride',
    value: create(RideLegSchema, { tripId, serviceDate: '2026-11-24', line: bus(line), headsign, from: calls[0], intermediate: calls.slice(1, -1), to: calls[calls.length - 1],
      geometry: '', live: LiveState.PREDICTED, ...more }) } });
  planned = create(PlanResponseSchema, { journeys: [{ id: 'j3', dep: t, arr: t + 800, durationS: 800, transfers: 1, walkS: 0, walkM: 0, legs: [
    ride('a10', '10', HA, a, {
      changeStops: [{ alight: a[1], board: b[0], walkS: 0, spareS: -60 }, { alight: a[2], board: b[1], walkS: 0, spareS: 60 },
        { alight: a[3], board: b[2], walkS: 60, spareS: 40 }, { alight: a[4], board: b[3], walkS: 0, spareS: 120, planned: true }],
      otherWays: [{ way: { case: 'ride', value: { line: bus('11'), headsign: H11, tripId: 'a11', serviceDate: '2026-11-24', board: call(1, WB, 30), alight: call(3, WA, 400) } },
        walkS: 120, dep: t + 30, arr: t + 400 },
      { way: { case: 'stay', value: { line: bus('9'), headsign: HA, tripId: 'a9', serviceDate: '2026-11-24', alight: call(9, WS, 300) } }, walkS: 300, dep: t + 300, arr: t + 500 }] }),
    ride('b20', '20', HB, b.slice(3)),
    ride('b21', '21', HB2, [call(1, TURN, 700), call(2, END, 800)], { stayOnBoard: true }),
  ] }] } as MessageInitShape<typeof PlanResponseSchema>);
  Object.assign(S.journey, { shared: null, via: null, dest: { title: DEST, lngLat: PIN } });
  const o = await J.plans(O, { lngLat: PIN });
  const st = JS.buildSteps(o!.best, DEST);
  Object.assign(S.journey, { conn: o!.best, steps: st, list: false });
  S.tracking.track = null;
  const r = st.findIndex((s) => s.type === 'ride'), c = st.findIndex((s) => s.type === 'change');
  check(st.map((s) => s.type).join() === 'ride,change,ride,arrive', `two rides and a change (${st.map((s) => s.type).join()})`);
  SH.openWays.add(`w${r}`); // (the other ways opened)
  SC.renderSheet();
  await settle();
  // the ladder folded (it works at three): the planned stop, and the others in one row
  check(shown('.lad-head').some((x) => x.includes(HB)), `the change says where the bus 20 goes (${shown('.lad-head').join(' | ')})`);
  const lb = journeyEl.querySelectorAll('.walk-sum').find((b) => !!b.querySelector('.lad-head'));
  const ln = lb ? namesKept(lb, body, HB) : { ok: false, said: '' };
  check(ln.ok && !lb!.hasAttribute('aria-label'), `a screen reader hears where it goes, as written (${ln.said})`);
  check(shown('.lad-name').join() === S4, `the planned stop (${shown('.lad-name').join(' | ')})`);
  check(shown('.lad-row.fold').some((x) => x.includes(`${S2}, ${S3}`)), `"Also at" the others (${shown('.lad-row.fold').join(' | ')})`);
  check(shown('.lad-row.tail').some((x) => x.includes(HA)), `where the bus 10 goes on to (${shown('.lad-row.tail').join(' | ')})`);
  noStop('ladder, folded');
  // the other ways under the bus 10
  check(shown('.way-meta').some((x) => x.includes(`${WB} → ${WA}`)), `the bus 11, from where to where (${shown('.way-meta').join(' | ')})`);
  check(shown('.way-head').some((x) => x.includes(WS)), `staying on to where (${shown('.way-head').join(' | ')})`);
  noStop('other ways');
  // the Follow button: said from what is drawn ("Follow" [Bus 10] "to" HA "on the map"), the name as written
  const spoken = (n: FNode): string => (n instanceof FEl ? (n.getAttribute('aria-hidden') === 'true' ? '' : n.getAttribute('aria-label') ?? n.childNodes.map(spoken).join('')) : n.textContent);
  const fb = journeyEl.querySelector('.ride-line.follow'), said = fb ? spoken(fb) : '';
  check(!!fb && !fb.hasAttribute('aria-label') && said.indexOf('Bus 10') > 0 && said.indexOf(HA) > said.indexOf('Bus 10') + 7 && !said.trim().endsWith(HA),
    `the Follow button says the line and where it goes, in no aria-label (${said})`);
  check(!!fb && namesKept(fb, body, HA).ok, `a screen reader hears where it goes, as written (${fb && namesKept(fb, body, HA).said})`);
  noStop('follow');
  // staying on board as the bus 21
  check(shown('.tl-row.turn .stay-at').some((x) => x.includes(TURN)), `"Stay on board at" the stop (${shown('.tl-row.turn .stay-at').join(' | ')})`);
  // (drawn with the ladder above, so its noStop() could miss it: the stop's own node, and every request so far)
  const turnWords = TURN.toLowerCase().split(' ');
  check(journeyEl.querySelectorAll('.tl-row.turn .stay-at [translate="no"]').some((e) => e.textContent === TURN)
    && !asked.some((q) => turnWords.some((w) => q.toLowerCase().includes(w))), 'the stop stayed on board at: as written, never asked of Google');
  noStop('stayed on board');
  // the ladder opened: every shared stop
  SH.openWays.add(`c${c}`);
  SC.renderSheet();
  await settle();
  check([S2, S3, S4].every((x) => shown('.lad-name').includes(x)), `the stops where it works (${shown('.lad-name').join(' | ')})`);
  check(shown('.lad-only').includes(S1), `the one where it does not (${shown('.lad-only').join(' | ')})`);
  check(shown('.lad-meta').some((x) => x.includes(GLEIS)), `boarding at another stop: "from" it (${shown('.lad-meta').join(' | ')})`);
  noStop('ladder, opened');
}

console.log(`${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
