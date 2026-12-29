import assert from 'node:assert/strict';
import { after, before, describe, it } from 'node:test';
import { create } from '@bufbuild/protobuf';
import type { KanteApi } from '../src/api.ts';
import {
  CoordSchema,
  DepartureSchema,
  DeparturesResponseSchema,
  JourneySchema,
  LegSchema,
  LineSchema,
  MetaSchema,
  Mode,
  PlaceKind,
  PlaceSchema,
  QuaySchema,
  RideLegSchema,
  SearchResponseSchema,
  StopCallSchema,
  TripSchema,
  WalkKind,
  WalkSchema,
  WalkStepSchema,
} from '../src/gen/kante/v1/engine_pb.js';
import { resetI18nForTest } from '../src/i18n.ts';
import { AppStore, savedJourneyFromJourney, type PlaceItem } from '../src/state.ts';
import { createBoardPanel } from '../src/ui/board.ts';
import { createPlannerPanel } from '../src/ui/planner.ts';
import { createSavedPanel, createSettingsModal } from '../src/ui/saved.ts';
import { createSearchPanel } from '../src/ui/search.ts';

// Minimal in-memory DOM shim for behavioral UI component tests (zero external dependencies).
class FakeNode {
  parentNode: FakeNode | null = null;
  childNodes: FakeNode[] = [];
  nodeValue = '';

  get firstChild(): FakeNode | null {
    return this.childNodes[0] ?? null;
  }

  appendChild<T extends FakeNode>(child: T): T {
    if (child.parentNode) child.parentNode.removeChild(child);
    child.parentNode = this;
    this.childNodes.push(child);
    return child;
  }

  removeChild<T extends FakeNode>(child: T): T {
    const idx = this.childNodes.indexOf(child);
    if (idx >= 0) {
      this.childNodes.splice(idx, 1);
      child.parentNode = null;
    }
    return child;
  }

  remove(): void {
    this.parentNode?.removeChild(this);
  }

  get textContent(): string {
    if (this.childNodes.length === 0) return this.nodeValue;
    return this.childNodes.map((c) => c.textContent).join('');
  }

  set textContent(val: string) {
    this.childNodes = [];
    this.nodeValue = val;
  }

  contains(other: FakeNode | null): boolean {
    let cur = other;
    while (cur) {
      if (cur === this) return true;
      cur = cur.parentNode;
    }
    return false;
  }
}

class FakeElement extends FakeNode {
  readonly tagName: string;
  className = '';
  id = '';
  title = '';
  value = '';
  disabled = false;
  checked = false;
  selected = false;
  hidden = false;
  tabIndex = 0;
  innerHTML = '';
  dataset: Record<string, string | undefined> = {};
  readonly attributes = new Map<string, string>();
  readonly styleMap = new Map<string, string>();
  readonly listeners = new Map<string, Array<(ev: unknown) => void>>();
  readonly style = {
    setProperty: (k: string, v: string) => this.styleMap.set(k, v),
    getPropertyValue: (k: string) => this.styleMap.get(k) ?? '',
  };
  readonly classList = {
    toggle: (cls: string, force?: boolean) => {
      const set = new Set(this.className.split(/\s+/).filter(Boolean));
      const add = force === undefined ? !set.has(cls) : force;
      if (add) set.add(cls);
      else set.delete(cls);
      this.className = [...set].join(' ');
    },
    contains: (cls: string) => this.className.split(/\s+/).includes(cls),
  };

  constructor(tag: string) {
    super();
    this.tagName = tag.toUpperCase();
  }

  setAttribute(name: string, value: string): void {
    this.attributes.set(name, value);
    if (name === 'class') this.className = value;
  }

  getAttribute(name: string): string | null {
    return this.attributes.get(name) ?? null;
  }

  addEventListener(type: string, fn: (ev: unknown) => void): void {
    const list = this.listeners.get(type) ?? [];
    list.push(fn);
    this.listeners.set(type, list);
  }

  removeEventListener(type: string, fn: (ev: unknown) => void): void {
    const list = this.listeners.get(type);
    if (!list) return;
    const idx = list.indexOf(fn);
    if (idx >= 0) list.splice(idx, 1);
  }

  dispatch(type: string, extra: Record<string, unknown> = {}): void {
    const ev = {
      type,
      target: this,
      currentTarget: this,
      preventDefault: () => {},
      ...extra,
    };
    for (const fn of this.listeners.get(type) ?? []) fn(ev);
  }

  focus(): void {
    fakeDoc.activeElement = this;
    this.dispatch('focus');
  }

  click(): void {
    if (this.disabled) return;
    this.dispatch('click');
  }

  findAll(predicate: (el: FakeElement) => boolean): FakeElement[] {
    const out: FakeElement[] = [];
    const walk = (node: FakeNode) => {
      if (node instanceof FakeElement && predicate(node)) out.push(node);
      for (const child of node.childNodes) walk(child);
    };
    walk(this);
    return out;
  }
}

class FakeDocument {
  activeElement: FakeElement | null = null;
  readonly documentElement = new FakeElement('html');
  readonly body = new FakeElement('body');
  readonly listeners = new Map<string, Array<(ev: unknown) => void>>();

  createElement(tag: string): FakeElement {
    return new FakeElement(tag);
  }

  createTextNode(text: string): FakeNode {
    const node = new FakeNode();
    node.nodeValue = text;
    return node;
  }

  addEventListener(type: string, fn: (ev: unknown) => void): void {
    const list = this.listeners.get(type) ?? [];
    list.push(fn);
    this.listeners.set(type, list);
  }

  removeEventListener(type: string, fn: (ev: unknown) => void): void {
    const list = this.listeners.get(type);
    if (!list) return;
    const idx = list.indexOf(fn);
    if (idx >= 0) list.splice(idx, 1);
  }

  dispatch(type: string, extra: Record<string, unknown> = {}): void {
    const ev = { type, target: this.body, preventDefault: () => {}, ...extra };
    for (const fn of this.listeners.get(type) ?? []) fn(ev);
  }
}

let fakeDoc: FakeDocument;
const origDoc = globalThis.document;
const origHTMLElement = globalThis.HTMLElement;

before(() => {
  fakeDoc = new FakeDocument();
  (globalThis as unknown as { document: unknown }).document = fakeDoc;
  (globalThis as unknown as { HTMLElement: unknown }).HTMLElement = FakeElement;
  resetI18nForTest();
});

after(() => {
  (globalThis as unknown as { document: unknown }).document = origDoc;
  (globalThis as unknown as { HTMLElement: unknown }).HTMLElement = origHTMLElement;
});

const BERN: PlaceItem = { id: 'st:8507000', name: 'Bern', lat: 46.9488, lon: 7.4391, kind: PlaceKind.STATION };
const ZURICH: PlaceItem = { id: 'st:8503000', name: 'Zürich HB', lat: 47.3778, lon: 8.5402, kind: PlaceKind.STATION };

function makeSampleJourney() {
  return create(JourneySchema, {
    id: 'j-ui-1',
    dep: 1767000000,
    arr: 1767003600,
    durationS: 3600,
    transfers: 0,
    legs: [
      create(LegSchema, {
        kind: {
          case: 'ride',
          value: create(RideLegSchema, {
            line: create(LineSchema, {
              name: 'IC8',
              mode: Mode.RAIL,
              operator: 'Schweizerische Bundesbahnen SBB',
            }),
            headsign: 'Romanshorn',
            from: create(StopCallSchema, {
              dep: 1767000180,
              aimedDep: 1767000000,
              plannedLabel: '5',
              quay: create(QuaySchema, {
                stationId: 'st:8507000',
                stationName: 'Bern',
                label: '7',
                pos: create(CoordSchema, { latE7: 469488000, lonE7: 74391000 }),
              }),
            }),
            intermediate: [
              create(StopCallSchema, {
                dep: 1767001800,
                quay: create(QuaySchema, { stationId: 'st:8500218', stationName: 'Olten' }),
              }),
            ],
            to: create(StopCallSchema, {
              arr: 1767003480,
              aimedArr: 1767003480,
              quay: create(QuaySchema, { stationId: 'st:8503000', stationName: 'Zürich HB', label: '31' }),
            }),
          }),
        },
      }),
      create(LegSchema, {
        kind: {
          case: 'walk',
          value: create(WalkSchema, {
            kind: WalkKind.EGRESS,
            durationS: 120,
            distanceM: 150,
            stepFree: true,
            steps: [create(WalkStepSchema, { text: 'Exit towards Bahnhofplatz', distM: 150 })],
          }),
        },
      }),
    ],
  });
}

describe('UI panels behavioral tests', () => {
  it('handles search autocomplete, keyboard selection, swap, and via stops', async () => {
    const store = new AppStore(null, 'en');
    const container = fakeDoc.createElement('div');
    let routeChanges = 0;

    const mockApi = {
      search: async ({ query }: { query: string }) =>
        create(SearchResponseSchema, {
          results: [
            create(PlaceSchema, {
              id: query.includes('Zür') ? 'st:8503000' : 'st:8507000',
              name: query.includes('Zür') ? 'Zürich HB' : 'Bern',
              detail: 'CH',
              kind: PlaceKind.STATION,
              pos: create(CoordSchema, { latE7: 469488000, lonE7: 74391000 }),
              modes: [Mode.RAIL],
            }),
          ],
        }),
    } as unknown as KanteApi;

    const panel = createSearchPanel({
      container: container as unknown as HTMLElement,
      store,
      api: mockApi,
      debounceMs: 0,
      onRouteChanged: () => routeChanges++,
    });

    const inputs = container.findAll((el) => el.tagName === 'INPUT');
    assert.equal(inputs.length, 2);

    // Type into origin input and pick via Enter key
    inputs[0].focus();
    inputs[0].value = 'Bern';
    inputs[0].dispatch('input');
    await new Promise((r) => setTimeout(r, 10));

    const options = container.findAll((el) => el.getAttribute('role') === 'option');
    assert.equal(options.length, 1);
    assert.ok(options[0].textContent.includes('Bern'));

    inputs[0].dispatch('keydown', { key: 'Enter' });
    assert.equal(store.getState().origin?.name, 'Bern');
    assert.equal(routeChanges, 1);

    // Set destination and swap
    store.setDestination(ZURICH);
    panel.render(store.getState());
    const swapBtn = container.findAll((el) => el.className.includes('swap-btn'))[0];
    swapBtn.click();
    assert.equal(store.getState().origin?.name, 'Zürich HB');
    assert.equal(store.getState().destination?.name, 'Bern');

    // Add via stop
    const addVia = container.findAll((el) => el.className.includes('add-via-btn'))[0];
    addVia.click();
    assert.equal(store.getState().via.length, 1);
    panel.destroy();
  });

  it('renders planner results, expands intermediate stops & walk directions, and triggers actions', () => {
    const store = new AppStore(null, 'en');
    store.setOrigin(BERN);
    store.setDestination(ZURICH);
    const journey = makeSampleJourney();
    store.setPlanResult({
      journeys: [journey],
      walkOnly: null,
      earlier: 'e-1',
      later: 'l-1',
      realtime: true,
    });

    const container = fakeDoc.createElement('div');
    const calls: string[] = [];

    const panel = createPlannerPanel({
      container: container as unknown as HTMLElement,
      store,
      onPlan: (cursor) => calls.push(cursor ? `plan:${cursor.kind}` : 'plan'),
      onRefresh: () => calls.push('refresh'),
      onShare: () => calls.push('share'),
      onOpenBoard: (id) => calls.push(`board:${id}`),
    });

    // Journey is selected by default -> detail + intermediate toggle + walk directions toggle visible
    assert.ok(container.textContent.includes('IC8'));
    assert.ok(container.textContent.includes('Platform 7'));

    // Toggle intermediate stops
    const stopToggle = container.findAll((el) => el.tagName === 'BUTTON' && el.textContent.includes('1 stops'))[0];
    assert.ok(stopToggle);
    stopToggle.click();
    assert.ok(container.textContent.includes('Olten'));

    // Toggle walking directions
    const walkToggle = container.findAll((el) => el.tagName === 'BUTTON' && el.textContent === 'Walking directions')[0];
    assert.ok(walkToggle);
    walkToggle.click();
    assert.ok(container.textContent.includes('Exit towards Bahnhofplatz'));

    // Click Refresh, Save, Share, Earlier, Later
    container.findAll((el) => el.tagName === 'BUTTON' && el.textContent.includes('Update times'))[0].click();
    container.findAll((el) => el.tagName === 'BUTTON' && el.textContent.includes('Save journey'))[0].click();
    container.findAll((el) => el.tagName === 'BUTTON' && el.textContent.includes('Share'))[0].click();
    container.findAll((el) => el.tagName === 'BUTTON' && el.textContent === 'Earlier')[0].click();
    container.findAll((el) => el.tagName === 'BUTTON' && el.textContent === 'Later')[0].click();

    assert.equal(store.getState().savedJourneys.length, 1);
    assert.deepEqual(calls, ['refresh', 'share', 'plan:earlier', 'plan:later']);

    // Filter pill toggles mode and replans
    const tramPill = container.findAll((el) => el.tagName === 'BUTTON' && el.textContent === 'Tram')[0];
    tramPill.click();
    assert.deepEqual(store.getState().options.modes, [Mode.TRAM]);
    panel.destroy();
  });

  it('renders departure board with platform changes and inspects trip stops', () => {
    const store = new AppStore(null, 'en');
    store.setBoardStation(BERN);
    store.setBoardData(
      create(DeparturesResponseSchema, {
        realtime: true,
        quays: [create(QuaySchema, { id: 'q-7', label: '7', sectors: 'A-D' })],
        departures: [
          create(DepartureSchema, {
            tripId: 'trip-ic8',
            serviceDate: '2026-12-29',
            line: create(LineSchema, { name: 'IC8', mode: Mode.RAIL }),
            headsign: 'Romanshorn',
            dep: Math.floor(Date.now() / 1000) + 300,
            aimedDep: Math.floor(Date.now() / 1000) + 180,
            live: true,
            quayId: 'q-7',
            plannedLabel: '5',
          }),
        ],
      }),
    );

    const container = fakeDoc.createElement('div');
    let inspected = '';

    const panel = createBoardPanel({
      container: container as unknown as HTMLElement,
      store,
      api: {} as KanteApi,
      onLoadBoard: () => {},
      onInspectTrip: (id, date) => {
        inspected = `${id}@${date}`;
      },
    });

    assert.ok(container.textContent.includes('Romanshorn'));
    assert.ok(container.textContent.includes('Platform 7 A-D'));
    const changedPlat = container.findAll((el) => el.className.includes('is-changed'));
    assert.equal(changedPlat.length, 1);

    const row = container.findAll((el) => el.className.includes('departure-row'))[0];
    row.click();
    assert.equal(inspected, 'trip-ic8@2026-12-29');

    // Render selected Trip calling pattern and go Back
    store.setSelectedTrip(
      create(TripSchema, {
        tripId: 'trip-ic8',
        headsign: 'Romanshorn',
        line: create(LineSchema, { name: 'IC8', mode: Mode.RAIL }),
        calls: [
          create(StopCallSchema, { dep: 1767000000, quay: create(QuaySchema, { stationName: 'Bern', label: '7' }) }),
          create(StopCallSchema, {
            arr: 1767003600,
            quay: create(QuaySchema, { stationName: 'Zürich HB', label: '31' }),
          }),
        ],
      }),
    );
    panel.render(store.getState());
    assert.ok(container.textContent.includes('Zürich HB'));

    const backBtn = container.findAll((el) => el.tagName === 'BUTTON' && el.textContent.includes('Back'))[0];
    backBtn.click();
    assert.equal(store.getState().selectedTrip, null);
    panel.destroy();
  });

  it('renders saved places/journeys and handles accessible Settings modal focus & Escape close', () => {
    const store = new AppStore(null, 'en');
    store.savePlace(BERN, 'home');
    store.saveJourney(savedJourneyFromJourney(makeSampleJourney(), BERN, ZURICH));
    store.setMeta(create(MetaSchema, { validFrom: '2026-12-01', validTo: '2027-12-10', realtime: { enabled: true } }));

    const savedHost = fakeDoc.createElement('div');
    const modalHost = fakeDoc.createElement('div');
    const actions: string[] = [];

    const savedPanel = createSavedPanel({
      container: savedHost as unknown as HTMLElement,
      store,
      onUsePlace: (p, role) => actions.push(`${role}:${p.name}`),
      onOpenSavedJourney: (j) => actions.push(`open:${j.from.name}`),
      onShareSavedJourney: (j) => actions.push(`share:${j.from.name}`),
    });

    assert.ok(savedHost.textContent.includes('Bern'));
    assert.ok(savedHost.textContent.includes('Home'));
    savedHost.findAll((el) => el.textContent === 'From here')[0].click();
    savedHost.findAll((el) => el.className.includes('saved-journey-btn'))[0].click();
    assert.deepEqual(actions, ['origin:Bern', 'open:Bern']);

    let changedTheme = '';
    let changedLocale = '';
    const modal = createSettingsModal({
      container: modalHost as unknown as HTMLElement,
      store,
      onChangeLocale: (loc) => {
        changedLocale = loc;
      },
      onChangeTheme: (th) => {
        changedTheme = th;
      },
      onResetSettings: () => store.resetSettings(),
    });

    const trigger = fakeDoc.createElement('button');
    trigger.focus();

    store.setSettingsOpen(true);
    modal.render(store.getState());
    const dialog = modalHost.findAll((el) => el.getAttribute('role') === 'dialog')[0];
    assert.equal(dialog.getAttribute('aria-modal'), 'true');
    assert.equal(fakeDoc.activeElement, dialog);

    const selects = modalHost.findAll((el) => el.tagName === 'SELECT');
    selects[0].value = 'dark';
    selects[0].dispatch('change');
    selects[1].value = 'de';
    selects[1].dispatch('change');
    assert.equal(changedTheme, 'dark');
    assert.equal(changedLocale, 'de');

    // Escape closes modal and restores focus to trigger button
    fakeDoc.dispatch('keydown', { key: 'Escape' });
    assert.equal(store.getState().settingsOpen, false);
    assert.equal(fakeDoc.activeElement, trigger);

    savedPanel.destroy();
    modal.destroy();
  });
});
