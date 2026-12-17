// App journey UI tests: trip-reminders (platform/cancel notices & Live Update chip),
// journey-nav (reload restore & openSaved), saved-journeys-ui (bookmark save/delay/remove),
// live-say (screen-reader announcements), journey-copy (offline copy), journey-map (rail
// tunnel refresh), and ski-season switching.
//
//   node --experimental-test-module-mocks tools/test_app_journey.mts
import { Mode } from '../src/kante-api.ts';
import { fromSwiss } from '../src/swiss-time.ts';
import { APP_URL, SRC_URL, assert, eq, finish, group, nothing, testAsync, withMocks } from './test-util.mts';

group('App journey UI');

// ─── Trip reminders (src/app/trip-reminders.ts) ─────────────────────────────
await testAsync('trip-reminders: background platform/cancel notices & Live Update chip', async () => {
  const T = Date.UTC(2026, 11, 10, 5, 0);
  const prefs = { tripNotice: true, alightBuzz: false };
  const stop = (name: string, label: string) => ({ quay: { stationName: name, label } });
  const ride = (line: string, category: string, from: string, plat: string, t0: number, trip: string) => ({
    type: 'ride' as const, t0, t1: t0 + 30 * 60_000,
    s: {
      line: { category, name: line }, from: stop(from, plat), to: stop('Thun', '4'),
      legs: [{ tripId: trip, serviceDate: '2026-12-10', cancelled: false }],
      live: [{} as { trip?: { cancelled?: boolean } }],
    },
  });
  type Ride = ReturnType<typeof ride>;
  const journey = { conn: { t0: T }, dest: { title: 'Thun' }, steps: [] as (Ride | { type: 'walk' })[] };
  const tracking = { track: null as null | { i: number; off?: boolean; arrived?: boolean } };
  const scheduled: { id: number; title: string; body: string }[] = [], cancelled: number[] = [];
  const docL: Record<string, (() => void)[]> = {}, winL: Record<string, (() => void)[]> = {};
  const classes = new Set(['following']);
  const doc = {
    visibilityState: 'visible',
    body: { classList: { contains: (c: string) => classes.has(c) } },
    getElementById: () => null,
    addEventListener: (t: string, fn: () => void) => { (docL[t] ||= []).push(fn); },
  };
  Object.assign(globalThis, {
    window: {
      Capacitor: {
        Plugins: {
          Remind: {
            schedule: (o: { id: number; title: string; body: string }) => { scheduled.push(o); return Promise.resolve(); },
            cancel: (o: { id: number }) => { cancelled.push(o.id); return Promise.resolve(); },
            ongoing: () => Promise.resolve(),
            clearOngoing: () => Promise.resolve(),
          },
        },
      },
    },
    document: doc,
    addEventListener: (t: string, fn: () => void) => { (winL[t] ||= []).push(fn); },
  });

  await withMocks([
    ['settings.ts', { SETTINGS: { prefs: () => prefs, onChange: nothing } }, SRC_URL],
    ['now.ts', { CLOCK: { offset: () => 0 }, nowMs: () => T }, SRC_URL],
    ['store.ts', { jsonKey: () => ({ get: () => ({ leave: null, stops: [] }), set: nothing }) }, SRC_URL],
    ['state.ts', { journey, tracking }],
    ['journey-steps.ts', {
      fmtTime: (t: number) => new Date(t).toISOString().slice(11, 16),
      journeyEnd: () => T + 3600_000, journeyStart: () => T,
      lineLabel: (l: { name: string }) => l.name,
      stopName: (c: { quay?: { stationName?: string } }) => c.quay?.stationName || '',
    }],
    ['line-colors.ts', { categoryMode: (c: string) => (c === 'B' ? 'bus' : 'train') }, SRC_URL],
  ], async () => {
    const rem = await import(new URL('trip-reminders.ts?t1', APP_URL).href);
    rem.start();
    const setVis = (v: boolean) => {
      doc.visibilityState = v ? 'visible' : 'hidden';
      (docL.visibilitychange || []).forEach((f) => f());
    };
    const live = (chg: () => void = nothing) => {
      rem.seeRides();
      chg();
      (winL['app:live-changed'] || []).forEach((f) => f());
    };
    const last = () => scheduled.at(-1)!;
    const s1 = ride('S1', 'S', 'Bern', '49', T + 10 * 60_000, 'ch:s1');
    const bus = ride('8', 'B', 'Thun', 'B', T + 50 * 60_000, 'ch:b8');
    journey.steps = [{ type: 'walk' }, s1, bus];

    live();
    live(() => { s1.s.from.quay.label = '7'; });
    eq(scheduled.length, 0);
    setVis(false);
    live();
    eq(scheduled.length, 0);
    live(() => { s1.s.from.quay.label = ''; });
    eq(scheduled.length, 0);
    live(() => { s1.s.from.quay.label = '12'; });
    eq([scheduled.length, last().id, last().title], [1, 950, 'Platform changed']);
    eq(last().body, 'The S1 at 05:10 from Bern leaves from Platform 12, not 7.');

    live();
    eq(scheduled.length, 1);
    live(() => { bus.s.live[0].trip = { cancelled: true }; });
    eq([scheduled.length, last().title], [2, 'Ride cancelled']);
    eq(
      last().body,
      'The S1 at 05:10 from Bern leaves from Platform 12, not 7. The 8 at 05:50 from Thun is cancelled. Open the app for another way.',
    );

    live(() => { s1.s.from.quay.label = '13'; });
    eq([scheduled.length, last().title], [3, 'Ride cancelled']);
    assert(/Platform 13, not 12\. The 8 at 05:50 from Thun is cancelled/.test(last().body), 'cancel stays');

    live(() => { bus.s.live[0].trip = {}; });
    eq([scheduled.length, last().title, last().body], [4, 'Platform changed', 'The S1 at 05:10 from Bern leaves from Platform 13, not 12.']);

    setVis(true);
    setVis(false);
    live(() => { bus.s.from.quay.label = 'C'; });
    eq([scheduled.length, last().body], [5, 'The 8 at 05:50 from Thun leaves from Bay C, not B.']);

    tracking.track = { i: 2 };
    live(() => { s1.s.from.quay.label = '14'; });
    eq(scheduled.length, 5);

    tracking.track = null;
    s1.t0 = T - 60_000;
    live(() => { s1.s.live[0].trip = { cancelled: true }; });
    assert(scheduled.length === 6 && /The S1 at 04:59 from Bern is cancelled/.test(last().body), 'due 1m ago cancelled');

    s1.s.live[0].trip = {};
    s1.t0 = T - 3 * 60_000;
    live(() => { s1.s.from.quay.label = '15'; });
    eq(scheduled.length, 6);

    s1.t0 = T + 10 * 60_000;
    prefs.tripNotice = false;
    live(() => { s1.s.from.quay.label = '16'; });
    eq(scheduled.length, 6);

    prefs.tripNotice = true;
    classes.delete('following');
    live(() => { s1.s.from.quay.label = '17'; });
    eq(scheduled.length, 6);

    classes.add('following');
    setVis(true);
    assert(cancelled.includes(950), 'cleared in sight');

    setVis(false);
    const s2 = ride('S2', 'S', 'Bern', '3', T + 20 * 60_000, 'ch:s2');
    journey.steps = [{ type: 'walk' }, s2];
    live(() => { s2.s.from.quay.label = '5'; });
    eq([scheduled.length, last().body], [7, 'The S2 at 05:20 from Bern leaves from Platform 5, not 3.']);
    assert(!/S1|The 8/.test(last().body), 'new journey');

    setVis(true);
    setVis(false);
    live(() => { s2.s.from.quay.label = '6'; });
    const bef = scheduled.length;
    s2.t0 = T - 3 * 60_000;
    const s3 = ride('S3', 'S', 'Bern', '9', T + 30 * 60_000, 'ch:s3');
    journey.steps = [{ type: 'walk' }, s2, s3];
    live();
    live(() => { s3.s.from.quay.label = '10'; });
    eq([scheduled.length, last().body], [bef + 1, 'The S3 at 05:30 from Bern leaves from Platform 10, not 9.']);

    const a = ride('S1', 'S', 'Bern', '49', T + 4 * 60_000, 'ch:c1');
    const b = ride('8', 'B', 'Thun', 'B', T + 50 * 60_000, 'ch:c2');
    journey.steps = [{ type: 'walk' }, a, b];
    for (const [at, want] of [
      [T, '4 min'], [T + 4 * 60_000 + 10_000, '30 min'], [T + 34 * 60_000 + 30_000, '16 min'],
      [T + 50 * 60_000 - 20_000, 'Now'], [T - 70 * 60_000, '05:04'], [T + 60 * 60_000 + 30_000, '20 min'],
      [T + 81 * 60_000, ''],
    ] as const) eq(rem.chipText(at), want);
    tracking.track = { i: 2, arrived: true };
    eq(rem.chipText(T), '');
    tracking.track = null;
    a.s.legs[0].cancelled = true;
    eq([rem.chipText(T), rem.chipText(T + 34 * 60_000 + 30_000)], ['', '16 min']);
  });
});

// ─── Journey restore & saved-journeys UI ────────────────────────────────────
await testAsync('journey-nav: reload restore, follow expiry & openSaved races', async () => {
  const marker = { remove: nothing }, toasts: string[] = [];
  let shown: object | null = null, seq = 0, taken = true, followed = 0, tripEnd = Date.now() + 3600_000, options = 2;
  const calls = { showOptions: 0, startFollowing: 0 };
  interface FakeLayer { open: boolean; at: number; opens: number; reopen?: (p: { d?: unknown }) => boolean }
  const layers: Record<string, FakeLayer> = {};
  const openLayer = (name: string) => {
    const l = (layers[name] ??= { open: false, at: 0, opens: 0 });
    l.opens++;
    if (!l.open) l.at = ++seq;
    l.open = true;
  };
  const top = () => Object.keys(layers).filter((k) => layers[k].open).sort((a, b) => layers[b].at - layers[a].at)[0] ?? null;

  await withMocks([
    ['layers.ts', {
      LAYERS: {
        top,
        kind: (name: string, spec: { reopen?: (p: { d?: unknown }) => boolean }) => {
          const l: FakeLayer = (layers[name] = { open: false, at: 0, opens: 0, reopen: spec.reopen });
          return { open: () => openLayer(name), closed: () => { l.open = false; }, close: () => { l.open = false; }, isOpen: () => l.open };
        },
      },
    }, SRC_URL],
    ['toast.ts', { showToast: (m: string) => toasts.push(m) }, SRC_URL],
    ['engine.ts', { KANTE: {} }, SRC_URL],
    ['engine-journey.ts', { ridesOf: () => '' }, SRC_URL],
    ['map.ts', { map: {} }],
    ['search.ts', { destMarker: marker, startMarker: marker }],
    ['location.ts', { userLngLat: null, whenLocated: () => Promise.resolve() }],
    ['trip-ends.ts', {
      chooseTrip: () => { if (taken) openLayer('plan'); return taken; },
      setField: nothing, setFollowing: nothing, setPlanOpen: nothing, showDestinationJourney: nothing,
    }],
    ['routing.ts', { endJourney: nothing }],
    ['journey-actions.ts', {
      overview: nothing, shownJourney: () => shown,
      startFollowing: () => { followed++; calls.startFollowing++; },
    }],
    ['journey-steps.ts', { journeyEnd: () => tripEnd }],
    ['sheet-content.ts', {
      chosenOnboard: () => null, optionCount: () => options,
      showOptions: () => { calls.showOptions++; }, showPicked: nothing,
    }],
    ['journey-copy.ts', { copyGone: nothing, copyLoaded: nothing, reopening: nothing }],
    ['state.ts', { journey: { options: null }, searchState: {}, ownEnds: () => ({}) }],
  ], async () => {
    const nav = await import(new URL('journey-nav.ts?t2', APP_URL).href);
    const d = { rides: 'x' };
    assert(layers.trip.reopen!({ d }) === true, 'reopen accepted');
    layers.trip.open = true;
    eq(nav.restoring(), d);
    layers.trip.open = false;
    eq(nav.restoring(), undefined);

    layers.trip.open = layers.follow.open = true;
    layers.trip.reopen!({ d });
    nav.restoreDropped();
    assert(!layers.trip.open && !layers.follow.open && toasts.length === 0, 'restoreDropped');

    layers.trip.open = true;
    eq(nav.restoring(), undefined);
    layers.follow.open = true;
    nav.restoreDropped();
    assert(layers.trip.open && layers.follow.open, 'no pending leaves open');
    layers.trip.open = layers.follow.open = false;

    layers.follow.reopen!({ d });
    layers.follow.open = true;
    eq(nav.restoring(), d);
    nav.restoreDropped();

    layers.trip.reopen!({ d });
    layers.trip.open = true;
    nav.restored(false);
    assert(toasts.length === 1 && /isn’t offered any more/.test(toasts[0]) && !layers.trip.open, 'restored(false) toasts');
    nav.restored(false);
    eq(toasts.length, 1);

    layers.follow.reopen!({ d });
    layers.follow.open = true;
    nav.restored(true);
    assert(followed === 1 && layers.follow.open, 'refollow');

    tripEnd = Date.now() - 2 * 3600_000;
    layers.follow.reopen!({ d });
    nav.restored(true);
    assert(followed === 1 && !layers.follow.open, 'expired follow');
    tripEnd = Date.now() + 3600_000;
    calls.startFollowing = 0;

    const saved = {
      from: { title: 'Bern', lngLat: [7.44, 46.95] }, to: { title: 'Thun', lngLat: [7.63, 46.75] },
      mode: 'dep', at: 1e9, rides: 'ic|1', description: 'x',
    };
    layers.trip.open = true;
    nav.openSaved(saved);
    assert(!layers.trip.open && !!nav.restoring() && nav.restoring()!.rides !== 'ic|1', 'openSaved');

    (globalThis as { location?: object }).location = { href: 'https://example.ch/' };
    nav.planClosed();
    shown = saved;
    const opens = layers.trip.opens;
    nav.restored(true);
    assert(
      nav.restoring() === undefined && !layers.trip.open && layers.trip.opens === opens
        && !layers.plan.open && calls.showOptions === 0 && calls.startFollowing === 0,
      'Back cancels openSaved',
    );

    nav.openSaved(saved);
    nav.restored(true);
    assert(layers.trip.open && toasts.length === 1, 'opened over list');

    layers.trip.open = false;
    options = 1;
    nav.openSaved(saved);
    nav.restored(true);
    options = 2;
    assert(!layers.trip.open && toasts.length === 1, 'single option');

    nav.openSaved(saved);
    openLayer('time');
    nav.restored(true);
    assert(!layers.trip.open && top() === 'time', 'layer above kept');

    layers.time.open = layers.trip.open = false;
    shown = null;
    nav.openSaved(saved);
    nav.restored(false);
    assert(toasts.length === 2 && !layers.trip.open, 'saved gone toast');

    taken = false;
    nav.openSaved(saved);
    taken = true;
    nav.restored(false);
    assert(nav.restoring() === undefined && toasts.length === 2, 'refused openSaved');
  });
});

await testAsync('saved-journeys-ui: bookmark saving, removal, cap, expiry & delay extension', async () => {
  const T0 = Date.UTC(2026, 11, 13, 7), MIN = 60_000, HOUR = 60 * MIN, MAX = 2;
  let now = T0, start = T0, end = T0 + HOUR, shown: Record<string, unknown> | null = null;
  type Entry = { id: string; j: { rides: string }; dep: number; arr: number };
  let saved: Entry[] = [];
  const toasts: string[] = [], extended: [string, number][] = [];
  const BERN = { title: 'Bern', lngLat: [7.44, 46.95] };
  const quay = { stationId: 'st:8507000', stationName: 'Bern', pos: { lonE7: 74390000, latE7: 469500000 } };
  const ride = {
    type: 'ride', t0: T0 + 10 * MIN, depLL: [7.4391, 46.949] as number[] | undefined,
    s: { from: { quay, planned: T0 + 8 * MIN } },
  };
  const journey = { conn: {}, steps: [{ type: 'walk' }, ride], sharedBySender: null as object | null };
  interface FakeButton {
    on: boolean; removed: boolean; tap(): void; isConnected: boolean;
    classList: { toggle(c: string, on: boolean): void; contains(c: string): boolean };
    setAttribute(): void; remove(): void;
  }

  await withMocks([
    ['saved-journeys.ts', {
      MAX_JOURNEYS: MAX,
      SAVED_JOURNEYS: {
        KEY: { onChange: nothing },
        gone: (e: { arr: number }, at: number) => e.arr + 7200 <= at / 1000,
        find: (j: { rides: string }) => saved.find((e) => e.j.rides === j.rides) ?? null,
        add: (j: { rides: string }, dep: number, arr: number) => saved.length < MAX && !!saved.push({ id: j.rides, j, dep, arr }),
        remove: (id: string) => { saved = saved.filter((e) => e.id !== id); return true; },
        extend: (id: string, arr: number) => {
          extended.push([id, arr]);
          saved.find((e) => e.id === id)!.arr = arr;
          return true;
        },
        count: () => saved.length, list: () => saved,
      },
    }, SRC_URL],
    ['toast.ts', { showToast: (m: string) => toasts.push(m) }, SRC_URL],
    ['now.ts', { nowMs: () => now }, SRC_URL],
    ['state.ts', { journey, searchState: {} }],
    ['journey-actions.ts', { shownJourney: () => shown, journeyDescription: () => '07:00 · IC 8\nwalk 10 min' }],
    ['journey-steps.ts', {
      dayLabel: () => 'Today', journeyStart: () => start, journeyEnd: () => end,
      fmtTime: (ms: number) => new Date(ms).toISOString().slice(11, 16),
      stopName: (c: { quay?: { stationName?: string } }) => c.quay?.stationName || '',
      planMs: (c: { planned: number }, w: string) => (w === 'dep' ? c.planned : null),
    }],
    ['sheet.ts', {
      kIcon: nothing,
      kBtn: (_c: string, _l: string, onClick: () => void): FakeButton => {
        const b: FakeButton = {
          on: false, removed: false, tap: onClick, isConnected: true,
          classList: { toggle: (_: string, on: boolean) => { b.on = on; }, contains: () => b.on },
          setAttribute: nothing, remove: () => { b.removed = true; },
        };
        return b;
      },
    }],
    ['search.ts', { inputs: {}, list: {} }],
    ['search-pins.ts', { onTap: nothing, render: nothing }],
    ['search-history-ui.ts', { head: nothing, listRow: nothing }],
    ['saved-places-ui.ts', { settingRole: () => null }],
    ['journey-nav.ts', { openSaved: nothing }],
  ], async () => {
    const ui = await import(new URL('saved-journeys-ui.ts?t3', APP_URL).href);
    type SavedEntry = Entry & {
      j: { from: { title: string; lngLat: number[]; kanteId?: string }; at: number; description: string; options?: unknown };
    };
    const keep = (s: object): SavedEntry => {
      saved = [];
      toasts.length = 0;
      shown = { rides: 'ic|1', to: { title: 'Thun' }, options: { walk: 2 }, ...s };
      ui.saveButton()!.tap();
      return saved[0] as SavedEntry;
    };
    const AT = T0 / 1000 - 600;

    let k = keep({ from: { title: 'Your location', lngLat: [7.43, 46.94] }, mode: 'dep', at: AT });
    assert(
      k.j.from.title === 'Bern' && k.j.from.lngLat.join() === '7.4391,46.949' && k.j.from.kanteId === 'st:8507000'
        && k.dep === (T0 + 10 * MIN) / 1000 && k.arr === (T0 + HOUR) / 1000 && k.j.at === (T0 + 8 * MIN) / 1000 - 60
        && k.j.description === '07:10 · IC 8\nwalk 10 min' && k.j.options === undefined,
      'from Your location',
    );
    ride.depLL = undefined;
    quay.stationId = 'ch:1:sloid:7000';
    k = keep({ from: { title: 'Map centre', lngLat: [7.43, 46.94] }, mode: 'arr', at: AT });
    assert(k.j.from.title === 'Bern' && k.j.from.lngLat.join() === '7.439,46.95' && !('kanteId' in k.j.from) && k.j.at === AT, 'from Map centre');
    ride.depLL = [7.4391, 46.949];
    quay.stationId = 'st:8507000';
    journey.sharedBySender = { walk: 2 };
    k = keep({ from: BERN, mode: 'dep', at: AT });
    assert(k.j.from === BERN && k.j.at === AT && k.dep === T0 / 1000 && k.j.description.startsWith('07:00 ') && !!k.j.options, 'named start');
    journey.sharedBySender = null;

    saved = [];
    toasts.length = 0;
    let b = ui.saveButton()!;
    assert(!b.on, 'empty');
    b.tap();
    assert(saved.length === 1 && b.on && /^Journey saved/.test(toasts[0]), 'saved');
    b.tap();
    assert(saved.length === 0 && !b.on && toasts.length === 1, 'removed');
    b.tap();
    saved = [];
    b.tap();
    assert(saved.length === 0 && !b.on && toasts.length === 2, 'removed meanwhile');
    saved = [{ id: 'a', j: { rides: 'a' }, dep: 0, arr: 0 }, { id: 'b', j: { rides: 'b' }, dep: 0, arr: 0 }];
    b.tap();
    assert(saved.length === MAX && !b.on && /up to 2 journeys/.test(toasts[2]), 'full');
    saved = [];
    now = T0 + 3 * HOUR;
    b.tap();
    assert(b.removed && saved.length === 0 && /is over/.test(toasts[3]), 'over');
    now = T0;
    b = ui.saveButton()!;
    b.tap();
    end += 5 * MIN;
    ui.refreshSave();
    assert(extended.length === 1 && extended[0][1] === (T0 + 65 * MIN) / 1000 && b.on, 'extended');
    ui.refreshSave();
    eq(extended.length, 1);
  });
});

// ─── live-say, journey-copy, journey-map rails & ski-season ─────────────────
await testAsync('live-say, journey-copy, journey-map rail tunnels & skiSeason', async () => {
  // live-say
  let now = 1_000_000_000_000;
  const said: string[] = [], journeyLs = { list: false };
  interface FakeStop { dep: number; late: number; plat: string }
  interface FakeRide {
    type: 'ride'; line: { category: string; label: string }; from: FakeStop;
    legs: { cancelled?: boolean }[]; live: { trip?: { cancelled?: boolean } }[];
  }
  (globalThis as Record<string, unknown>).document = { hidden: false };
  await withMocks([
    ['journey-steps.ts', {
      isRide: (p: { type: string }) => p.type === 'ride',
      liveMs: (c: FakeStop) => c.dep + c.late * 60000, lateMin: (c: FakeStop) => c.late,
      lineLabel: (l: { label: string }) => l.label, modeOf: (cat: string) => cat,
      fmtTime: (ms: number) => new Date(ms).toISOString().slice(11, 16),
    }],
    ['live-vehicles.ts', { platformOf: (c: FakeStop) => c.plat, platformWord: () => 'Platform' }],
    ['state.ts', { journey: journeyLs }],
    ['announce.ts', { announce: (t: string) => said.push(t) }, SRC_URL],
    ['now.ts', { nowMs: () => now }, SRC_URL],
  ], async () => {
    const LS = await import(new URL('live-say.ts?t4', APP_URL).href);
    const r = (category: string, label: string, inMin: number, plat: string): FakeRide => ({
      type: 'ride', line: { category, label }, from: { dep: now + inMin * 60000, late: 0, plat }, legs: [{}], live: [{}],
    });
    const tram = r('tram', '7', 10, 'B'), train = r('train', 'S44', 40, '1');
    const conn = { parts: [{ type: 'walk' }, tram, { type: 'walk' }, train] }, none = () => false;
    const poll = (chg: () => void, canc: (s: object) => boolean | null = none) => {
      said.length = 0;
      LS.seeLive(conn);
      chg();
      LS.sayLiveChanges(conn, canc);
      return said.join(' ');
    };
    const dep3 = new Date(tram.from.dep + 180000).toISOString().slice(11, 16);
    eq(poll(nothing), '');
    eq(poll(() => { tram.from.late = 1; }), '');
    eq(poll(() => { tram.from.late = 3; }), `Tram 7 is 3 min late, leaves at ${dep3}.`);
    eq(poll(nothing), '');
    eq(poll(() => { tram.from.late = 4; }), '');
    assert(/Tram 7 is 6 min late/.test(poll(() => { tram.from.late = 6; })), 'late 6m');
    assert(/Tram 7 is on time again/.test(poll(() => { tram.from.late = 0; })), 'on time again');
    eq(poll(() => { train.from.plat = '3'; }), 'S44 now leaves from platform 3.');
    eq(poll(nothing), '');
    eq(poll(nothing, (s) => s === train), 'S44 is cancelled.');
    eq(poll(nothing, (s) => s === train), '');
    train.live[0].trip = { cancelled: true };
    eq(poll(nothing, (s) => (s === train ? null : false)), '');
    eq(poll(nothing, (s) => s === train), '');
    LS.seeLive({ parts: [r('bus', '3', 5, 'A')] });
    eq(poll(nothing, (s) => s === train), '');
    train.live[0].trip = {};
    eq(poll(nothing), '');
    eq(poll(() => { train.from.plat = '–'; }), '');
    eq(poll(() => { train.from.plat = '3'; }), '');
    eq(poll(() => { train.from.plat = '5'; }), 'S44 now leaves from platform 5.');
    now = tram.from.dep + 15 * 60000;
    eq(poll(() => { tram.from.late = 9; }), '');
    journeyLs.list = true;
    eq(poll(() => { train.from.plat = '4'; }, (s) => s === train), '');
    journeyLs.list = false;
    const oth = { parts: [r('bus', '12', 5, 'C')] };
    said.length = 0;
    LS.seeLive(oth);
    (oth.parts[0] as FakeRide).from.late = 2;
    LS.sayLiveChanges(oth, none);
    assert(said.join(' ').startsWith('Bus 12 is 2 min late'), 'other journey');
  });

  // journey-copy
  const T = Date.now();
  let stored: unknown = null;
  const journeyJc = { dest: null as null | { title: string }, conn: null as null | object, steps: [] as object[] };
  const docL: Record<string, (() => void)[]> = {}, winL: Record<string, (() => void)[]> = {};
  const docJc = { visibilityState: 'visible', addEventListener: (t: string, fn: () => void) => { (docL[t] ||= []).push(fn); } };
  Object.assign(globalThis, { document: docJc, addEventListener: (t: string, fn: () => void) => { (winL[t] ||= []).push(fn); } });
  await withMocks([
    ['store.ts', { jsonKey: () => ({ get: () => stored, set: (v: unknown) => { stored = v; } }) }, SRC_URL],
    ['now.ts', { nowMs: () => T }, SRC_URL],
    ['line-colors.ts', { categoryMode: () => 'train' }, SRC_URL],
    ['live-vehicles.ts', { cap: (s: string) => s, platformOf: (c: { plat: string }) => c.plat, platformWord: () => 'Platform' }],
    ['journey-steps.ts', {
      fmtTime: (t: number) => new Date(t).toISOString().slice(11, 16), journeyEnd: () => T + 3600_000,
      lineLabel: (l: { name: string }) => l.name, stopName: (c: { name: string }) => c.name,
    }],
    ['state.ts', { journey: journeyJc }],
  ], async () => {
    const JC = await import(new URL('journey-copy.ts?t5', APP_URL).href);
    JC.start();
    const ride = (plat: string) => ({
      type: 'ride', t0: T, t1: T + 1800_000,
      s: { line: { name: 'S1', category: 'S' }, from: { name: 'Bern', plat }, to: { name: 'Thun', plat: '2' } },
    });
    const setVis = (v: 'visible' | 'hidden') => {
      docJc.visibilityState = v;
      (docL.visibilitychange || []).forEach((f) => f());
    };
    const fire = (t: string) => (winL[t] || []).forEach((f) => f());
    Object.assign(journeyJc, { dest: { title: 'Thun' }, conn: {}, steps: [ride('49')] });
    setVis('hidden');
    eq((stored as { rides: { fromAt: string }[] }).rides[0].fromAt, 'Platform 49');
    Object.assign(journeyJc, { dest: null, conn: null, steps: [] });
    JC.reopening('Thun');
    fire('pagehide');
    setVis('hidden');
    assert(!!stored, 'stays on hide');
    journeyJc.dest = { title: 'Thun' };
    eq([JC.copyFor('Thun')?.rides[0].fromAt, JC.copyFor('Bern')], ['Platform 49', null]);
    Object.assign(journeyJc, { conn: {}, steps: [ride('7')] });
    setVis('visible');
    fire('app:live-changed');
    eq(JC.copyFor('Thun')?.rides[0].fromAt, 'Platform 49');
    setVis('hidden');
    journeyJc.steps = [ride('12')];
    fire('app:live-changed');
    eq(JC.copyFor('Thun')?.rides[0].fromAt, 'Platform 12');
    JC.copyLoaded();
    eq(JC.copyFor('Thun'), null);
    JC.reopening('Thun');
    JC.copyGone();
    assert(stored === null && JC.copyFor('Thun') === null, 'cleared');
    journeyJc.steps = [ride('3')];
    setVis('hidden');
    assert(!!stored && JC.copyFor('Thun') === null, 'fresh trip not shown');
  });

  // journey-map rail tunnel refresh
  const edge = 8531 / 16384 * 360 - 180;
  const path: LngLat[] = [[edge - 0.001, 46.95], [edge, 46.95], [edge + 0.001, 46.95]];
  const journeyRailParts = new WeakMap<LngLat[], { under: boolean }[]>();
  const feature = { properties: { kind: 'ride' } }, events = new Map<string, (e?: unknown) => void>();
  let scheduled: (() => void) | undefined, writes = 0, reads = 0, moving = true;
  Object.assign(globalThis, {
    document: { getElementById: () => ({}) },
    window: { setTimeout: (fn: () => void) => { scheduled = fn; return 1; } },
  });
  const rail = (tunnel: boolean, coords: LngLat[]) => ({
    properties: { class: 'rail', brunnel: tunnel ? 'tunnel' : '' },
    geometry: { type: 'LineString', coordinates: coords },
  });
  const tile = (key: string, feats: ReturnType<typeof rail>[], z = 14) => ({
    tileID: { canonical: { key, z, x: (key === 'first' ? 8530 : 8531) >> (14 - z), y: 5766 >> (14 - z) } },
    querySourceFeatures(out: ReturnType<typeof rail>[]) { reads++; out.push(...feats); },
  });
  const tiles = [tile('first', [rail(false, path.slice(0, 2))])];
  const map = {
    on: (e: string, fn: () => void) => events.set(e, fn),
    getZoom: () => 16, isMoving: () => moving,
    style: {
      tileManagers: { 'base_v1.0.0': { getRenderableIds: () => tiles.map((_, i) => i), getTileByID: (i: number) => tiles[i] } },
      projection: {},
    },
    getBounds: () => ({ getWest: () => 7.43, getEast: () => 7.45, getSouth: () => 46.94, getNorth: () => 46.96 }),
    getSource: () => ({ setData: () => writes++ }),
    querySourceFeatures: () => tiles.flatMap((t) => { const out: ReturnType<typeof rail>[] = []; t.querySourceFeatures(out); return out; }),
  };
  await withMocks([
    ['map.ts', { map }],
    ['state.ts', { journey: { steps: [{ type: 'ride', path, stops: [], s: { legs: [{ line: { mode: Mode.TRAM } }] } }] } }],
    ['journey-steps.ts', { journeyRailParts, stepFeatures: () => [feature] }],
    ['settings.ts', { SETTINGS: { prefs: () => ({ stations3dMap: true }), onChange: () => 0 } }, SRC_URL],
  ], async () => {
    const { setRoute } = await import(new URL('journey-map.ts?t6', APP_URL).href);
    const flush = () => { const fn = scheduled; scheduled = undefined; fn?.(); };
    setRoute([feature]);
    flush();
    eq(writes, 1);
    tiles.push(tile('next', [rail(true, path.slice(1))]));
    events.get('sourcedata')!({ sourceId: 'base_v1.0.0', tile: tiles[1] });
    flush();
    assert(journeyRailParts.get(path)?.some((p) => p.under) && writes === 2, 'tunnel picked up while moving');
    moving = false;
    events.get('moveend')!();
    flush();
    assert(reads === 2 && writes === 2, 'settled no-op');
    tiles.push(tile('parent', [], 13));
    events.get('sourcedata')!({ sourceId: 'base_v1.0.0', tile: tiles[2] });
    flush();
    assert(reads === 3 && writes === 2, 'parent tile no redraw');
  });

  // ski-season
  await withMocks([
    ['sheet-content.ts', { connEnd: nothing, rideCancelled: nothing }],
    ['sheet.ts', { chainIcon: nothing, kBadge: nothing }],
    ['journey-steps.ts', { liveMs: nothing }],
  ], async () => {
    const { skiSeason } = await import(new URL('extensions/journey-rows.ts?t7', SRC_URL).href);
    const { askedAt } = await import(new URL('extensions/ski/route.ts?t7', SRC_URL).href);
    for (const [iso, want] of [
      ['2026-11-30T12:00:00Z', false], ['2026-12-01T12:00:00Z', true],
      ['2026-04-30T12:00:00Z', true], ['2026-05-01T12:00:00Z', false],
      ['2027-01-15T12:00:00Z', true], ['2026-08-15T12:00:00Z', false],
      ['2026-11-30T23:30:00Z', true], ['2026-04-30T22:30:00Z', false],
    ] as const) eq(skiSeason(Date.parse(iso)), want, iso);
    const seasonOf = (q: { date: string; time: string }, n: number) => skiSeason(askedAt(q, n));
    for (const [q, n, want] of [
      [{ date: '', time: '' }, fromSwiss('2026-04-30', '23:59') + 30_000, true],
      [{ date: '2026-04-30', time: '23:59' }, fromSwiss('2026-04-30', '10:00'), true],
      [{ date: '2026-11-30', time: '23:59' }, fromSwiss('2026-11-30', '10:00'), false],
      [{ date: '', time: '' }, fromSwiss('2026-11-30', '23:59') + 30_000, false],
      [{ date: '2026-12-01', time: '08:00' }, fromSwiss('2026-11-30', '10:00'), true],
      [{ date: '2026-04-01', time: '08:00' }, fromSwiss('2026-05-02', '10:00'), false],
    ] as const) eq(seasonOf(q, n), want);
  });
});

finish('app_journey');
