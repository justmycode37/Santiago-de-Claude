// The new look's journey (?look=13): its place beside the app's own sheet, heights, the way on the map, a line's colour, the calendar file, its styles.
//   node --experimental-test-module-mocks apps/web/tests/test_look_trip.mts
import fs from 'node:fs';
import path from 'node:path';
import { lineColorOf } from '../src/line-colors.ts';
import { needsFrame, resumable } from '../src/resume.ts';
import { calendarFile, fold } from '../src/shell/trip-calendar.ts';
import { tripHeights } from '../src/shell/trip-heights.ts';
import { nextWay } from '../src/shell/trip-next.ts';
import { TRIP } from '../src/shell/trip-seam.ts';
import {
  ROOT,
  SRC_URL,
  WEB,
  anyProxy,
  assert,
  deepEq,
  eq,
  fakeEl,
  finish,
  flat,
  group,
  loadMod,
  test,
  testAsync,
  tick,
  withGlobals,
  withMocks,
  type MockSpec,
} from './test-util.mts';
const read = (f: string) => fs.readFileSync(path.join(ROOT, f), 'utf8');
const source = (f: string) => fs.readFileSync(path.join(WEB, f), 'utf8'); // (the web app's own: src/…)
const all = (dir: string): string[] =>
  fs
    .readdirSync(path.join(WEB, dir), { withFileTypes: true })
    .flatMap((e) => (e.isDirectory() ? all(`${dir}/${e.name}`) : e.name.endsWith('.ts') ? [`${dir}/${e.name}`] : []));

group('Beside the app');
test('without the switch nothing of it is there: the seam is empty, and only the shell loads the page', () => {
  eq(TRIP.look, null);
  const own = /from '(?:\.\.?\/)+(?:shell\/)?trip(?:-foot|-calendar|-heights)?\.ts'/;
  deepEq(
    all('src').filter((f) => !f.startsWith('src/shell/') && own.test(source(f))),
    [],
  );
});

group('The sheet');
test('it stops half way and at the top; followed, half way is the lowest', () => {
  const p = { full: 71, mid: 500, low: 760 };
  deepEq(tripHeights(p, 874, false), { full: 71, mid: 444, low: 760 });
  deepEq(tripHeights(p, 874, true), { full: 71, mid: 444, low: 444 });
  // A short screen: the step still shows, and there is always something to pull
  deepEq(tripHeights({ full: 60, mid: 100, low: 200 }, 360, true), { full: 60, mid: 120, low: 120 });
  assert(tripHeights({ full: 60, mid: 70, low: 80 }, 200, true).low >= 120, 'clear of the top');
});

group('On the map');
test('a line without a colour of its own is petrol in the new look, and only there', () => {
  deepEq([lineColorOf('x', ['1'], 'calm').bg, lineColorOf('x', ['1'], 'calm').dline], ['#176B87', '#65B5CE']);
  eq(lineColorOf('x', ['1'], 'sbb').bg, '#EB0000');
  assert(read('apps/web/src/app/journey-steps.ts').includes("lookIs13() ? 'calm' :"), 'only with the switch');
});

group('The trip on one line');
/** Everything the given files import, as stand-ins, but for the modules of `real` and what `own` says. */
function standIns(files: string[], real: string[], own: Record<string, Record<string, unknown>>): MockSpec[] {
  const names = new Map<string, Record<string, unknown>>();
  for (const f of files)
    for (const [, list, from] of source(f).matchAll(/^import \{([^}]*)\} from '(\.[^']*)';/gm)) {
      const at = path.posix.join(path.posix.dirname(f), from).replace(/^src\//, '');
      if (real.includes(at)) continue;
      const m = names.get(at) ?? names.set(at, {}).get(at)!;
      for (const n of list
        .split(',')
        .map((x) => x.trim())
        .filter((x) => x && !x.startsWith('type ')))
        m[n.split(' as ')[0]] = anyProxy();
    }
  return [...names].map(([at, m]) => [at, { ...m, ...own[at] }, SRC_URL]);
}
await testAsync(
  'the arrival is red only where the last ride is forecast late, not where our own walk to the door takes a minute more',
  async () => {
    const MIN = 60000,
      els = new Map<string, ReturnType<typeof fakeEl>>(),
      el = (id: string) => els.get(id) ?? els.set(id, fakeEl()).get(id)!;
    const journey = { conn: null as object | null, steps: [] as object[], via: null };
    const doc = {
      getElementById: el,
      body: { classList: fakeEl().classList },
      documentElement: { dataset: { look: '13' }, style: {} },
      createElement: () => fakeEl(),
      addEventListener() {},
      querySelector: () => null,
    };
    const mocks = standIns(
      ['src/app/pill.ts', 'src/app/journey-steps.ts'],
      [
        'app/journey-steps.ts',
        'app/journey-notes.ts',
        'said.ts',
        'util.ts',
        'geo.ts',
        'line-colors.ts',
        'swiss-time.ts',
        'shared-journey.ts',
        'kante-api.ts',
      ],
      {
        'app/state.ts': { journey },
        'shell/trip-seam.ts': { TRIP: { look: {} } },
      },
    );
    await withGlobals(
      {
        document: doc,
        window: globalThis,
        addEventListener() {},
        matchMedia: () => ({ matches: false, addEventListener() {} }),
      },
      () =>
        withMocks(mocks, async () => {
          const { updatePillTimes } = await loadMod('pill.ts'),
            red = () => el('jArr').classList.contains('late');
          /** Planned to be there at 9:52 and at the door at 9:56; `lateS`: the train's forecast; `walk`: the minutes of our own way. */
          const show = (walk: number, live: boolean, lateS: number, plan = 0) => {
            const aimed = Date.UTC(2026, 11, 28, 8, 52) / 1000,
              arr = aimed + lateS,
              there = arr * 1000 + walk * MIN;
            journey.conn = { t0: aimed * 1000 - 60 * MIN, t1: (aimed + plan) * 1000 + 4 * MIN };
            journey.steps = [
              { type: 'ride', t0: 0, t1: arr * 1000, s: { to: { arr, aimedArr: aimed, live } } },
              { type: 'walk', final: true, t0: arr * 1000, t1: there },
              { type: 'arrive', time: there },
            ];
            updatePillTimes();
            return red();
          };
          eq(show(5, false, 0), false, 'the walk is a minute longer on our own paths');
          eq(show(5, true, 0), false, 'on time by a forecast');
          eq(show(4, true, 180), true, 'three minutes late by a forecast');
          eq(show(4, true, 180, 180), true, 'late already as it was planned');
          eq(show(4, true, -120), false, 'early');
        }),
    );
  },
);

group('The foot');
await testAsync('a button stays from the press to its click, which a finger sends later than a mouse', async () => {
  const on = new Map<string, () => void>(),
    listen = (t: string, f: () => void) => void on.set(t, f);
  const el = (cls = '') =>
    fakeEl({ classList: { contains: (c: string) => cls.split(' ').includes(c), add() {}, replace() {} } });
  const jFoot = fakeEl({
    addEventListener: listen,
    contains: () => false,
    replaceChildren: (...x: unknown[]) => void (jFoot.children = x.filter(Boolean) as typeof jFoot.children),
  });
  Object.defineProperty(jFoot, 'lastElementChild', { get: () => jFoot.children.at(-1) });
  Object.defineProperty(jFoot, 'firstElementChild', { get: () => jFoot.children[0] });
  const journey = { conn: { parts: [] }, list: false, overview: true, query: {} };
  let version = 1;
  const mocks = standIns(['src/shell/trip-foot.ts'], [], {
    'app/journey-map.ts': { jFoot },
    'app/state.ts': { journey },
    'app/sheet.ts': { h: (_t: string, cls: string) => el(cls), kBtn: (cls: string) => el(cls), kIcon: () => el() },
    'app/journey-actions.ts': { ticketLink: () => null, fareRow: () => ({ row: el(), form: el() }) },
    'app/saved-places-ui.ts': { saveButton: () => el(), refreshSave() {} },
    'app/sheet-content.ts': { canJoin: () => false },
    'app/location.ts': { gpsOn: () => false },
    'engine.ts': { KANTE: { has: () => false } },
    'pricing-history.ts': { PRICING_HISTORY: { keeping: () => false, onChange() {} } },
    'extensions/slots.ts': {
      SLOTS: {
        get version() {
          return version;
        },
      },
    },
  });
  await withGlobals({ document: { activeElement: null }, addEventListener: listen }, () =>
    withMocks(mocks, async () => {
      const foot = await loadMod('trip-foot.ts', new URL('shell/', SRC_URL)),
        draw = () => foot.drawFoot({ following: false, trouble: false, arrived: false }),
        row = () => jFoot.children.at(-1),
        wait = (ms: number) => new Promise((r) => setTimeout(r, ms));
      foot.startFoot(draw);
      draw();
      const first = row();
      eq(jFoot.children.length, 2, 'the fare stands before the buttons');
      draw();
      assert(row() === first, 'nothing new: the same buttons');
      on.get('pointerdown')!();
      version++; // (something new comes while it is pressed)
      on.get('pointerup')!();
      await wait(50);
      assert(row() === first, 'still there for the click');
      on.get('click')!();
      await wait(20);
      assert(row() !== first, 'drawn anew after it');
      // A finger that slides off sends no click
      const second = row();
      on.get('pointerdown')!();
      version++;
      on.get('pointercancel')!();
      await wait(350);
      assert(row() !== second, 'drawn anew without a click');
    }),
  );
});

group('In the place of a train that does not run');
test('the first journey after it; else the last before it; what is there too late comes last', () => {
  const way = (start: number, end = start + 80, runs = true) => ({ start, end, runs }),
    at = (...a: Parameters<typeof nextWay>) => nextWay(...a)?.start ?? null;
  const list = [way(50), way(20), way(28), way(33, 97, false), way(40, 120, false), way(5)];
  eq(at(list, 33, 10), 50, 'not the one before it, though that still runs');
  eq(at(list.slice(1), 33, 10), 28, 'none after it: the last before');
  eq(at(list, 33, 10, 110), 28, 'the one after it is there too late');
  eq(at(list, 33, 10, 60), 50, 'all too late: as without a time');
  eq(at(list, 33, 60), null, 'all have left');
});

group('Signs');
test('"Platform 3 A–C" is never broken: the guide shows it in one piece, and only in the new look', () => {
  const css = read('apps/web/styles/trip.css'),
    line = read('apps/web/src/app/live-line.ts');
  eq(/\.trip-sign \{[^}]*white-space: nowrap/.test(css), true);
  const looks = flat(line)
    .split('; ')
    .filter((l) => l.includes('TRIP.look') && l.includes('steer(') && /boardingSign\(|\bsign\b/.test(l));
  eq(looks.length > 0 && looks.every((l) => l.includes('whole(')), true);
});

group('A followed journey and the pages');
await testAsync(
  'another page and Escape leave a followed journey running; one that is only open closes, and its page is on show',
  async () => {
    const classes = new Set<string>(),
      body = {
        matches: (list: string) =>
          list.split(',').some((one) => {
            const [has, not] = one.split(':not(');
            return classes.has(has.slice(1)) && !classes.has((not ?? '').replace(/[.)]/g, ''));
          }),
      };
    await withGlobals(
      {
        document: { body },
        innerWidth: 1440,
        addEventListener() {},
        location: new URL('https://example.org/'),
        history: { state: null, pushState() {}, replaceState() {}, go() {} },
      },
      async () => {
        const { LAYERS } = await import('../src/layers.ts'),
          pages = await import('../src/shell/pages.ts'),
          { escapes } = pages;
        let ended = 0;
        const plan = LAYERS.kind('plan', {
            close: () => {
              ended++;
              classes.clear();
            },
          }),
          follow = LAYERS.kind('follow', {
            close: () => {
              ended++;
            },
          });
        const away = LAYERS.kind('trip-away', { close: () => classes.delete('trip-away') }),
          begin = () => {
            plan.open();
            classes.add('plan-open').add('journey-mode');
          };
        pages.startPages();
        pages.stepsAside(() => follow.isOpen() && (away.open(), classes.add('trip-away'), true));
        const busy = () => pages.isBusy(body as unknown as Element, LAYERS.top(), 'desktop');
        // merely open, with Explore's mark set under it
        pages.go('explore');
        begin();
        eq(busy(), true);
        pages.go('map');
        deepEq(
          [ended, plan.isOpen(), pages.currentPage(), LAYERS.top(), busy()],
          [1, false, 'map', 'page', false],
          'the map is on show and nothing unseen is left',
        );
        begin();
        pages.go('map');
        deepEq([ended, pages.currentPage(), LAYERS.top()], [2, 'map', 'page'], 'the page it was opened from');
        // followed
        begin();
        follow.open();
        eq(escapes(LAYERS.top()), false, 'Escape');
        for (const p of ['now', 'explore', 'map', 'now'] as const) {
          pages.go(p);
          deepEq(
            [ended, follow.isOpen(), pages.currentPage(), LAYERS.top(), busy()],
            [2, true, p, p === 'now' ? 'trip-away' : 'page', false],
            p,
          );
        }
        eq(escapes(LAYERS.top()), true, 'back to the journey');
        away.close();
        deepEq([ended, LAYERS.top(), busy()], [2, 'follow', true]);
        eq(escapes(null) || !escapes('place'), false);
      },
    );
  },
);

group('Back from a followed journey, and another one planned');
await testAsync(
  'Back leaves a followed journey running, the next Back leaves the site, and from the strip it is as before',
  async () => {
    const entries: { layers: unknown }[] = [{ layers: undefined }],
      heard: ((e: object) => void)[] = [],
      left = { site: false };
    let i = 0;
    const history = {
      get state() {
        return entries[i].layers === undefined ? null : entries[i];
      },
      replaceState: (s: { layers: unknown }) => {
        entries[i] = s;
      },
      pushState: (s: { layers: unknown }) => {
        entries.splice(++i, Infinity, s);
      },
      go: (n: number) => {
        if (i + n < 0 || i + n >= entries.length) return void (left.site = true);
        i += n;
        queueMicrotask(() => heard.forEach((fn) => fn({ state: entries[i] })));
      },
    };
    const win = {
      history,
      location: new URL('https://example.org/'),
      addEventListener: (k: string, fn: (e: object) => void) => {
        if (k === 'popstate') heard.push(fn);
      },
      window: globalThis,
    };
    await withGlobals(win, async () => {
      const { LAYERS } = (await import(new URL('layers.ts?back', SRC_URL).href)) as typeof import('../src/layers.ts');
      let ended = 0;
      const kinds = ['plan', 'trip'].map((k) => LAYERS.kind(k, { close() {} })),
        page = LAYERS.kind('page', { close() {} });
      const away = LAYERS.kind('trip-away', { close() {}, first: (d) => d === 'back' });
      const follow = LAYERS.kind('follow', {
        close: () => {
          ended++;
        },
        back: () => (away.open({ d: 'back' }), true),
      });
      const back = async () => {
        history.go(-1);
        await tick(5);
      };
      LAYERS.start();
      for (const l of [...kinds, follow]) l.open(), await tick(5);
      for (const round of [1, 2]) {
        eq(i, 3, 'the journey in front, a step for each layer');
        await back();
        deepEq([ended, follow.isOpen(), LAYERS.top(), i], [0, true, 'trip-away', 0], `Back ${round}`);
        history.go(1);
        await tick(10);
        deepEq([ended, LAYERS.top(), i], [0, 'trip-away', 0], 'Forward finds the steps from before, and stays');
        page.open();
        await tick(5);
        await back();
        deepEq([ended, LAYERS.top(), i, left.site], [0, 'trip-away', 0, false], 'from another page');
        if (round === 1) away.close(), await tick(5);
      }
      await back();
      deepEq([ended, left.site], [0, true], 'no circle');
    });
  },
);
await testAsync('an address opened meanwhile: beside the followed journey, not at all, or instead of it', async () => {
  const entries: { layers: unknown }[] = [{ layers: undefined }],
    heard: ((e: object) => void)[] = [],
    on = globalThis as unknown as { location: URL };
  let i = 0;
  const history = {
    get state() {
      return entries[i].layers === undefined ? null : entries[i];
    },
    replaceState: (s: { layers: unknown }) => {
      entries[i] = s;
    },
    pushState: (s: { layers: unknown }) => {
      entries.splice(++i, Infinity, s);
    },
    go: (n: number) => {
      i += n;
      queueMicrotask(() => heard.forEach((fn) => fn({ state: entries[i] })));
    },
  };
  await withGlobals(
    {
      history,
      location: new URL('https://example.org/'),
      addEventListener: (k: string, fn: (e: object) => void) => {
        if (k === 'popstate') heard.push(fn);
      },
      window: globalThis,
    },
    async () => {
      const { LAYERS } = (await import(
        new URL('layers.ts?address', SRC_URL).href
      )) as typeof import('../src/layers.ts');
      let how: 'beside' | 'kept' | null = 'kept',
        ended = 0;
      const plan = LAYERS.kind('plan', { close() {} }),
        follow = LAYERS.kind('follow', {
          close: () => {
            ended++;
          },
          address: () => how,
        }),
        other = LAYERS.kind('other', { close() {}, reopen: () => true });
      LAYERS.readAddress(0, (url) => (url.hash === '#other' ? [{ k: 'other', part: { h: 'other' } }] : []));
      LAYERS.start();
      for (const l of [plan, follow]) l.open(), await tick(5);
      const now = () => [ended, follow.isOpen(), other.isOpen(), i];
      /** As the browser does with a link: a step of its own, without a state. */
      const link = async () => {
        entries.splice(++i, Infinity, { layers: undefined });
        on.location = new URL('https://example.org/#other');
        heard.forEach((fn) => fn({ state: null }));
        await tick(5);
      };
      await link();
      deepEq(now(), [0, true, false, 2], 'kept: the step of the link is gone again');
      LAYERS.replaceAddress('#other');
      await tick(5);
      deepEq(now(), [0, true, false, 2], 'kept');
      how = 'beside';
      LAYERS.replaceAddress('#other');
      await tick(5);
      deepEq(now(), [0, true, true, 3], 'beside');
      other.close();
      await tick(5);
      how = null;
      await link();
      deepEq(now().slice(0, 3), [1, false, true], 'instead');
    },
  );
});
await testAsync(
  'another journey asks before it ends the one that is followed: no changes nothing, and there it is not asked',
  async () => {
    const doc = {
      getElementById: () => fakeEl(),
      querySelector: () => null,
      querySelectorAll: () => [],
      body: fakeEl(),
      head: fakeEl(),
      documentElement: fakeEl({ dataset: {} }),
      createElement: () => fakeEl(),
      addEventListener() {},
      activeElement: null,
    };
    const journey = { dest: { title: 'A', lngLat: [7, 47] } as object | null, via: null, query: {}, join: null },
      asked: string[] = [],
      planned: object[] = [],
      tracking = { track: null as object | null };
    let says = false,
      keeps = () => true;
    const seam = { TRIP: { look: { keeps: () => keeps() } } },
      own = {
        'app/state.ts': { journey, tracking, searchState: {}, searchPage: {}, placeView: {}, sheet: {} },
        'shell/trip-seam.ts': seam,
      };
    const globals = {
      document: doc,
      window: globalThis,
      HTMLElement: class {},
      addEventListener() {},
      matchMedia: () => ({ matches: false, addEventListener() {} }),
      confirm: (q: string) => (asked.push(q), says),
    };
    await withGlobals(globals, async () => {
      await withMocks(
        standIns(['src/shell/trip.ts'], [], {
          ...own,
          'app/trip-ends.ts': {
            setFollowing: () => {
              doc.body.classList.remove('following');
            },
          },
          'layers.ts': { LAYERS: { kind: anyProxy, of: anyProxy, top: () => null, onChange() {} } },
        }),
        async () => {
          const look = seam.TRIP.look;
          (await loadMod('trip.ts', new URL('shell/', SRC_URL))).start();
          keeps = seam.TRIP.look.keeps;
          seam.TRIP.look = look;
          eq(keeps(), false, 'none is followed');
          const follow = (says_: boolean, arrived = false) => {
            doc.body.classList.add('following');
            [says, tracking.track] = [says_, { arrived }];
            return [keeps(), doc.body.classList.contains('following'), asked.splice(0).length];
          };
          deepEq(
            [follow(false), follow(true), follow(false, true)],
            [
              [true, true, 1],
              [false, false, 1],
              [false, false, 0],
            ],
            'kept, ended, arrived',
          );
        },
      );
    });
    keeps = () => true;
    await withGlobals(globals, () =>
      withMocks(
        standIns(['src/app/trip-ends.ts'], [], {
          ...own,
          'app/pill.ts': {
            startJourney: (r: object) => {
              planned.push(r);
            },
          },
        }),
        async () => {
          const ends = await loadMod('trip-ends.ts'),
            was = JSON.stringify(journey),
            b = { title: 'B', lngLat: [8, 47] },
            c = { title: 'C', lngLat: [9, 46] };
          deepEq(
            [ends.showDestinationJourney(b), ends.setStart(b), ends.chooseTrip(b, c), ends.startHere()],
            [false, false, false, false],
          );
          deepEq([JSON.stringify(journey), planned.length], [was, 0], 'nothing has changed');
        },
      ),
    );
  },
);

await testAsync(
  'a place or a kind of place opened while a journey is followed does not end it; one that is only open ends',
  async () => {
    const doc = {
      getElementById: () => fakeEl(),
      querySelector: () => null,
      querySelectorAll: () => [],
      body: fakeEl(),
      documentElement: fakeEl({ dataset: {} }),
      createElement: () => fakeEl(),
      addEventListener() {},
      activeElement: null,
    };
    const list = { places: [], field: 'Cafés', text: '' };
    await withGlobals(
      {
        document: doc,
        window: globalThis,
        HTMLElement: class {},
        innerWidth: 1440,
        innerHeight: 900,
        addEventListener() {},
        matchMedia: () => ({ matches: false, addEventListener() {} }),
      },
      async () => {
        for (const [file, open] of [
          ['place-sheet.ts', (m) => m.showResults(list)],
          ['categories.ts', (m) => m.enterCategory({ key: 'cafe', label: 'Cafés', icon: { color: '', svg: '' } })],
        ] as [string, (m: Record<string, (x: object) => void>) => void][]) {
          let ended = 0,
            isFollowed = true;
          const own = {
            'app/state.ts': { journey: { dest: { title: 'A' } }, searchState: {}, placeView: {}, sheet: {} },
            'app/routing.ts': {
              endJourney: () => {
                ended++;
              },
            },
            'app/search-places.ts': {
              loadPlaces: () => new Promise(() => {}),
              searchPlacesOnline: () => new Promise(() => {}),
            },
            'shell/trip-seam.ts': { TRIP: { look: { goesOn: () => isFollowed } } },
          };
          await withMocks(standIns([`src/app/${file}`], [], own), async () => {
            const m = await loadMod(file);
            open(m);
            eq(ended, 0, `${file}: followed`);
            isFollowed = false;
            open(m);
            eq(ended, 1, `${file}: only open`);
          });
        }
      },
    );
  },
);
test('what the Android app opens again: the followed journey, wherever it was opened from and whatever page was on show', () => {
  const kept = (...ks: string[]) =>
    resumable(ks.map((k) => ({ k, id: k })))
      .map((l) => l.k)
      .join(' ');
  deepEq(
    [
      kept('page', 'plan', 'trip', 'follow'),
      kept('page', 'explore-idea', 'plan', 'trip', 'follow', 'trip-away', 'page'),
      kept('plan', 'trip', 'follow', 'trip-away', 'page', 'explore-list', 'settings'),
    ],
    ['plan trip follow', 'plan trip follow', 'plan trip follow'],
  );
  eq(
    kept('page', 'plan', 'trip-map', 'trip', 'journey-map', 'follow', 'trip-away'),
    'plan trip follow',
    'followed from the map',
  );
  deepEq(
    [
      kept('home', 'plan', 'trip', 'step', 'journey-sheet'),
      kept('page', 'settings', 'language'),
      kept('popup', 'settings'),
      kept('page'),
      kept(),
    ],
    ['home plan trip', 'settings language', '', '', ''],
  );
  eq(
    /RESUME_KEY\.set/.test(read('apps/web/src/main.ts')) &&
      /const out = resumable\(/.test(read('apps/web/src/main.ts')),
    true,
  );
});

group('Reloaded, and asked once');
/** An element that knows its text and what is in it. */
interface El {
  cls: string;
  hidden?: boolean;
  readonly text: string;
  [k: string]: unknown;
}
function make(_tag: string, cls: string | null, ...kids: unknown[]): El {
  let inside = kids.flat();
  const el: El = {
    ...fakeEl(),
    cls: cls ?? '',
    prepend() {},
    after() {},
    replaceChildren: (...k: unknown[]) => {
      inside = k;
    },
    get text(): string {
      return inside.map((k) => (typeof k === 'string' ? k : ((k as El | null)?.text ?? ''))).join('|');
    },
  };
  return el;
}
const pageOf13 = () => {
  const classes = new Set<string>(),
    made: El[] = [],
    where = make('div', 'look-strip'),
    kinds: Record<string, { close(): void; reopen(p: object): boolean }> = {};
  const has = (list: string) => list.split(',').some((c) => classes.has(c.trim().slice(1)));
  const body = {
    matches: has,
    append() {},
    classList: {
      contains: (c: string) => classes.has(c),
      add: (c: string) => classes.add(c),
      remove: (c: string) => classes.delete(c),
      toggle: (c: string, on: boolean) => (on ? classes.add(c) : classes.delete(c)),
    },
  };
  const document = {
    body,
    head: fakeEl(),
    documentElement: fakeEl({ dataset: {}, toggleAttribute() {} }),
    getElementById: () => fakeEl(),
    querySelector: (q: string) => (q === '.look-strip' ? where : null),
    querySelectorAll: () => [],
    createElement: () => fakeEl(),
    addEventListener() {},
    activeElement: null,
  };
  const Observer = class {
    observe() {}
  };
  const globals = {
    document,
    window: globalThis,
    HTMLElement: class {},
    Element: class {},
    MutationObserver: Observer,
    ResizeObserver: Observer,
    addEventListener() {},
    innerWidth: 402,
    innerHeight: 874,
    matchMedia: () => ({ matches: false, addEventListener() {} }),
  };
  const h = (tag: string, cls: string | null, ...kids: unknown[]) => {
    const el = make(tag, cls, ...kids);
    made.push(el);
    return el;
  };
  const own = {
    'layers.ts': {
      LAYERS: {
        kind: (k: string, o: (typeof kinds)[string]) => (
          (kinds[k] = o), { isOpen: () => false, open() {}, close() {} }
        ),
        of: () => ({ isOpen: () => false }),
        top: () => null,
        onChange() {},
      },
    },
    'shell/pages.ts': {
      BUSY: '.none',
      currentPage: () => 'now',
      currentSize: () => 'phone',
      onPage() {},
      go() {},
      stepsAside() {},
    },
  };
  return { classes, made, where, kinds, globals, h, own };
};
await testAsync(
  'reloaded with the list over the map it is over the map again, though the plan comes a moment later',
  async () => {
    const { classes, kinds, globals, own } = pageOf13(),
      sheetPage: { draw?: () => boolean } = {};
    await withGlobals(globals, () =>
      withMocks(
        standIns(['src/shell/search-trip.ts'], [], {
          ...own,
          'app/sheet-content.ts': { sheetPage },
          'app/journey-nav.ts': { planLayer: { isOpen: () => true } },
          'app/state.ts': { journey: { list: true }, searchState: {}, sheet: {} },
        }),
        async () => {
          const m = await loadMod('search-trip.ts', new URL('shell/', SRC_URL));
          m.start(fakeEl());
          eq(kinds['trip-map'].reopen({}), true);
          classes.add('plan-open');
          deepEq([sheetPage.draw!(), m.tripShown()], [false, false], 'the page is not in front of it');
          kinds['trip-map'].close();
          eq(m.tripShown(), true, 'Back is the page');
        },
      ),
    );
  },
);
await testAsync(
  'reloaded out of sight, a followed journey shows in the strip while it is looked for, and what went wrong',
  async () => {
    const { made, where, kinds, globals, h, own } = pageOf13(),
      sheet = { msg: '' },
      seam = { TRIP: { look: null as null | { body(el: object): void } } };
    let isFollowed = true;
    await withGlobals(globals, () =>
      withMocks(
        standIns(['src/shell/trip.ts'], [], {
          ...own,
          'app/sheet.ts': {
            h,
            kBtn: (cls: string, _l: unknown, _r: unknown, ...kids: unknown[]) => h('button', cls, ...kids),
            nameSpan: (t: string) => h('bdi', null, t),
          },
          'app/state.ts': { journey: { conn: null, dest: { title: 'Bern' } }, sheet, tracking: {} },
          'app/journey-nav.ts': { followLayer: { isOpen: () => isFollowed }, planLayer: { isOpen: () => true } },
          'shell/trip-seam.ts': seam,
        }),
        async () => {
          (await loadMod('trip.ts?away', new URL('shell/', SRC_URL))).start();
          const strip = made.find((el) => el.cls.includes('trip-strip'))!,
            now = () => [strip.hidden, where.hidden, made.find((el) => el.cls === 'look-strip-go')!.text];
          eq(kinds['trip-away'].reopen({}), true);
          deepEq(now(), [false, true, 'Finding a connection…|Bern'], 'instead of "Where to?"');
          sheet.msg = 'Journeys unavailable right now.';
          seam.TRIP.look!.body(fakeEl());
          deepEq(now(), [false, true, 'Journeys unavailable right now.|Bern']);
          isFollowed = false;
          seam.TRIP.look!.body(fakeEl());
          deepEq(now().slice(0, 2), [true, false], 'not found any more');
        },
      ),
    );
  },
);
test('a tab with layers of the frame waits for it; any other opens at once', () => {
  const state = (...ks: string[]) => ({ layers: { pos: 1, floor: 0, layers: ks.map((k) => ({ k, id: k })) } });
  deepEq([state('plan', 'trip-map'), state('plan', 'trip', 'follow', 'trip-away'), state('page')].map(needsFrame), [
    true,
    true,
    true,
  ]);
  deepEq([state('plan', 'trip', 'follow'), state(), null, {}, { layers: 1 }].map(needsFrame), [
    false,
    false,
    false,
    false,
    false,
  ]);
  assert(
    /needsFrame\(history\.state\) \? void frame\.then\(openLayers\) : openLayers\(\)/.test(
      read('apps/web/src/main.ts'),
    ),
  );
});
await testAsync(
  '"no" to ending the followed journey is the last word: from Explore, a kept journey and a ski day',
  async () => {
    let planned = 0;
    const showDestinationJourney = () => {
      planned++;
      return true;
    };
    await withGlobals(pageOf13().globals, async () => {
      await withMocks(
        standIns(['src/explore/open.ts'], [], {
          'app/trip-ends.ts': { startHere: () => false, showDestinationJourney },
        }),
        async () => {
          (await loadMod('open.ts', new URL('explore/', SRC_URL))).plan(
            { kind: 'trip', name: 'A', at: [7, 47], id: 'a' },
            { hikes: [], trips: [] },
          );
        },
      );
      await withMocks(
        standIns(['src/app/journey-nav.ts'], [], {
          'app/trip-ends.ts': { chooseTrip: showDestinationJourney },
          'shell/trip-seam.ts': { TRIP: { look: { keeps: () => true } } },
        }),
        async () => {
          eq((await loadMod('journey-nav.ts')).openSaved({ from: {}, to: {}, rides: '' }), false, 'says so');
        },
      );
    });
    eq(planned, 0);
    assert(
      /if \(!\(j \? openSaved\(s\) : setStart\(from\) && showDestinationJourney\([^;]*\)\)\) return;/.test(
        flat(read('apps/web/src/extensions/ski/day-sheet.ts')),
      ),
      'ski day',
    );
  },
);

group('In the calendar');
test('one entry in UTC with its text made safe; long lines go on after a space and no character is cut', () => {
  const file = calendarFile({
    title: 'Bern → Zürich; HB, 1',
    start: Date.UTC(2026, 11, 28, 8, 33),
    end: Date.UTC(2026, 11, 28, 9, 57),
    place: 'Bern',
    notes: `a\nb\\c ${'ü'.repeat(80)}`,
    url: 'https://x.test/#r=1',
    id: '1@santiago',
    made: 0,
  });
  assert(file.includes('DTSTART:20261228T083300Z\r\nDTEND:20261228T095700Z\r\n'), 'times');
  assert(file.includes('SUMMARY:Bern → Zürich\\; HB\\, 1\r\n'), 'title');
  assert(file.includes('DESCRIPTION:a\\nb\\\\c '), 'notes');
  for (const l of file.split('\r\n')) assert(new TextEncoder().encode(l).length <= 75, l);
  eq(fold('ü'.repeat(80)).replace(/\r\n /g, ''), 'ü'.repeat(80));
});

group('The styles');
/** A rule's selectors, parted at the commas outside brackets. */
function parts(sel: string) {
  const out = [''];
  let depth = 0;
  for (const c of sel)
    (depth += c === '(' ? 1 : c === ')' ? -1 : 0), c === ',' && !depth ? out.push('') : (out[out.length - 1] += c);
  return out;
}
test('trip.css: every rule belongs to the look, colours come from shell.css', () => {
  const css = read('apps/web/styles/trip.css')
    .replace(/\/\*[\s\S]*?\*\//g, '')
    .replace(/url\("[^"]*"\)/g, 'url()');
  for (const [, sel] of css.matchAll(/(?:^|[{}])\s*([^{}@]+)\{/g))
    for (const one of parts(sel)) assert(one.trim().startsWith(':root[data-look]'), one.trim());
  const plain = [...css.matchAll(/#[0-9a-f]{3,8}\b(?=[^{}]*[;}])/gi)]
    .map((m) => m[0].toUpperCase())
    .filter((c) => !['#FFFFFF', '#000'].includes(c));
  deepEq(plain, [], 'colours of its own');
});
test('each new text is in all three languages', () => {
  const texts = [
    'Show on the map',
    'Back',
    'Start journey',
    'Starts at {1}',
    'Next at {1}',
    'Other journeys',
    'Find another way',
    'Add to calendar',
    'Recenter',
    'Stop following',
    'Show full journey',
    'You have arrived',
    'Join this trip',
    'More journey options',
  ];
  for (const l of ['de', 'fr', 'it']) {
    const d = JSON.parse(read(`shared/i18n/${l}.json`)) as Record<string, string>;
    deepEq(
      texts.filter((t) => !d[t]),
      [],
      l,
    );
  }
});
finish('look_trip');
