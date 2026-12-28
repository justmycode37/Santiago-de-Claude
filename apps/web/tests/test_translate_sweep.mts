// Test that stop/place names never go to Google Translate (apps/web/src/translate.ts) from parts of the page outside
// the journey sheet: platforms.ts (widgetButton), vehicle-follow.ts, trip-ends.ts, and toast.ts.
// Also exports setupTranslateDom() for test_translate_names.mts and test_addon_names.mts.
//   node --experimental-test-module-mocks apps/web/tests/test_translate_sweep.mts
import fs from 'node:fs';
import path from 'node:path';
import { mock } from 'node:test';
import { fileURLToPath } from 'node:url';
import { PositionState } from '../src/kante-api.ts';
import { useBackend } from '../src/store.ts';
import { LANGUAGE } from '../src/storage-names.ts';
import {
  APP_URL,
  SRC_URL,
  check,
  fakeModule,
  fakePkg,
  finish,
  flat,
  group,
  loadMod,
  memStorage,
  namesKept,
  nothing,
} from './test-util.mts';

type MutRec =
  | { type: 'childList'; addedNodes: FNode[] }
  | { type: 'characterData'; target: FNode }
  | { type: 'attributes'; target: FEl; attributeName: string };
type Handler = (e: object) => void;
export type FNode = FEl | FText;
const obs: Observer[] = [];
class Observer {
  recs: MutRec[] = [];
  root: FEl | null = null;
  filter: string[] = [];
  queued = false;
  cb: (l: MutRec[]) => void;
  constructor(cb: (l: MutRec[]) => void) {
    this.cb = cb;
  }
  observe(root: FEl, opts: { attributeFilter?: string[] }) {
    [this.root, this.filter] = [root, opts.attributeFilter || []];
    obs.push(this);
  }
  takeRecords() {
    return this.recs.splice(0);
  }
}
function changed(at: FNode, r: MutRec) {
  for (const o of obs) {
    if (!o.root?.contains(at) || (r.type === 'attributes' && !o.filter.includes(r.attributeName))) continue;
    o.recs.push(r);
    if (o.queued) continue;
    o.queued = true;
    queueMicrotask(() => {
      o.queued = false;
      const list = o.takeRecords();
      if (list.length) o.cb(list);
    });
  }
}
const detach = (n: FNode) => {
  if (n.parentNode) n.parentNode.childNodes.splice(n.parentNode.childNodes.indexOf(n), 1);
  n.parentNode = null;
};
let docBody: FEl | null = null;
export class FText {
  nodeType = 3;
  parentNode: FEl | null = null;
  text: string;
  constructor(text: string) {
    this.text = text;
  }
  get parentElement() {
    return this.parentNode;
  }
  get isConnected() {
    return !!docBody?.contains(this);
  }
  get data() {
    return this.text;
  }
  set data(v: string) {
    this.text = v;
    changed(this, { type: 'characterData', target: this });
  }
  get textContent() {
    return this.text;
  }
  remove() {
    detach(this);
  }
}
const isA = (el: FEl, p: string) => {
  const tag = /^[a-z][a-z0-9]*/i.exec(p);
  if (tag && tag[0].toLowerCase() !== el.tagName) return false;
  return [...p.matchAll(/\.([\w-]+)|#([\w-]+)|\[([\w-]+)(?:="([^"]*)")?\]/g)].every((m) =>
    m[1]
      ? el.classList.contains(m[1])
      : m[2]
        ? el.id === m[2]
        : m[4] === undefined
          ? el.hasAttribute(m[3])
          : el.getAttribute(m[3]) === m[4],
  );
};
const fits = (el: FEl, p: string[], i = p.length - 1): boolean => {
  if (!isA(el, p[i])) return false;
  if (!i) return true;
  if (p[i - 1] === '>') return !!el.parentNode && fits(el.parentNode, p, i - 2);
  for (let q = el.parentNode; q; q = q.parentNode) if (fits(q, p, i - 1)) return true;
  return false;
};
export class FEl {
  nodeType = 1;
  parentNode: FEl | null = null;
  tagName: string;
  childNodes: FNode[] = [];
  attrs = new Map<string, string>();
  listeners = new Map<string, Handler[]>();
  dataset: Record<string, string> = {};
  style = { setProperty: nothing, removeProperty: nothing } as Record<string, unknown>;
  hidden = false;
  content: { firstChild: FNode | null } = { firstChild: null };
  constructor(tag: string) {
    this.tagName = tag.toLowerCase();
  }
  get parentElement() {
    return this.parentNode;
  }
  get isConnected() {
    return !!docBody?.contains(this);
  }
  getAttribute(name: string) {
    return this.attrs.get(name) ?? null;
  }
  hasAttribute(name: string) {
    return this.attrs.has(name);
  }
  setAttribute(name: string, value: string) {
    this.attrs.set(name, String(value));
    changed(this, { type: 'attributes', target: this, attributeName: name });
  }
  removeAttribute(name: string) {
    this.attrs.delete(name);
  }
  get className() {
    return this.getAttribute('class') || '';
  }
  set className(v: string) {
    this.setAttribute('class', v);
  }
  get id() {
    return this.getAttribute('id') || '';
  }
  set id(v: string) {
    this.setAttribute('id', v);
  }
  get title() {
    return this.getAttribute('title') || '';
  }
  set title(v: string) {
    this.setAttribute('title', v);
  }
  get placeholder() {
    return this.getAttribute('placeholder') || '';
  }
  set placeholder(v: string) {
    this.setAttribute('placeholder', v);
  }
  get alt() {
    return this.getAttribute('alt') || '';
  }
  set alt(v: string) {
    this.setAttribute('alt', v);
  }
  get translate() {
    return this.getAttribute('translate') !== 'no';
  }
  set translate(v: boolean) {
    this.setAttribute('translate', v ? 'yes' : 'no');
  }
  get classList() {
    const has = (c: string) => this.className.split(/\s+/).includes(c);
    const set = (c: string, on: boolean) => {
      this.className = [...new Set(this.className.split(/\s+/).filter((x) => x && x !== c)), ...(on ? [c] : [])].join(
        ' ',
      );
    };
    return {
      contains: has,
      add: (c: string) => set(c, true),
      remove: (c: string) => set(c, false),
      toggle: (c: string, on = !has(c)) => (set(c, on), on),
    };
  }
  put(at: number, kids: (FNode | string)[]) {
    const nodes = kids.flatMap((k) =>
      typeof k === 'string' ? [new FText(k)] : k instanceof FEl && k.tagName === '#fragment' ? [...k.childNodes] : [k],
    );
    nodes.forEach((n) => (detach(n), (n.parentNode = this)));
    this.childNodes.splice(Math.min(at, this.childNodes.length), 0, ...nodes);
    if (nodes.length) changed(this, { type: 'childList', addedNodes: nodes });
  }
  append = (...kids: (FNode | string)[]) => this.put(this.childNodes.length, kids);
  prepend = (...kids: (FNode | string)[]) => this.put(0, kids);
  after = (...kids: (FNode | string)[]) => this.parentNode!.put(this.parentNode!.childNodes.indexOf(this) + 1, kids);
  appendChild = (kid: FNode) => (this.append(kid), kid);
  remove = () => detach(this);
  replaceChildren(...kids: (FNode | string)[]) {
    this.childNodes.forEach((n) => (n.parentNode = null));
    this.childNodes = [];
    this.append(...kids);
  }
  get children() {
    return this.childNodes.filter((n): n is FEl => n instanceof FEl);
  }
  get firstChild() {
    return this.childNodes[0] || null;
  }
  get textContent() {
    return this.childNodes.map((n) => n.textContent).join('');
  }
  set textContent(v: string) {
    this.replaceChildren(...(v ? [String(v)] : []));
  }
  get innerHTML(): string {
    return this.childNodes.map((n) => (n instanceof FEl ? n.outerHTML : n.data)).join('');
  }
  set innerHTML(html: string) {
    const m = /^<([a-z]+)(?: class="([^"]*)")?/.exec(html);
    if (!m) throw new Error(`unsupported HTML: ${html.slice(0, 60)}`);
    const e = new FEl(m[1]);
    if (m[2]) e.className = m[2];
    if (this.tagName === 'template') this.content = { firstChild: e };
    else this.replaceChildren(e);
  }
  contains(n: FNode | null) {
    for (let p = n; p; p = p.parentNode) if (p === this) return true;
    return false;
  }
  matches = (sel: string) =>
    sel.split(',').some((s) =>
      fits(
        this,
        s
          .trim()
          .replace(/\s*>\s*/g, ' > ')
          .split(/\s+/),
      ),
    );
  closest(sel: string) {
    for (let p: FEl | null = this; p; p = p.parentNode) if (p.matches(sel)) return p;
    return null;
  }
  below = (skip?: (n: FNode) => boolean): FNode[] =>
    this.childNodes.flatMap((n) => (skip?.(n) ? [] : [n, ...(n instanceof FEl ? n.below(skip) : [])]));
  querySelectorAll = (sel: string) => this.below().filter((n): n is FEl => n instanceof FEl && n.matches(sel));
  querySelector = (sel: string) => this.querySelectorAll(sel)[0] || null;
  addEventListener = (type: string, fn: Handler) => this.listeners.set(type, [...(this.listeners.get(type) || []), fn]);
  removeEventListener = nothing;
  dispatch = (type: string, more: object = {}) =>
    (this.listeners.get(type) || []).forEach((fn) =>
      fn({ type, target: this, currentTarget: this, preventDefault: nothing, stopPropagation: nothing, ...more }),
    );
  click = () => this.dispatch('click');
  showModal = nothing;
  close = () => this.dispatch('close');
  focus = () => {
    if (this.isConnected) (globalThis as unknown as { document: { activeElement: FEl } }).document.activeElement = this;
  };
  get outerHTML(): string {
    return `<${this.tagName}${[...this.attrs, ...Object.entries(this.dataset)].map(([k, v]) => ` ${k}="${v}"`).join('')}>${this.innerHTML}</${this.tagName}>`;
  }
  getBoundingClientRect = () => ({ top: 0, bottom: 0, left: 0, right: 0, width: 0, height: 0 });
}
export class FButton extends FEl {}

export function setupTranslateDom(extra: Record<string, unknown> = {}) {
  const html = new FEl('html'),
    body = (docBody = new FEl('body')),
    byId = new Map<string, FEl>();
  html.append(body);
  const el = (tag: string, id: string, attrs: Record<string, string> = {}) => {
    const e = new FEl(tag);
    e.id = id;
    for (const k in attrs) e.setAttribute(k, attrs[k]);
    return byId.set(id, e).get(id)!;
  };
  const NodeFilter = { SHOW_ELEMENT: 1, SHOW_TEXT: 4, FILTER_ACCEPT: 1, FILTER_REJECT: 2 };
  const page = {
    body,
    documentElement: html,
    activeElement: body,
    currentScript: null,
    hidden: false,
    baseURI: 'https://app.test/',
    addEventListener: nothing,
    removeEventListener: nothing,
    createElement: (tag: string) => (tag === 'button' ? new FButton(tag) : new FEl(tag)),
    createElementNS: (_ns: string, tag: string) => new FEl(tag),
    createDocumentFragment: () => new FEl('#fragment'),
    getElementById: (id: string) => byId.get(id) || el('div', id),
    querySelector: (sel: string) => body.querySelector(sel),
    querySelectorAll: (sel: string) => body.querySelectorAll(sel),
    createTreeWalker: (root: FEl, _show: number, filter?: { acceptNode(n: FNode): number }) => {
      const list = root.below(filter && ((n) => filter.acceptNode(n) === NodeFilter.FILTER_REJECT));
      let i = 0;
      return {
        currentNode: root as FNode,
        nextNode() {
          return (this.currentNode = list[i++] || null!) || null;
        },
      };
    },
  };
  const asked: string[] = [],
    files = new Map<string, unknown>();
  const DE: Record<string, string> = JSON.parse(
    fs.readFileSync(new URL('../../../shared/i18n/de.json', import.meta.url), 'utf8'),
  );
  const tr = (en: string) => DE[en] ?? `de: ${en}`;
  const fetched = async (url: unknown, init?: { body?: URLSearchParams }) => {
    const u = String(url),
      file = files.get(u.replace('https://app.test/', ''));
    if (u.endsWith('/i18n/de.json')) return { ok: true, status: 200, json: async () => DE };
    if (file) return { ok: true, status: 200, json: async () => file };
    if (!u.startsWith('https://translate.googleapis.com/')) return { ok: false, status: 404, json: async () => ({}) };
    const q = new URLSearchParams(init!.body).getAll('q');
    asked.push(...q);
    return { ok: true, status: 200, json: async () => q.map((t) => `de: ${t}`) };
  };
  useBackend(memStorage({ [LANGUAGE]: 'de' }));
  Object.assign(globalThis, {
    document: page,
    window: globalThis,
    location: { href: 'https://app.test/' },
    Node: { TEXT_NODE: 3, ELEMENT_NODE: 1 },
    NodeFilter,
    MutationObserver: Observer,
    HTMLElement: FEl,
    HTMLButtonElement: FButton,
    Element: FEl,
    fetch: fetched,
    addEventListener: nothing,
    removeEventListener: nothing,
    innerHeight: 800,
    requestAnimationFrame: (f: () => void) => f(),
    ...extra,
  });
  // The app's timers go by a clock that only wait() moves on, 10 ms at a time; what each step set off is done before the next.
  mock.timers.enable({ apis: ['setTimeout', 'setInterval'] });
  const mocked = setTimeout;
  globalThis.setTimeout = ((fn: () => void, ms = 0, ...args: []) => mocked(fn, ms, ...args)) as typeof setTimeout; // (the mock never fires one set without a delay)
  const wait = async (ms = 250) => {
    for (let t = 0; t < ms; t += 10) {
      mock.timers.tick(10);
      await new Promise(setImmediate);
    }
  };
  return { body, el, asked, DE, tr, files, wait };
}

export const isEntry = (url: string) =>
  !!process.argv[1] && path.resolve(process.argv[1]).toLowerCase() === fileURLToPath(url).toLowerCase();

if (isEntry(import.meta.url)) {
  let frames: (() => void)[] = [],
    perf = 0,
    trip: object | null = null;
  Object.defineProperty(globalThis, 'performance', { value: { now: () => perf }, configurable: true });
  const online: (() => void)[] = [];
  const { body, el, asked, DE, wait } = setupTranslateDom({
    innerWidth: 400,
    addEventListener: (type: string, fn: () => void) => type === 'online' && online.push(fn),
    requestAnimationFrame: (f: () => void) => frames.push(f),
    cancelAnimationFrame: nothing,
  });
  const tripBtn = el('button', 'tripBtn'),
    srSay = el('p', 'srSay', { translate: 'no' }),
    toastEl = el('div', 'toast'),
    tripSaid = new FEl('span');
  tripSaid.className = 'sr-only';
  tripSaid.append('Choose where the trip starts');
  tripBtn.append(tripSaid);
  body.append(tripBtn, srSay, toastEl);

  const any: unknown = new Proxy(function () {}, {
    get: (_t, k) => (k === Symbol.toPrimitive ? () => '' : k === 'then' ? undefined : any),
    apply: () => any,
    construct: () => any as object,
    set: () => true,
  });
  const TESTED = ['app/platforms.ts', 'app/vehicle-follow.ts', 'app/trip-ends.ts', 'app/saved-places-ui.ts'];
  const REAL = new Set(
    [
      ...TESTED,
      'app/sheet.ts',
      'app/state.ts',
      'dom.ts',
      'kante-api.ts',
      'store.ts',
      'storage-names.ts',
      'translate.ts',
      'toast.ts',
      'announce.ts',
    ].map((f) => new URL(f, SRC_URL).href),
  );
  const inputs = { from: new FEl('input'), to: new FEl('input'), via: new FEl('input') };
  const VEHICLE = 'Zqxbus Nord',
    NEXT = 'Zqxhalt Eck',
    FIRST = 'Zqxstart Ost',
    BOARD = 'Zqxeinstieg West',
    PLACE = 'Zqxort Gasse 4',
    STOP = 'Zqxwidget Platz';
  const given: Record<string, Record<string, unknown>> = {
    '../engine.ts': {
      KANTE: { base: 'https://engine.test', trip: async () => trip, failure: () => null, has: () => false },
    },
    '../live.ts': {
      KANTE_LIVE: {
        journeyLike: (l: { name?: string } | null, to?: string) => ({ name: l?.name || '', category: 'B', to }),
        liveText: () => ({ text: '' }),
        liveDep: (c: { dep?: number }) => c.dep ?? null,
        liveInfoOf: () => null,
      },
      legNow: () => 0,
      lineKey: (l: { name?: string }) => l?.name || '',
      nearestVehicle: () => null,
      tripPoint: () => null,
    },
    '../now.ts': { nowMs: () => Date.now(), engineNow: () => Date.now() / 1000 },
    '../geo.ts': { distKm: () => 0.3 },
    '../util.ts': { fmtDist: (m: number) => `${Math.round(m)} m`, platformKey: () => '' },
    'journey-steps.ts': {
      lineLabel: (j: { name?: string }) => j.name || '',
      modeOf: () => 'bus',
      lineVars: (e: unknown) => e,
      fmtTime: () => '12:30',
      icon: () => '',
      stopName: (c: { quay?: { stationName: string } }) => c.quay?.stationName || '',
      liveMs: (c: { dep?: number }) => (c.dep ?? 0) * 1000,
      planMs: (c: { dep?: number }) => (c.dep ?? 0) * 1000,
    },
    'map.ts': {
      map: {
        on: nothing,
        fitBounds: nothing,
        easeTo: nothing,
        getBounds: () => ({ contains: () => false }),
        getCenter: () => ({ toArray: () => [7.44, 46.95] }),
      },
      dropPadding: nothing,
    },
    'live-vehicles.ts': { vehAnswered: () => false, vehFocusNow: () => null, vehShown: () => [] },
    'location.ts': { gpsOn: () => false, userLngLat: null },
    'search.ts': { inputs, KIND: {}, list: new FEl('ul') },
    'search-pins.ts': { onTap: (n: FEl, fn: () => void) => n.addEventListener('click', fn), render: nothing },
    '../saved-places.ts': {
      SAVED_PLACES: { list: () => [], KEY: { onChange: nothing } },
      SAVED_JOURNEYS: { KEY: { onChange: nothing } },
    },
    'tracking.ts': { vehMarkerShows: () => false },
  };
  const wanted = new Map<string, Set<string>>();
  for (const f of [...TESTED, 'app/sheet.ts', 'toast.ts']) {
    const href = new URL(f, SRC_URL).href;
    for (const m of fs
      .readFileSync(new URL(href), 'utf8')
      .matchAll(/^import\s+(type\s+)?\{([^}]*)\}\s+from\s+'(\.[^']+)'/gm)) {
      const to = new URL(m[3], href).href;
      if (m[1] || REAL.has(to)) continue;
      const names = m[2]
        .split(',')
        .map((n) => n.trim())
        .filter((n) => n && !n.startsWith('type '))
        .map((n) => n.split(/\s+as\s+/)[0]);
      wanted.set(to, new Set([...(wanted.get(to) || []), ...names]));
    }
  }
  for (const [href, names] of wanted) {
    const own = Object.entries(given).find(([f]) => new URL(f, APP_URL).href === href)?.[1] || {};
    fakeModule(href, Object.fromEntries([...names].map((n) => [n, n in own ? own[n] : any])), SRC_URL);
  }
  class Marker {
    setLngLat = () => this;
    addTo = () => this;
    remove = () => this;
    getElement = () => new FEl('div');
  }
  fakePkg('maplibre-gl', { LngLatBounds: any, Marker, Popup: any });
  const PF: { widgetButton(uic: string, st: { name: string; mode: string }): FEl | null } = await loadMod(
    'app/platforms.ts',
    SRC_URL,
  );
  const VF: {
    showLine(g: object, box: object): void;
    closeLine(): void;
    followDeparture(d: object): void;
    stopFollowing(): void;
  } = await loadMod('app/vehicle-follow.ts', SRC_URL);
  const TE: { tripLabel(): void } = await loadMod('app/trip-ends.ts', SRC_URL);
  const ST: { placeView: { directions: { to: string; go: () => void } | null } } = await loadMod(
    'app/state.ts',
    SRC_URL,
  );
  const TO: {
    showToast(
      t: string | readonly (string | { asIs: string })[],
      ms?: number,
      a?: { label: string; run(): void }[],
    ): number;
    reloadAction(): { label: string; run(): void };
  } = await loadMod('toast.ts', SRC_URL);
  await loadMod('translate.ts', SRC_URL);
  const noName = (what: string, names: string[]) => {
    const words = names.flatMap((n) =>
        n
          .toLowerCase()
          .split(/\s+/)
          .filter((w) => /^zqx/.test(w)),
      ),
      has = (s: string) => words.some((w) => s.toLowerCase().includes(w));
    const got = [...new Set(asked.filter(has))];
    check(
      !got.length,
      `${what}: no name in a translation request${got.length ? ` (asked: ${got.map((q) => JSON.stringify(q)).join(', ')})` : ''}`,
    );
    const labels = body
      .below()
      .filter((n): n is FEl => n instanceof FEl)
      .flatMap((e) => ['aria-label', 'title'].map((a) => e.getAttribute(a) || ''))
      .filter(has);
    check(
      !labels.length,
      `${what}: no name in an aria-label or a title${labels.length ? ` (${labels.join(' | ')})` : ''}`,
    );
  };
  group("1. a stop card's button that puts its departures on the home screen");
  (globalThis as Record<string, unknown>).Capacitor = {
    Plugins: { AppBridge: { pinBoard: async () => ({ pinned: true }) } },
  };
  const wb = PF.widgetButton('8507000', { name: STOP, mode: 'bus' });
  check(!!wb, 'the button is made (the Android app)');
  if (wb) body.append(wb);
  await wait();
  const wn = wb ? namesKept(wb, body, STOP) : { ok: false, said: '' };
  check(wn.ok, `a screen reader hears the stop's name, as written (${wn.said})`);
  noName('the widget button', [STOP]);
  group('2. a line found in the search: its vehicles to pick, each by where it goes and its next stop');
  const veh = {
    tripId: 't1',
    serviceDate: '2026-12-17',
    headsign: VEHICLE,
    nextStop: NEXT,
    line: { name: '10' },
    from: { latE7: 469500000, lonE7: 74400000 },
  };
  VF.showLine({ key: '10', line: { name: '10' }, headsigns: [VEHICLE], vehicles: [veh] }, {});
  await wait();
  const row = body.querySelector('.fc-row'),
    rowSaid = row?.querySelector('.sr-only');
  check(
    !!row && row.textContent.includes(VEHICLE) && row.textContent.includes(NEXT),
    `the row shows where it goes and its next stop (${row?.textContent})`,
  );
  check(
    !!row && !row.hasAttribute('aria-label') && !!rowSaid && row.childNodes[0] === rowSaid,
    `the row is named by its words, "Follow …" first for a screen reader (${rowSaid?.textContent})`,
  );
  const rn = row ? namesKept(row, body, VEHICLE) : { ok: false, said: '' };
  check(rn.ok, `a screen reader hears where it goes, as written (${rn.said})`);
  check(!!row && namesKept(row, body, NEXT).ok, 'and its next stop');
  noName("the line's vehicles", [VEHICLE, NEXT]);
  VF.closeLine();
  group('3. a departure followed before its trip has started: where it starts, and where you get on');
  const nowS = Math.floor(Date.now() / 1000);
  trip = {
    cancelled: false,
    position: { state: PositionState.BEFORE_START },
    calls: [
      { seq: 1, dep: nowS + 600, quay: { stationName: FIRST } },
      { seq: 4, dep: nowS + 900, quay: { stationName: BOARD } },
    ],
  };
  VF.followDeparture({ tripId: 't2', serviceDate: '2026-12-17', seq: 4, line: { name: '10' }, headsign: VEHICLE });
  const frame = async () => {
    perf += 2000;
    frames.splice(0).forEach((x) => x());
    await wait();
  };
  await frame();
  await frame();
  const card = body.querySelector('.follow-card')?.textContent || '';
  const cardSaid = `${DE['Not on its way yet: starts from']} ${FIRST} ${DE['at {1}']?.replace('{1}', '12:30')}`;
  check(card.includes(FIRST) && card.includes(BOARD), `the card says where it starts and where you get on (${card})`);
  check(card.includes(VEHICLE), 'and where it goes');
  check(card.includes(cardSaid), `where it starts, then when, each in its own German words: "${cardSaid}"`);
  const missing = ['de', 'fr', 'it'].flatMap((l) => {
    const d = JSON.parse(fs.readFileSync(new URL(`../../../shared/i18n/${l}.json`, import.meta.url), 'utf8')) as Record<
      string,
      string
    >;
    return ['Not on its way yet: starts from', 'Not on its way yet: starts from its first stop', 'at {1}']
      .filter((k) => !d[k])
      .map((k) => `${l}: ${k}`);
  });
  check(!missing.length, `…and in French and Italian (${missing.join(', ') || 'all there'})`);
  // Without a connection Google can't be asked; and it got these settings wrong ("J'aime votre appareil").
  const code = (dir: string): string[] =>
    fs
      .readdirSync(new URL(dir, SRC_URL))
      .filter((f) => f.endsWith('.ts'))
      .map((f) => fs.readFileSync(new URL(dir + f, SRC_URL), 'utf8'));
  const html = fs.readFileSync(new URL('../index.html', SRC_URL), 'utf8');
  const own = [
    ...['app/', './'].flatMap(code).flatMap((c) => [...c.matchAll(/'(No connection[.:] [^']+)'/g)].map((m) => m[1])),
    ...['Journeys', 'Departures'].map((s) => `No connection. ${s} load once you're back online.`),
    'Stops and addresses could not be loaded.',
    'Offline · check times at the stop',
    ...[...html.matchAll(/<option value="(?:system|light|dark)">([^<]+)<|id="setBuzz[TD]">([^<]+)</g)].map(
      (m) => m[1] ?? m[2],
    ),
  ];
  const lacking = ['de', 'fr', 'it'].flatMap((l) => {
    const d = JSON.parse(fs.readFileSync(new URL(`../../../shared/i18n/${l}.json`, import.meta.url), 'utf8')) as Record<
      string,
      string
    >;
    return own.filter((k) => !d[k]).map((k) => `${l}: ${k}`);
  });
  check(
    own.length === 12 && !lacking.length,
    `what shows without a connection, dark mode and the vibration: in the app's own words (${own.length}; ${lacking.join(', ') || 'all there'})`,
  );
  noName('the vehicle followed', [VEHICLE, FIRST, BOARD]);
  VF.stopFollowing();
  group("4. a place on show: the search card's trip button");
  ST.placeView.directions = { to: PLACE, go: nothing };
  TE.tripLabel();
  await wait();
  const tn = namesKept(tripBtn, body, PLACE);
  check(tn.ok && tn.said.endsWith(` ${PLACE}`), `a screen reader hears the place's name, as written (${tn.said})`);
  check(!tripBtn.hasAttribute('aria-label'), 'in no aria-label');
  noName('the trip button', [PLACE]);
  ST.placeView.directions = null;
  TE.tripLabel();
  check(
    namesKept(tripBtn, body, 'Choose where the trip starts').said.includes('Choose where the trip starts'),
    'with no place on show: "Choose where the trip starts"',
  );
  group('5. a toast that says what was typed (Search this area) or what a sign read (stopvision.ts)');
  const TYPED = '“Zqxsuche Feld”',
    VIA = 'Zqx Platz?',
    src = (f: string) => flat(fs.readFileSync(new URL(f, SRC_URL), 'utf8'));
  TO.showToast(['Nothing found in this part of the map for', { asIs: TYPED }]);
  await wait();
  check(
    toastEl.textContent.includes(TYPED) &&
      toastEl.querySelectorAll('[translate="no"]').some((k) => k.textContent === TYPED),
    `it shows what was typed, as written (${toastEl.textContent})`,
  );
  await wait(300);
  check(srSay.textContent.includes(TYPED), `and says it (${srSay.textContent})`);
  noName('the toast', [TYPED]);
  check(
    /showToast\(\['Nothing found in this part of the map for', \{ asIs: `“\$\{text\}”` \}\]\)/.test(
      src('app/search-pins.ts'),
    ),
    'Search this area: what was typed, in the toast',
  );
  check(
    /app!\.toast\(\['No stop nearby has the name read on that sign:', \{ asIs: /.test(src('stopvision.ts')),
    'stopvision.ts: what was read, in the toast',
  );
  TO.showToast(['Have you been to', { asIs: VIA }], 4000, [
    { label: 'Yes', run: nothing },
    { label: 'No', run: nothing },
  ]);
  await wait();
  const buttons = toastEl.querySelectorAll('button').map((b) => b.textContent);
  check(
    toastEl.querySelectorAll('[translate="no"]').some((k) => k.textContent === VIA) &&
      buttons.length === 2 &&
      buttons.join() !== 'Yes,No',
    `the via asked about, as written, with Yes and No in the language picked (${toastEl.textContent})`,
  );
  await wait(300);
  check(
    srSay.textContent === `Waren Sie schon bei ${VIA} Ja Nein Schaltflächen in der Meldung.`,
    `and says it, and its buttons (${srSay.textContent})`,
  );
  noName('the via asked about', [VIA]);
  check(
    /showToast\(\['Have you been to', \{ asIs: `\$\{via\.title\}\?` \}\]/.test(src('app/tracking.ts')),
    "tracking.ts: the via's name, in the toast as it is",
  );
  TO.showToast('A newer version of the app is there. Reload the page to use it.', 8000, [TO.reloadAction()]);
  await wait();
  check(
    toastEl.textContent.endsWith('Neu laden') && !/Reload|newer/.test(toastEl.textContent),
    `a newer version: the words and the Reload button in the language picked (${toastEl.textContent})`,
  );
  group('6. a place to set as Home from the start field: its placeholder comes back');
  const SP: { shortcuts(f: 'from'): FEl; endSetting(): void } = await loadMod('app/saved-places-ui.ts', SRC_URL);
  body.append(inputs.from);
  inputs.from.placeholder = 'Your location';
  await wait();
  asked.length = 0;
  SP.shortcuts('from').querySelector('button')!.click();
  await wait();
  check(inputs.from.placeholder === DE['Search for your home'], `it asks for your home (${inputs.from.placeholder})`);
  SP.endSetting();
  await wait();
  check(
    inputs.from.placeholder === DE['Your location'] && !asked.length,
    `then what it was, not a translation of the translation (${inputs.from.placeholder}; asked: ${asked.join(', ') || 'nothing'})`,
  );
  group("7. the app's own French fails to load: English, not Google's words, until it is in");
  const byId = (id: string) =>
    (globalThis as unknown as { document: { getElementById(id: string): FEl } }).document.getElementById(id);
  const picker = byId('langPage'),
    status = byId('langStatus'),
    word = new FEl('p'),
    realFetch = globalThis.fetch;
  const FR: Record<string, string> = JSON.parse(src('../../../shared/i18n/fr.json'));
  let answer: () => Promise<object> = async () => {
      throw new TypeError('Failed to fetch');
    },
    loads = 0;
  globalThis.fetch = ((url: unknown, init?: RequestInit) =>
    /\/i18n\/(fr|it)\.json$/.test(String(url)) ? (loads++, answer()) : realFetch(url as string, init)) as typeof fetch;
  body.replaceChildren(word);
  word.append('Settings');
  const send = (type: string, target: FEl, more: object = {}) => {
    let stopped = false;
    (picker.listeners.get(type) || []).forEach((fn) =>
      fn({
        type,
        target,
        preventDefault: nothing,
        stopPropagation: () => {
          stopped = true;
        },
        ...more,
      }),
    );
    return stopped;
  };
  const radio = (value: string) =>
    Object.assign(new FEl('input'), { className: 'lang-check', type: 'radio', value, checked: true });
  const pickLang = async (value: string) => (send('click', radio(value)), send('change', radio(value)), await wait());
  asked.length = 0;
  await pickLang('fr');
  check(
    word.textContent === 'Settings' && !asked.length && loads === 1,
    `no connection: in English, Google not asked (${word.textContent}, ${asked.length} asked)`,
  );
  check(
    status.textContent.startsWith('Translations can’t be loaded'),
    `the language page says so (${status.textContent})`,
  );
  const said: string[] = [],
    say = (globalThis as unknown as { APP_LANG: { say(t: string, cb: (t: string) => void): void } }).APP_LANG.say;
  say('Home', (t) => said.push(t));
  answer = async () => ({ ok: false, status: 503 });
  online.forEach((fn) => fn());
  await wait();
  check(
    word.textContent === 'Settings' && !asked.length && loads === 2,
    'tried again, the server fails: still English',
  );
  answer = async () => ({ ok: true, status: 200, json: async () => FR });
  online.forEach((fn) => fn());
  await wait();
  check(
    word.textContent === FR.Settings && !asked.length && loads === 3,
    `loaded on the next try: the app's own French (${word.textContent})`,
  );
  check(!status.textContent, 'and the message goes');
  check(said.join() === FR.Home, `a word a module asked for meanwhile (say()) is answered then, once (${said.join()})`);
  say('Next stop: {1}', (t) => said.push(t));
  check(
    said.at(-1) === FR['Next stop: {1}'] && !asked.length,
    `a text with a place for a name keeps it (${said.at(-1)})`,
  );
  answer = async () => ({ ok: false, status: 404 });
  await pickLang('it');
  online.forEach((fn) => fn());
  await wait();
  check(
    loads === 4 && word.textContent === 'de: Settings' && !status.textContent,
    `gone (404, after a deploy): Google's words, not asked for again (${loads - 3} loads, ${word.textContent})`,
  );
  group('8. the language list with the keyboard');
  const lang = () => (globalThis as unknown as { APP_LANG: { code: string } }).APP_LANG.code;
  // (an arrow key: the browser checks the next radio, with a click and a change)
  const arrow = (value: string) => (
    send('keydown', radio(value), { key: 'ArrowDown' }), send('click', radio(value)), send('change', radio(value))
  );
  arrow('es');
  send('keyup', radio('es'), { key: 'ArrowDown' });
  arrow('de');
  check(lang() === 'it', `the arrows move the selection, the language stays (${lang()})`);
  send('keyup', radio('de'), { key: 'ArrowDown' });
  send('keydown', radio('de'), { key: 'Enter' });
  check(lang() === 'de', `Enter applies it (${lang()})`);
  arrow('es');
  send('keyup', radio('es'), { key: 'ArrowDown' });
  send('keydown', radio('es'), { key: ' ' });
  send('keyup', radio('es'), { key: ' ' });
  send('click', radio('es')); // (already checked: a click, but no change)
  check(lang() === 'es', `so does Space (${lang()})`);
  send('click', radio('en'));
  check(lang() === 'en', `and a click with no pointer before it, a screen reader's (${lang()})`);
  const find = Object.assign(byId('langSearch'), { value: 'fren' }) as FEl & { value: string };
  const stopped = send('keydown', find, { key: 'Escape' });
  check(
    stopped && !find.value,
    `Escape in the search clears it, and Settings, behind it, does not hear it (${stopped}, "${find.value}")`,
  );

  finish();
  process.exit(Number(process.exitCode || 0));
}
