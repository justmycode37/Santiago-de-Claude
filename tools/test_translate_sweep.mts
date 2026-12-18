// Test that a stop's or place's name never goes to Google Translate (src/translate.ts) from the parts of the page
// outside the journey sheet (tools/test_translate_names.mts has the sheet): the vehicle followed and a line's vehicles
// to pick (vehicle-follow.ts), the search card's trip button (trip-ends.ts), and a stop card's home-screen widget
// button (board-widget.ts). German is picked as the app keeps it, translate.ts runs as it is against a small stand-in
// for the page, and the modules tested run as they are; every module they import (but the page's state, the API's
// types and dom.ts) is stubbed: each name it is imported by is a no-op that answers anything asked of it, unless the
// test gives it a value. What is checked: no request, and no aria-label or title, holds a word of a name; the name is
// still shown, and said: a screen reader's name for the button or row still says it, from text marked
// translate="no" (tools/a11y-name.mts). And a toast that says what was typed or read (search-pins.ts, stopvision.ts:
// toast.ts) shows and says it as it is. Offline; exit code 1 on any failure.
//
//   node --experimental-test-module-mocks tools/test_translate_sweep.mts
import fs from 'node:fs';
import { mock } from 'node:test';
import { PositionState } from '../src/kante-api.ts';
import { useBackend } from '../src/store.ts';
import { LANGUAGE } from '../src/storage-names.ts';
import { namesKept } from './a11y-name.mts';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

// ---- the page: elements, text, attributes, and the changes a MutationObserver is told of (as test_translate_names) ----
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
  dataset: Record<string, string> = {};
  style = { setProperty: () => {}, removeProperty: () => {} } as Record<string, unknown>;
  hidden = false;
  content: { firstChild: FNode | null } = { firstChild: null };
  constructor(tag: string) { super(); this.tagName = tag.toLowerCase(); }
  getAttribute(name: string) { return this.attrs.get(name) ?? null; }
  hasAttribute(name: string) { return this.attrs.has(name); }
  setAttribute(name: string, value: string) { this.attrs.set(name, String(value)); changed(this, { type: 'attributes', target: this, attributeName: name }); }
  removeAttribute(name: string) { this.attrs.delete(name); }
  get className() { return this.getAttribute('class') || ''; }
  set className(v: string) { this.setAttribute('class', v); }
  get id() { return this.getAttribute('id') || ''; }
  set id(v: string) { this.setAttribute('id', v); }
  get title() { return this.getAttribute('title') || ''; }
  set title(v: string) { this.setAttribute('title', v); }
  get translate() { return this.getAttribute('translate') !== 'no'; }
  set translate(v: boolean) { this.setAttribute('translate', v ? 'yes' : 'no'); }
  get classList() {
    const names = () => this.className.split(/\s+/).filter(Boolean), put = (list: string[]) => { this.className = list.join(' '); };
    const has = (c: string) => names().includes(c);
    const add = (c: string) => { if (!has(c)) put([...names(), c]); }, remove = (c: string) => { if (has(c)) put(names().filter((x) => x !== c)); };
    return { contains: has, add, remove, toggle: (c: string, on = !has(c)) => { if (on) add(c); else remove(c); return on; } };
  }
  append(...kids: (FNode | string)[]) {
    const nodes = kids.map((k) => (typeof k === 'string' ? new FText(k) : k));
    for (const n of nodes) {
      if (n.parentNode) n.parentNode.childNodes.splice(n.parentNode.childNodes.indexOf(n), 1);
      n.parentNode = this;
      this.childNodes.push(n);
    }
    if (nodes.length) changed(this, { type: 'childList', addedNodes: nodes });
  }
  appendChild(kid: FNode) { this.append(kid); return kid; }
  replaceChildren(...kids: (FNode | string)[]) {
    for (const n of this.childNodes) n.parentNode = null;
    this.childNodes = [];
    this.append(...kids);
  }
  get children() { return this.childNodes.filter((n): n is FEl => n instanceof FEl); }
  get textContent() { return this.childNodes.map((n) => n.textContent).join(''); }
  set textContent(v: string) { this.replaceChildren(...(v ? [String(v)] : [])); }
  // (an <svg>: board-widget.ts's icon, sheet.ts kIcon(); never read into by the page's translation)
  set innerHTML(html: string) {
    const m = /^<([a-z]+)(?: class="([^"]*)")?/.exec(html);
    const e = new FEl(m ? m[1] : 'svg');
    if (m && m[2]) e.className = m[2];
    if (this.tagName === 'template') this.content = { firstChild: e };
    else this.replaceChildren(e);
  }
  contains(n: FNode | null) { for (let p = n; p; p = p.parentNode) if (p === this) return true; return false; }
  matches(sel: string) { return parsed(sel).some((parts) => fits(this, parts)); }
  closest(sel: string) { for (let p: FEl | null = this; p; p = p.parentNode) if (p.matches(sel)) return p; return null; }
  below(skip?: (n: FNode) => boolean): FNode[] {
    return this.childNodes.flatMap((n) => (skip && skip(n) ? [] : [n, ...(n instanceof FEl ? n.below(skip) : [])]));
  }
  querySelectorAll(sel: string) { return this.below().filter((n): n is FEl => n instanceof FEl && n.matches(sel)); }
  querySelector(sel: string) { return this.querySelectorAll(sel)[0] || null; }
  addEventListener() {}
  focus() {}
}
const html = new FEl('html'), body = new FEl('body');
html.append(body);
const byId = new Map<string, FEl>();
const el = (tag: string, id: string) => { const e = new FEl(tag); e.id = id; byId.set(id, e); return e; };
// (index.html's: the search card's trip button with its words for a screen reader, the toast, and the live region,
// which is marked translate="no")
const tripBtn = el('button', 'tripBtn'), srSay = el('p', 'srSay'), toastEl = el('div', 'toast');
const tripSaid = new FEl('span');
tripSaid.className = 'sr-only';
tripSaid.append('Choose where the trip starts');
tripBtn.append(tripSaid);
srSay.translate = false;
body.append(tripBtn, srSay, toastEl);
const NodeFilter = { SHOW_ELEMENT: 1, SHOW_TEXT: 4, FILTER_ACCEPT: 1, FILTER_REJECT: 2 };
const page = {
  body, documentElement: html, activeElement: body, currentScript: null, hidden: false,
  createElement: (tag: string) => new FEl(tag),
  getElementById: (id: string) => byId.get(id) || el('div', id),
  querySelector: (sel: string) => body.querySelector(sel),
  createTreeWalker: (root: FEl, _show: number, filter?: { acceptNode(n: FNode): number }) => {
    const list = root.below(filter && ((n) => filter.acceptNode(n) === NodeFilter.FILTER_REJECT));
    let i = 0;
    return { currentNode: root as FNode, nextNode() { return (this.currentNode = list[i++] || null!) || null; } };
  },
  addEventListener: () => {},
};

// ---- Google Translate, and the app's own German: every request kept ----
const asked: string[] = [];
const DE: Record<string, string> = JSON.parse(fs.readFileSync(new URL('../src/i18n/de.json', import.meta.url), 'utf8'));
const fetched = async (url: unknown, init?: { body?: URLSearchParams }) => {
  if (String(url).endsWith('/i18n/de.json')) return { ok: true, status: 200, json: async () => DE };
  if (!String(url).startsWith('https://translate.googleapis.com/')) return { ok: false, status: 404, json: async () => ({}) };
  const q = new URLSearchParams(init!.body).getAll('q');
  asked.push(...q);
  return { ok: true, status: 200, json: async () => q.map((t) => `de: ${t}`) };
};
const stored = new Map<string, string>();
useBackend({ getItem: (k) => stored.get(k) ?? null, setItem: (k, v) => void stored.set(k, v), removeItem: (k) => void stored.delete(k) });
stored.set(LANGUAGE, 'de');
/** The frames asked for (vehicle-follow.ts runs its camera and its card in one), run by the test. */
let frames: (() => void)[] = [];
let perf = 0;
Object.defineProperty(globalThis, 'performance', { value: { now: () => perf }, configurable: true });
Object.assign(globalThis, { document: page, window: globalThis, location: { href: 'https://app.test/' }, Node: { TEXT_NODE: 3, ELEMENT_NODE: 1 }, NodeFilter,
  MutationObserver: Observer, HTMLElement: FEl, Element: FEl, fetch: fetched, addEventListener: () => {}, innerWidth: 400, innerHeight: 800,
  requestAnimationFrame: (f: () => void) => frames.push(f), cancelAnimationFrame: () => {} });

// ---- what the modules tested import, stubbed ----
// A no-op that answers anything: called, read, made or written into, it gives itself back ('' as text).
const any: unknown = new Proxy(function () {}, {
  get: (_t, k) => (k === Symbol.toPrimitive ? () => '' : k === 'then' ? undefined : any),
  apply: () => any, construct: () => any as object, set: () => true,
});
const SRC = new URL('../src/', import.meta.url), APP = new URL('app/', SRC);
const TESTED = ['app/board-widget.ts', 'app/vehicle-follow.ts', 'app/trip-ends.ts'];
// run as they are: the modules tested, the sheet's helpers (h(), kBtn(), nameSpan()), the page's state, and what has no page
const REAL = new Set([...TESTED, 'app/sheet.ts', 'app/state.ts', 'dom.ts', 'kante-api.ts', 'store.ts', 'storage-names.ts', 'translate.ts', 'toast.ts', 'announce.ts']
  .map((f) => new URL(f, SRC).href));
const VEHICLE = 'Zqxbus Nord', NEXT = 'Zqxhalt Eck', FIRST = 'Zqxstart Ost', BOARD = 'Zqxeinstieg West', PLACE = 'Zqxort Gasse 4', STOP = 'Zqxwidget Platz';
let trip: object | null = null;
/** The values the test gives (by module, as src/app/ names it); any other name imported is `any`. */
const given: Record<string, Record<string, unknown>> = {
  '../engine.ts': { KANTE: { base: 'https://engine.test', trip: async () => trip, failure: () => null, has: () => false } },
  '../live.ts': { KANTE_LIVE: { journeyLike: (l: { name?: string } | null, to?: string) => ({ name: l?.name || '', category: 'B', to }), liveText: () => ({ text: '' }),
    liveDep: (c: { dep?: number }) => c.dep ?? null, liveInfoOf: () => null } },
  '../vehicle-pick.ts': { legNow: () => 0, lineKey: (l: { name?: string }) => l?.name || '', nearestVehicle: () => null, tripPoint: () => null },
  '../now.ts': { nowMs: () => Date.now(), engineNow: () => Date.now() / 1000 },
  '../geo.ts': { distKm: () => 0.3 },
  '../util.ts': { fmtDist: (m: number) => `${Math.round(m)} m` },
  'journey-steps.ts': { lineLabel: (j: { name?: string }) => j.name || '', modeOf: () => 'bus', lineVars: (e: unknown) => e, stopName: (c: { quay?: { stationName: string } }) => c.quay?.stationName || '',
    fmtTime: () => '12:30', liveMs: (c: { dep?: number }) => (c.dep ?? 0) * 1000, planMs: (c: { dep?: number }) => (c.dep ?? 0) * 1000, icon: () => '' },
  'map.ts': { map: { on: () => {}, fitBounds: () => {}, easeTo: () => {}, getBounds: () => ({ contains: () => false }), getCenter: () => ({ toArray: () => [7.44, 46.95] }) }, dropPadding: () => {} },
  'live-vehicles.ts': { vehAnswered: () => false, vehFocusNow: () => null, vehShown: () => [] },
  'location.ts': { gpsOn: () => false, userLngLat: null },
  'tracking.ts': { vehMarkerShows: () => false },
};
const [major, minor] = process.versions.node.split('.').map(Number);
const hasExports = major > 25 || (major === 25 && minor >= 9) || (major === 24 && minor >= 15);
const fake = (href: string, exports: Record<string, unknown>) => mock.module(href, (hasExports ? { exports } : { namedExports: exports }) as Parameters<typeof mock.module>[1]);
// The names each real module imports from the others, by module
const wanted = new Map<string, Set<string>>();
for (const href of REAL) {
  if (!TESTED.some((f) => href.endsWith(f)) && !href.endsWith('app/sheet.ts')) continue; // (the others import only types, or real modules)
  const src = fs.readFileSync(new URL(href), 'utf8');
  for (const m of src.matchAll(/^import\s+(type\s+)?\{([^}]*)\}\s+from\s+'(\.[^']+)'/gm)) {
    if (m[1]) continue;
    const to = new URL(m[3], href).href;
    if (REAL.has(to)) continue;
    const names = m[2].split(',').map((n) => n.trim()).filter((n) => n && !n.startsWith('type ')).map((n) => n.split(/\s+as\s+/)[0]);
    wanted.set(to, new Set([...(wanted.get(to) || []), ...names]));
  }
}
for (const [href, names] of wanted) {
  const own = Object.entries(given).find(([f]) => new URL(f, APP).href === href)?.[1] || {};
  fake(href, Object.fromEntries([...names].map((n) => [n, n in own ? own[n] : any])));
}
class LngLatBounds { extend() { return this; } }
class Marker { setLngLat() { return this; } addTo() { return this; } remove() { return this; } getElement() { return new FEl('div'); } }
mock.module('maplibre-gl', (hasExports ? { exports: { LngLatBounds, Marker } } : { namedExports: { LngLatBounds, Marker } }) as Parameters<typeof mock.module>[1]);

// ---- the modules tested ----
const load = (file: string) => import(new URL(file, SRC).href);
const BW: { widgetButton(uic: string, st: { name: string; mode: string }): FEl | null } = await load('app/board-widget.ts');
const VF: { showLine(g: object, box: object): void; closeLine(): void; followDeparture(d: object): void; stopFollowing(): void } = await load('app/vehicle-follow.ts');
const TE: { tripLabel(): void } = await load('app/trip-ends.ts');
const ST: { placeView: { directions: { to: string; go: () => void } | null } } = await load('app/state.ts');
await load('translate.ts');
const settle = () => new Promise((r) => setTimeout(r, 250));

/** No request holds a word of these names, and no aria-label or title on the page. */
const noName = (what: string, names: string[]) => {
  const words = names.flatMap((n) => n.toLowerCase().split(/\s+/).filter((w) => /^zqx/.test(w)));
  const has = (s: string) => words.some((w) => s.toLowerCase().includes(w));
  const got = [...new Set(asked.filter(has))];
  check(!got.length, `${what}: no name in a translation request${got.length ? ` (asked: ${got.map((q) => JSON.stringify(q)).join(', ')})` : ''}`);
  const labels = body.below().filter((n): n is FEl => n instanceof FEl).flatMap((e) => ['aria-label', 'title'].map((a) => e.getAttribute(a) || '')).filter(has);
  check(!labels.length, `${what}: no name in an aria-label or a title${labels.length ? ` (${labels.join(' | ')})` : ''}`);
};
const cardText = () => body.querySelector('.follow-card')?.textContent || '';

console.log('1. a stop card\'s button that puts its departures on the home screen');
{
  (globalThis as Record<string, unknown>).Capacitor = { Plugins: { AppBridge: { pinBoard: async () => ({ pinned: true }) } } };
  const b = BW.widgetButton('8507000', { name: STOP, mode: 'bus' });
  check(!!b, 'the button is made (the Android app)');
  if (b) body.append(b);
  await settle();
  const n = b ? namesKept(b, body, STOP) : { ok: false, said: '' };
  check(n.ok, `a screen reader hears the stop's name, as written (${n.said})`);
  noName('the widget button', [STOP]);
}

console.log('2. a line found in the search: its vehicles to pick, each by where it goes and its next stop');
{
  const v = { tripId: 't1', serviceDate: '2026-12-17', headsign: VEHICLE, nextStop: NEXT, line: { name: '10' }, from: { latE7: 469500000, lonE7: 74400000 } };
  VF.showLine({ key: '10', line: { name: '10' }, headsigns: [VEHICLE], vehicles: [v] }, {});
  await settle();
  const row = body.querySelector('.fc-row');
  check(!!row && row.textContent.includes(VEHICLE) && row.textContent.includes(NEXT), `the row shows where it goes and its next stop (${row?.textContent})`);
  const said = row?.querySelector('.sr-only');
  check(!!row && !row.hasAttribute('aria-label') && !!said && row.childNodes[0] === said, `the row is named by its words, "Follow …" first for a screen reader (${said?.textContent})`);
  const n = row ? namesKept(row, body, VEHICLE) : { ok: false, said: '' };
  check(n.ok, `a screen reader hears where it goes, as written (${n.said})`);
  check(!!row && namesKept(row, body, NEXT).ok, 'and its next stop');
  noName('the line\'s vehicles', [VEHICLE, NEXT]);
  VF.closeLine();
}

console.log('3. a departure followed before its trip has started: where it starts, and where you get on');
{
  const t = Math.floor(Date.now() / 1000);
  trip = { cancelled: false, position: { state: PositionState.BEFORE_START },
    calls: [{ seq: 1, dep: t + 600, quay: { stationName: FIRST } }, { seq: 4, dep: t + 900, quay: { stationName: BOARD } }] };
  VF.followDeparture({ tripId: 't2', serviceDate: '2026-12-17', seq: 4, line: { name: '10' }, headsign: VEHICLE });
  const frame = async () => { perf += 2000; const f = frames; frames = []; f.forEach((x) => x()); await settle(); };
  await frame(); // (no answer yet: it is asked for)
  await frame(); // (the answer: not on its way yet)
  const text = cardText();
  check(text.includes(FIRST) && text.includes(BOARD), `the card says where it starts and where you get on (${text})`);
  check(text.includes(VEHICLE), 'and where it goes');
  // (in German's own words: "Start in" the place, "um" the time, each its own phrase)
  const said = `${DE['Not on its way yet: starts from']} ${FIRST} ${DE['at {1}']?.replace('{1}', '12:30')}`;
  check(text.includes(said), `where it starts, then when, each in its own German words: "${said}"`);
  const missing = ['de', 'fr', 'it'].flatMap((l) => {
    const d = JSON.parse(fs.readFileSync(new URL(`../src/i18n/${l}.json`, import.meta.url), 'utf8')) as Record<string, string>;
    return ['Not on its way yet: starts from', 'Not on its way yet: starts from its first stop', 'at {1}'].filter((k) => !d[k]).map((k) => `${l}: ${k}`);
  });
  check(!missing.length, `…and in French and Italian (${missing.join(', ') || 'all there'})`);
  noName('the vehicle followed', [VEHICLE, FIRST, BOARD]);
  VF.stopFollowing();
}

console.log('4. a place on show: the search card\'s trip button');
{
  ST.placeView.directions = { to: PLACE, go: () => {} };
  TE.tripLabel();
  await settle();
  const n = namesKept(tripBtn, body, PLACE);
  check(n.ok && n.said.endsWith(` ${PLACE}`), `a screen reader hears the place's name, as written (${n.said})`);
  check(!tripBtn.hasAttribute('aria-label'), 'in no aria-label');
  noName('the trip button', [PLACE]);
  ST.placeView.directions = null;
  TE.tripLabel();
  check(namesKept(tripBtn, body, 'Choose where the trip starts').said.includes('Choose where the trip starts'), 'with no place on show: "Choose where the trip starts"');
}

console.log('5. a toast that says what was typed (Search this area) or what a sign read (stopvision.ts)');
{
  const TYPED = '“Zqxsuche Feld”';
  const TO: { showToast(t: readonly (string | { asIs: string })[], ms?: number, a?: { label: string; run(): void }[]): number } = await load('toast.ts');
  TO.showToast(['Nothing found in this part of the map for', { asIs: TYPED }]);
  await settle();
  const kept = toastEl.querySelectorAll('[translate="no"]');
  check(toastEl.textContent.includes(TYPED) && kept.some((k) => k.textContent === TYPED), `it shows what was typed, as written (${toastEl.textContent})`);
  await new Promise((r) => setTimeout(r, 300));
  check(srSay.textContent.includes(TYPED), `and says it (${srSay.textContent})`);
  noName('the toast', [TYPED]);
  // the two that say it: what was typed, and what was read, put in as it is
  const src = (f: string) => fs.readFileSync(new URL(f, SRC), 'utf8');
  check(/showToast\(\['Nothing found in this part of the map for', \{ asIs: `“\$\{text\}”` \}\]\)/.test(src('app/search-pins.ts')), 'Search this area: what was typed, in the toast');
  check(/app!\.toast\(\['No stop nearby has the name read on that sign:', \{ asIs: /.test(src('stopvision.ts')), 'stopvision.ts: what was read, in the toast');
  // whether you have been to the via (tracking.ts askViaDone()): its name as it is, shown and said, Yes and No to press
  const VIA = 'Zqx Platz?';
  TO.showToast(['Have you been to', { asIs: VIA }], 4000, [{ label: 'Yes', run: () => {} }, { label: 'No', run: () => {} }]);
  await settle();
  const buttons = toastEl.querySelectorAll('button').map((b) => b.textContent);
  check(toastEl.querySelectorAll('[translate="no"]').some((k) => k.textContent === VIA) && buttons.length === 2 && buttons.join() !== 'Yes,No', `the via asked about, as written, with Yes and No in the language picked (${toastEl.textContent})`);
  await new Promise((r) => setTimeout(r, 300));
  // (each button as it is on screen, then where they are: the app's own words, translated, none in English)
  check(srSay.textContent === `Waren Sie schon bei ${VIA} Ja Nein Schaltflächen in der Meldung unten.`, `and says it, and its buttons (${srSay.textContent})`);
  noName('the via asked about', [VIA]);
  check(/showToast\(\['Have you been to', \{ asIs: `\$\{via\.title\}\?` \}\]/.test(src('app/tracking.ts')), 'tracking.ts: the via\'s name, in the toast as it is');
}

console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
