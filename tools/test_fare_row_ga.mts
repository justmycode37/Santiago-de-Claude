// Tests for the journey's fare row when the traveller holds a GA (src/app/journey-actions.ts fareRow(), and the fares
// add-on's row in its place, src/extensions/fares/index.ts): a trip the GA covers is never sent to the fare service and
// shows "GA", never a CHF price (live or saved), with Trip history off (core's row) and on (the add-on's); switched off
// while the footer is open, the row asks then and shows the price. Both modules are imported as they are, with the
// parts of the page they import stubbed (every name journey-actions.ts imports is a no-op unless given here) and a tiny
// fake of the DOM's elements. Offline; exit code 1 on any failure.
//
//   node --experimental-test-module-mocks tools/test_fare_row_ga.mts
import { mock } from 'node:test';
import { readFileSync } from 'node:fs';

let passed = 0, failed = 0;
const check = (ok: unknown, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

const [major, minor] = process.versions.node.split('.').map(Number);
const hasExports = major > 25 || (major === 25 && minor >= 9) || (major === 24 && minor >= 15);
const nothing = () => {};

// ---- A tiny DOM: elements that hold children and properties, and their text ----
class El {
  children: (El | string)[] = [];
  attrs: Record<string, string> = {};
  hidden = false; title = ''; id = ''; isConnected = true; value = ''; disabled = false;
  tag: string; className: string | null;
  constructor(tag: string, className: string | null = null) { this.tag = tag; this.className = className; }
  append(...kids: (El | string)[]) { this.children.push(...kids); }
  replaceChildren(...kids: (El | string)[]) { this.children = kids; }
  setAttribute(k: string, v: string) { this.attrs[k] = v; }
  addEventListener() {}
  querySelector() { return new El('input'); }
  set textContent(t: string) { this.children = [t]; }
  get textContent(): string { return this.children.map((c) => (typeof c === 'string' ? c : c.textContent)).join(''); }
}
const h = (tag: string, cls?: string | null, ...kids: unknown[]) => {
  const e = new El(tag, cls);
  (kids.flat(Infinity) as (El | string | null)[]).forEach((k) => { if (k != null && (k as unknown) !== false && k !== '') e.append(typeof k === 'object' ? k : String(k)); });
  return e;
};
(globalThis as { document?: unknown }).document = { createElement: (t: string) => new El(t), querySelector: () => null };

// ---- What the page gives the two rows ----
let hasGA = true, tracking = false, asked = 0;
const QUOTE = { fare: 20.8, halfFare: 10.4 };
const profile = () => ({ hasGA, hasHalfFare: false });
const PRICING_HISTORY = {
  profile, findConfirmed: () => null, list: () => [], onChange: () => nothing, hasDummy: () => false,
  // a price saved for the route: the add-on shows it when there is no live one
  routeFare: () => ({ fare: 31, halfFare: 15.5, date: '2026-12-01' }),
};
// the journey on show: one train, Bern – Zürich HB, every stop a Swiss station (or, `abroad`, the last one not)
let abroad = false;
const stopAt = (uic: string, name: string) => ({ quay: { stationId: uic, stationName: name }, aimedDep: 1797000000 });
const ride = () => {
  const stops = [stopAt('8507000', 'Bern'), stopAt(abroad ? 'st:Parentde:Weil' : '8503000', 'Zürich HB')];
  return { type: 'ride', stops: [[7.439, 46.949], [8.54, 47.378]], s: { stops, from: stops[0], to: stops[1], line: { name: 'IC 8' } } };
};
const journey: { conn: object | null; steps: unknown[] } = { conn: {}, steps: [] };
let addOn: ((args: object) => unknown) | null = null;

const given: Record<string, Record<string, unknown>> = {
  '../src/app/state.ts': { journey, searchState: {}, sheet: {}, tracking: {} },
  '../src/app/sheet.ts': { h, kIcon: () => null, kBtn: (cls: string, _l: string | null, _f: unknown, ...kids: unknown[]) => h('button', cls, ...kids), setDetent: nothing, sheetDetent: nothing },
  '../src/pricing-history.ts': { PRICING_HISTORY, keepTripsWhen: nothing },
  '../src/app/journey-fares.ts': { quoteTicket: () => { asked++; return Promise.resolve(QUOTE); }, swissTicketTime: nothing },
  '../src/app/journey-steps.ts': {
    stopName: (c: { quay: { stationName: string } }) => c.quay.stationName, lineLabel: (l: { name: string }) => l.name,
    stopUic: (c: { quay: { stationId: string } }) => c.quay.stationId,
    dayLabel: nothing, fmtTime: nothing, journeyEnd: nothing, journeyStart: nothing, isRide: nothing,
  },
  // (one leg a ride: the train, its operator, and its stops' stations)
  '../src/app/journey-row-extras.ts': {
    rideFacts: (s: { stops: { quay: { stationId: string } }[] }) => [{ mode: 'rail', operator: 'Schweizerische Bundesbahnen SBB', line: 'IC 8', stations: s.stops.map((c) => c.quay.stationId) }],
  },
  '../src/ticket-class.ts': { CLASS_KEY: { get: () => 2 } },
  '../src/extensions/slots.ts': { SLOTS: { render: (_n: string, f: (fn: unknown) => unknown) => (addOn ? [f(addOn)].filter(Boolean) : []) } },
  '../src/settings.ts': { SETTINGS: { prefs: () => ({ fareTracking: tracking }) } },
  '../src/lazy.ts': { load: nothing, reloadNote: nothing },
  '../src/toast.ts': { showToast: nothing },
  '../src/extensions/settings-ui.ts': { switchRow: () => new El('div'), navRow: () => ({ row: new El('div'), note: new El('small') }), section: () => new El('section') },
};
// every other module journey-actions.ts imports: each name it imports, a no-op (the fare row does not reach them)
const real = new Set(['../journey-extras.ts', '../ticket-options.ts']);
const source = readFileSync(new URL('../src/app/journey-actions.ts', import.meta.url), 'utf8');
for (const m of source.matchAll(/^import \{([^}]*)\} from '([^']+)';$/gm)) {
  if (real.has(m[2])) continue;
  const file = new URL(m[2], new URL('../src/app/', import.meta.url)).href;
  const key = Object.keys(given).find((k) => new URL(k, import.meta.url).href === file);
  const names = m[1].split(',').map((n) => n.trim()).filter((n) => n && !n.startsWith('type ')).map((n) => n.split(' as ')[0]);
  const exports: Record<string, unknown> = { ...Object.fromEntries(names.map((n) => [n, nothing])), ...(key ? given[key] : {}) };
  if (key) delete given[key];
  mock.module(file, (hasExports ? { exports } : { namedExports: exports }) as Parameters<typeof mock.module>[1]);
}
for (const [file, exports] of Object.entries(given)) {
  mock.module(new URL(file, import.meta.url).href, (hasExports ? { exports } : { namedExports: exports }) as Parameters<typeof mock.module>[1]);
}

// (imported by a URL tsc does not follow: the page modules behind it are checked with the DOM's types, not Node's)
const core: { fareRow(hasTicket: boolean): { row: El; refresh?: () => void } | null } =
  await import(new URL('../src/app/journey-actions.ts', import.meta.url).href);
const fares: { activate(ctx: object): void } = await import(new URL('../src/extensions/fares/index.ts', import.meta.url).href);
fares.activate({
  layer: () => ({ open: nothing, closed: nothing }), signal: { aborted: false }, onDispose: nothing,
  contribute: (slot: string, f: unknown) => { if (slot === 'journey.fare') addOn = f as (args: object) => unknown; },
});
const settle = () => new Promise((r) => setTimeout(r, 0));

for (const on of [false, true]) {
  tracking = on;
  console.log(`Trip history ${on ? 'on (the add-on\'s row)' : 'off (core\'s row)'}`);
  const open = () => { journey.steps = [ride()]; asked = 0; return core.fareRow(true)!; };

  hasGA = true; abroad = false;
  let row = open();
  await settle();
  check(asked === 0, 'a trip the GA covers: the fare service is not asked');
  check(/GA/.test(row.row.textContent) && !/CHF/.test(row.row.textContent), `it shows "GA", no price: "${row.row.textContent}"`);
  hasGA = false;
  row.refresh?.();
  await settle();
  check(asked === 1 && /CHF/.test(row.row.textContent) && !/Covered/.test(row.row.textContent), `the GA switched off while it is open: asked then, the price shown: "${row.row.textContent}"`);
  row.refresh?.();
  await settle();
  check(asked === 1, 'asked once');

  hasGA = false;
  row = open();
  await settle();
  check(asked === 1 && /CHF/.test(row.row.textContent), 'no GA: asked, the price shown');

  hasGA = true; abroad = true;
  row = open();
  await settle();
  check(asked === 1 && /CHF/.test(row.row.textContent) && !/Covered/.test(row.row.textContent), 'a GA on a trip over the border: asked, the price shown');
  abroad = false;
}

console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
