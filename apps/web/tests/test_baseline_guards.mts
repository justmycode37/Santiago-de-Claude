// Characterization guards for baseline web contracts before simplification:
// cross-app source contracts, storage/migration contracts, service worker caching/routing,
// sign localization (signloc.ts), and engine walk conversion (engine-walk.ts).
//
//   node --experimental-test-module-mocks apps/web/tests/test_baseline_guards.mts

import fs from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import path from 'node:path';
import vm from 'node:vm';
import { create, type MessageInitShape } from '@bufbuild/protobuf';
import { withColours } from '../../../tools/shared.mts';
import { WalkSchema } from '../src/gen/kante/v1/engine_pb.js';
import { CoverKind, DoorKind, WalkKind, WalkStepKind, coord, pathOf, type Walk } from '../src/kante-api.ts';
import { LINE_COLOR_DATA } from '../src/line-color-data.ts';
import { MAP_LAYERS } from '../src/map-layers.ts';
import { PRICING_HISTORY, keepTripsWhen } from '../src/pricing-history.ts';
import { resetKeys, textKey, useBackend } from '../src/store.ts';
import {
  APP_URL,
  ROOT,
  SRC_URL,
  WEB,
  anyProxy,
  assert,
  deepEq,
  defer,
  east,
  eq,
  fakeEl,
  finish,
  group,
  loadMod,
  memStorage,
  near,
  nothing,
  settle,
  stubExports,
  test,
  testAsync,
  withGlobals,
  withMocks,
} from './test-util.mts';

const readRepo = (rel: string) => fs.readFileSync(path.join(ROOT, rel), 'utf8');
const stub = (names: string[], extra?: Record<string, unknown>) => stubExports(names, extra, anyProxy());

/**
 * Extracts a top-level `const` / `export const` initializer from a TS source file after stripping
 * TypeScript types, with zero external parser dependencies, and evaluates it (with any named
 * same-file `const` prerequisites) in an isolated `vm` context.
 */
function extractSourceConst(rel: string, name: string, deps: readonly string[] = []): unknown {
  const code = stripTypeScriptTypes(readRepo(rel));

  const readDecl = (ident: string): string => {
    const re = new RegExp(`(?:^|\\n)(?:export\\s+)?const\\s+${ident}\\b\\s*=`, 'g');
    const m = re.exec(code);
    if (!m) throw new Error(`${rel} declares top-level const ${ident}`);
    let i = m.index + m[0].length;
    let depth = 0;
    let regexAllowed = true;
    const isRegexPrev = (ch: string) => '=(,[{:;!?&|^~+-*%<>'.includes(ch);

    while (i < code.length) {
      const ch = code[i];
      const next = code[i + 1];
      if (ch === '/' && next === '/') {
        i += 2;
        while (i < code.length && code[i] !== '\n') i++;
        continue;
      }
      if (ch === '/' && next === '*') {
        i += 2;
        while (i < code.length && !(code[i] === '*' && code[i + 1] === '/')) i++;
        i += 2;
        continue;
      }
      if (ch === "'" || ch === '"') {
        const quote = ch;
        i++;
        while (i < code.length && code[i] !== quote) {
          if (code[i] === '\\') i++;
          i++;
        }
        i++;
        regexAllowed = false;
        continue;
      }
      if (ch === '`') {
        i++;
        while (i < code.length && code[i] !== '`') {
          if (code[i] === '\\') i++;
          i++;
        }
        i++;
        regexAllowed = false;
        continue;
      }
      if (ch === '/' && regexAllowed) {
        i++;
        let inClass = false;
        while (i < code.length && (inClass || code[i] !== '/')) {
          if (code[i] === '\\') i++;
          else if (code[i] === '[') inClass = true;
          else if (code[i] === ']') inClass = false;
          i++;
        }
        i++;
        while (i < code.length && /[a-z]/i.test(code[i])) i++;
        regexAllowed = false;
        continue;
      }
      if (ch === '(' || ch === '[' || ch === '{') {
        depth++;
        regexAllowed = true;
        i++;
        continue;
      }
      if (ch === ')' || ch === ']' || ch === '}') {
        depth--;
        regexAllowed = false;
        i++;
        continue;
      }
      if (depth === 0 && (ch === ';' || ch === ',')) break;
      if (!/\s/.test(ch)) {
        if (/[A-Za-z0-9_$]/.test(ch)) {
          const start = i;
          while (i < code.length && /[A-Za-z0-9_$]/.test(code[i])) i++;
          const word = code.slice(start, i);
          regexAllowed = /^(return|case|throw|in|of|typeof|void|delete|new|else)$/.test(word);
          continue;
        }
        regexAllowed = isRegexPrev(ch);
      }
      i++;
    }
    assert(depth === 0 && i < code.length, `${rel} const ${ident} has balanced initializer`);
    return `const ${ident} = ${code.slice(m.index + m[0].length, i).trim()};`;
  };

  const script = `${[...deps, name].map(readDecl).join('\n')}\n${name}`;
  return vm.runInNewContext(script, {}, { filename: rel, timeout: 10_000 });
}

// ============================================================================
// 1. Cross-app source contracts
// ============================================================================
group('Cross-app source contracts');

test('shell.css exposes all 10 --l-* color tokens in light and dark :root[data-look] blocks', () => {
  const css = fs.readFileSync(path.join(WEB, 'styles/shell.css'), 'utf8');
  const lightBlock = /:root\[data-look\] \{([^}]*)\}/.exec(css)?.[1] ?? '';
  const darkBlock = /:root\[data-look\]\[data-theme="dark"\] \{([^}]*)\}/.exec(css)?.[1] ?? '';
  assert(lightBlock.length > 0, 'light :root[data-look] block present');
  assert(darkBlock.length > 0, 'dark :root[data-look][data-theme="dark"] block present');

  const tokens = [
    ['accent', 'accent'],
    ['onAccent', 'on-accent'],
    ['page', 'ground'],
    ['sheet', 'page'],
    ['tile', 'tile'],
    ['line', 'line'],
    ['chosen', 'chosen'],
    ['ink', 'ink'],
    ['alert', 'alert'],
    ['warn', 'warn'],
  ] as const;

  for (const [, token] of tokens) {
    const re = new RegExp(`--l-${token}: #([0-9A-F]{6});`, 'i');
    assert(re.test(lightBlock), `light block has --l-${token}: #RRGGBB;`);
    assert(re.test(darkBlock), `dark block has --l-${token}: #RRGGBB;`);
  }

  // Exact tools/shared.mts withColours() contract against a synthetic Palette.swift stub.
  const swiftStub = tokens
    .map(([name]) => `    static let ${name} = Color(light: 0x010203, dark: 0x040506)`)
    .join('\n');
  const updated = withColours(swiftStub, css);
  for (const [name, token] of tokens) {
    const light = new RegExp(`--l-${token}: #([0-9A-F]{6});`, 'i').exec(lightBlock)![1].toUpperCase();
    const dark = new RegExp(`--l-${token}: #([0-9A-F]{6});`, 'i').exec(darkBlock)![1].toUpperCase();
    assert(
      updated.includes(`static let ${name} = Color(light: 0x${light}, dark: 0x${dark})`),
      `withColours updated ${name} from --l-${token}`,
    );
  }
});

test('line-color-data.ts exports LINE_COLOR_DATA and matches iOS JSON slice contract', () => {
  const operators = Object.keys(LINE_COLOR_DATA);
  assert(operators.length > 50, `expected >50 operators, got ${operators.length}`);
  assert(LINE_COLOR_DATA['schweizerische bundesbahnen sbb']?.IC1 === 'DD3327', 'SBB IC1 color present');
  assert(LINE_COLOR_DATA['postauto ag']?.['*'] === 'FFCC00', 'PostAuto wildcard color present');
  for (const op of operators) {
    const lines = Object.entries(LINE_COLOR_DATA[op]);
    assert(lines.length > 0, `operator "${op}" has at least one line`);
    for (const [, spec] of lines) {
      assert(/^[0-9A-F]{6}(?: [0-9A-F]{6})?(?:@|$)/.test(spec), `valid color spec for ${op}: ${spec}`);
    }
  }

  // Exact extraction used by apps/ios/scripts/build-journey-data.mjs.
  const src = readRepo('apps/web/src/line-color-data.ts');
  const start = src.indexOf('= {', src.indexOf('export const LINE_COLOR_DATA')) + 2;
  const end = src.lastIndexOf('};') + 1;
  assert(start > 2 && end > start, 'LINE_COLOR_DATA JSON bounds found');
  const parsed = JSON.parse(src.slice(start, end).replace(/,(\s*})/g, '$1')) as Record<string, Record<string, string>>;
  deepEq(parsed, LINE_COLOR_DATA, 'iOS JSON slice matches runtime LINE_COLOR_DATA');
});

await testAsync(
  'places.ts, translate.ts, map-layers.ts & events/index.ts satisfy Android/iOS source contracts',
  async () => {
    // places.ts: CATEGORIES (top-level source constant and runtime module export)
    const categories = extractSourceConst('apps/web/src/places.ts', 'CATEGORIES', ['TOWN_RE']) as {
      label: string;
      words: string[];
      tags: string[];
      names?: RegExp;
    }[];
    assert(Array.isArray(categories) && categories.length >= 30, 'places.ts CATEGORIES has >=30 entries');
    assert(
      categories.every((c) => c.label && c.words.length > 0 && c.tags.length > 0),
      'every category has label, words and tags',
    );
    assert(
      categories.some((c) => c.label === 'Pharmacies' && c.tags.includes('amenity:pharmacy')),
      'Pharmacies category present',
    );
    assert(
      categories.some((c) => c.names && typeof c.names.source === 'string'),
      'Town halls category retains names RegExp (via top-level source const)',
    );
    const placesMod = (await loadMod('places.ts', SRC_URL)) as { CATEGORIES: typeof categories };
    assert(
      placesMod.CATEGORIES.some((c) => c.names instanceof RegExp),
      'exported CATEGORIES retains names RegExp',
    );
    eq(
      placesMod.CATEGORIES.map((c) => c.label),
      categories.map((c) => c.label),
      'exported CATEGORIES matches source constant',
    );

    // translate.ts: top-level LANGS constant
    const langs = extractSourceConst('apps/web/src/translate.ts', 'LANGS') as Record<string, string>;
    assert(Object.keys(langs).length > 100, `LANGS has >100 entries (got ${Object.keys(langs).length})`);
    eq([langs.en, langs.de, langs.fr, langs.it], ['English', 'German', 'French', 'Italian'], 'core Swiss/EN LANGS');

    // map-layers.ts: top-level GLYPHS, GROUPS, SEARCH_ALIASES, COLORS, LABELS + iOS check-strings regex
    const glyphs = extractSourceConst('apps/web/src/map-layers.ts', 'GLYPHS') as Record<string, string>;
    const groups = extractSourceConst('apps/web/src/map-layers.ts', 'GROUPS') as {
      key: string;
      label: string;
      color: string;
      glyph: string;
    }[];
    const aliases = extractSourceConst('apps/web/src/map-layers.ts', 'SEARCH_ALIASES') as Record<string, string>;
    const colors = extractSourceConst('apps/web/src/map-layers.ts', 'COLORS') as Record<
      string,
      { fill: string; ink: string; css: string }
    >;
    const labels = extractSourceConst('apps/web/src/map-layers.ts', 'LABELS') as Record<string, string>;
    eq(glyphs, MAP_LAYERS.GLYPHS, 'GLYPHS matches MAP_LAYERS.GLYPHS');
    eq(groups, MAP_LAYERS.GROUPS, 'GROUPS matches MAP_LAYERS.GROUPS');
    eq(aliases, MAP_LAYERS.SEARCH_ALIASES, 'SEARCH_ALIASES matches MAP_LAYERS.SEARCH_ALIASES');
    eq(colors, MAP_LAYERS.COLORS, 'COLORS matches MAP_LAYERS.COLORS');
    assert(Object.keys(labels).length >= 10 && labels.fast_food === 'Fast food', 'LABELS populated');
    assert(
      groups.every((g) => g.color in colors && g.glyph in glyphs),
      'every group references a declared color and glyph',
    );
    // Exact regex contract in apps/ios/scripts/check-strings.mjs
    const mapLayersSrc = readRepo('apps/web/src/map-layers.ts');
    const labelsBlock = mapLayersSrc.match(/const LABELS[^{]*\{([^}]*)\}/)?.[1] ?? '';
    const kinds = [...mapLayersSrc.matchAll(/\w=\d:([^|']+)/g), ...labelsBlock.matchAll(/: '([^']+)'/g)].map(
      (m) => m[1],
    );
    assert(kinds.length >= 100, `check-strings.mjs extracts >=100 place kinds (got ${kinds.length})`);

    // extensions/events/index.ts: top-level listings constant + iOS build-events-json.mjs slice
    const listingsConst = extractSourceConst('apps/web/src/extensions/events/index.ts', 'listings', [
      'ev',
    ]) as EventListing[];
    assert(Array.isArray(listingsConst) && listingsConst.length >= 3, 'events listings source const non-empty');

    const eventsSrc = readRepo('apps/web/src/extensions/events/index.ts');
    const start = eventsSrc.indexOf('const listings: EventListing[] = [');
    const open = eventsSrc.indexOf('[', start + 'const listings: EventListing[] ='.length - 1);
    const end = eventsSrc.indexOf('\n];', open);
    assert(start >= 0 && end > open, 'iOS build-events-json.mjs listings markers intact');
    const ev = (
      id: string,
      cat: EventListing['cat'],
      title: string,
      coordinates: LngLat,
      city: string,
      venue: string,
      when: string,
      cost: string,
      attendance: string,
      about: string,
      audience: string,
      tags: string[],
      url: string,
      through?: string,
    ): EventListing => ({
      id,
      cat,
      title,
      coordinates,
      city,
      venue,
      when,
      cost,
      attendance,
      about,
      audience,
      tags,
      url,
      ...(through ? { through } : {}),
    });
    const listingsIos = vm.runInNewContext(eventsSrc.slice(open, end + 2), { ev }) as EventListing[];
    eq(listingsIos, listingsConst, 'iOS slice and top-level listings const extract identical events');
    assert(
      listingsIos.every((e) => e.id && e.title && e.coordinates.length === 2 && e.city && e.venue && e.url),
      'every event listing has required fields',
    );
  },
);

// ============================================================================
// 2. Storage & migration contracts
// ============================================================================
group('Storage & migration contracts');

await testAsync(
  'trip-ends.ts rememberMode() and store.ts resetKeys() manage timeMode & theme while preserving unrelated keys',
  async () => {
    const storage = memStorage();
    useBackend(storage);
    try {
      // Load real theme.ts so real THEME_KEY ('theme', { resets: true }) registers itself in store.ts.
      const { THEME_KEY } = (await withGlobals(
        {
          document: {
            documentElement: { dataset: {} as Record<string, string> },
            querySelector: () => fakeEl(),
          },
        },
        () => loadMod('theme.ts', SRC_URL),
      )) as { THEME_KEY: ReturnType<typeof textKey> };

      // Load real app/trip-ends.ts with REAL store.ts so real MODE_KEY ('timeMode', { resets: true }) registers itself.
      const any = anyProxy();
      const { rememberMode } = (await withGlobals({ document: any, window: any, HTMLElement: class {} }, async () => {
        let mod!: { rememberMode(mode: 'dep' | 'arr'): void };
        await withMocks(
          [
            ['map.ts', stub(['map'])],
            ['overlays.ts', stub(['setMenu'])],
            ['location.ts', stub(['fixTime', 'hereLately', 'onceHere', 'userLngLat'])],
            [
              'search.ts',
              stub([
                'FIELDS',
                'clears',
                'destMarker',
                'form',
                'inputs',
                'isPlaceResult',
                'list',
                'searchPage',
                'startMarker',
                'toks',
                'viaMarkers',
                'wrap',
              ]),
            ],
            ['layout-top.ts', stub(['layoutTop', 'topUiBottom'])],
            ['search-places.ts', stub(['search', 'searchKept', 'typeAhead', 'typeAheadOff'])],
            [
              'search-pins.ts',
              stub(['areaChip', 'clearPlacePins', 'filled', 'loadPlaceSheet', 'pins', 'render', 'showPlacesOnMap']),
            ],
            ['pins.ts', stub(['armPin', 'pinMenu'])],
            ['platforms.ts', stub(['closeBoard'])],
            ['categories.ts', stub(['categoryForText', 'enterCategory'])],
            ['map-places.ts', stub(['loadPlaces'])],
            ['sheet.ts', stub(['h', 'nameSpan', 'overSearch', 'placeSheet', 'sheetDetent'])],
            ['sheet-content.ts', stub(['renderFoot', 'renderHead', 'renderSheet'])],
            ['pill.ts', stub(['replanVia', 'startJourney'])],
            ['routing.ts', stub(['endJourney'])],
            ['follow-cam.ts', stub(['stopFollowCam'])],
            ['search-history-ui.ts', stub(['pickTypedHistory', 'rememberChoice', 'rememberTrip'])],
            ['saved-places-ui.ts', stub(['endSetting', 'saveChoice', 'settingRole'])],
            ['state.ts', stub(['journey', 'keptOrigin', 'placeView', 'planOrigin', 'searchState'])],
            ['via-host.ts', stub(['viaHost'])],
            ['layers.ts', { LAYERS: { kind: () => any } }, SRC_URL],
            ['journey-nav.ts', stub(['followLayer', 'planLayer', 'viaDropped'])],
            ['toast.ts', stub(['showToast']), SRC_URL],
            ['engine.ts', stub(['KANTE']), SRC_URL],
            ['journey-actions.ts', stub(['planChanged'])],
            ['tracking.ts', stub(['viaDone'])],
            ['journey-notes.ts', stub(['kDur'])],
            ['journey-steps.ts', stub(['dayLabel', 'icon'])],
            ['settings.ts', stub(['SETTINGS']), SRC_URL],
          ],
          async () => {
            mod = (await import(new URL('trip-ends.ts?guard=timeMode', APP_URL).href)) as typeof mod;
          },
        );
        return mod;
      })) as { rememberMode(mode: 'dep' | 'arr'): void };

      // Real rememberMode('arr') persists 'arr'; rememberMode('dep') removes the key.
      rememberMode('arr');
      eq(storage.getItem('timeMode'), 'arr', 'rememberMode("arr") writes timeMode="arr"');
      rememberMode('dep');
      eq(storage.getItem('timeMode'), null, 'rememberMode("dep") removes timeMode');

      // Re-set timeMode and theme along with unrelated keys, then verify resetKeys() clears only resettable keys.
      const unrelatedKey = textKey('guard-unrelated');
      rememberMode('arr');
      THEME_KEY.set('dark');
      storage.setItem('app-settings', '{"wheelchair":true}');
      storage.setItem('onboarding', 'done');
      storage.setItem('guard-unrelated', 'keep-me');

      const events: string[] = [];
      const stops = [
        THEME_KEY.onChange((elsewhere) => events.push(`theme:${elsewhere}`)),
        unrelatedKey.onChange((elsewhere) => events.push(`unrelated:${elsewhere}`)),
      ];
      try {
        resetKeys();
      } finally {
        stops.forEach((s) => s());
      }

      eq(storage.getItem('theme'), null, 'theme cleared by resetKeys()');
      eq(storage.getItem('timeMode'), null, 'timeMode cleared by resetKeys()');
      eq(THEME_KEY.get(), null, 'THEME_KEY returns default null');
      eq(storage.getItem('app-settings'), '{"wheelchair":true}', 'app-settings preserved');
      eq(storage.getItem('onboarding'), 'done', 'onboarding preserved');
      eq(storage.getItem('guard-unrelated'), 'keep-me', 'unrelated key preserved');
      assert(events.includes('theme:false'), 'reset theme key notified locally');
      assert(!events.some((e) => e.startsWith('unrelated:')), 'unrelated key not notified');
    } finally {
      useBackend(undefined);
    }
  },
);

await testAsync(
  'journey-actions.ts journey-copy round-trip, clean() validation/caps, expiry & copyGone() via real store.ts',
  async () => {
    const storage = memStorage();
    useBackend(storage);
    const winListeners = new Map<string, (() => void)[]>();
    const docListeners = new Map<string, (() => void)[]>();
    const emit = (map: Map<string, (() => void)[]>, type: string) => (map.get(type) ?? []).forEach((fn) => fn());
    const journeyState: {
      dest: { title: string } | null;
      conn: object | null;
      steps: unknown[];
    } = { dest: null, conn: null, steps: [] };
    let tripEndMs = Date.now() + 3600_000;

    type CopyRide = {
      dep: string;
      line: string;
      from: string;
      fromAt: string;
      arr: string;
      to: string;
      toAt: string;
    };
    type JourneyCopy = { to: string; at: number; end: number; rides: CopyRide[] };
    type JourneyActionsMod = {
      start(): void;
      reopening(to: string): void;
      copyFor(to: string): JourneyCopy | null;
      copyGone(): void;
      copyLoaded(): void;
    };

    try {
      await withGlobals(
        {
          addEventListener: (type: string, fn: () => void) => {
            const list = winListeners.get(type) ?? [];
            list.push(fn);
            winListeners.set(type, list);
          },
          document: {
            visibilityState: 'visible',
            addEventListener: (type: string, fn: () => void) => {
              const list = docListeners.get(type) ?? [];
              list.push(fn);
              docListeners.set(type, list);
            },
          },
        },
        () =>
          withMocks(
            [
              ['map.ts', stub(['map'])],
              ['toast.ts', stub(['showToast']), SRC_URL],
              ['location.ts', stub(['askForCompass', 'gpsOn', 'onPosition', 'onPositionError'])],
              ['trip-ends.ts', stub(['setFollowing'])],
              ['journey-map.ts', stub(['jBody', 'jFoot', 'jHandle', 'jHead', 'journeyEl', 'refreshRouteHighlight'])],
              [
                'journey-steps.ts',
                {
                  dayLabel: () => 'Today',
                  fmtTime: (ms: number) => new Date(ms).toISOString().slice(11, 16),
                  journeyEnd: () => tripEndMs,
                  journeyStart: () => tripEndMs - 3600_000,
                  lineLabel: (l: { name: string }) => l.name,
                  planMs: () => null,
                  stopName: (c: { name: string }) => c.name,
                  stopUic: (c: { uic?: string }) => c.uic ?? '',
                  isOnboard: () => false,
                  isRide: () => false,
                  viaStep: () => null,
                },
              ],
              ['tracking.ts', stub(['journeyProgress'])],
              ['follow-cam.ts', stub(['followCam', 'pauseFollowCam'])],
              ['vehicle-follow.ts', stub(['stopFollowing'])],
              [
                'live-vehicles.ts',
                {
                  cap: (s: string) => s.charAt(0).toUpperCase() + s.slice(1),
                  platformOf: (c: { plat?: string }) => c.plat ?? '–',
                  platformWord: () => 'Platform',
                },
              ],
              ['line-colors.ts', { categoryMode: (cat: string) => (cat === 'B' ? 'bus' : 'train') }, SRC_URL],
              ['sheet.ts', stub(['h', 'kIcon', 'setDetent', 'sheetDetent'])],
              ['sheet-content.ts', stub(['renderSheet', 'walkDirections'])],
              ['pill.ts', stub(['fitCoords', 'fitJourney', 'goToStep', 'mapPadding'])],
              ['state.ts', { journey: journeyState, searchState: {}, sheet: {}, tracking: {} }],
              ['engine.ts', stub(['KANTE']), SRC_URL],
              ['engine-journey.ts', stub(['KanteJourney', 'ridesOf']), SRC_URL],
              ['journey-nav.ts', stub(['followOpened', 'stepLayer'])],
            ],
            async () => {
              // Import real journey-actions.ts with REAL store.ts (jsonKey) and REAL now.ts.
              const JC = (await import(new URL('journey-actions.ts?guard=copy', APP_URL).href)) as JourneyActionsMod;
              JC.start();

              const base = Date.now();
              tripEndMs = base + 3600_000;
              journeyState.dest = { title: 'Zürich HB' };
              journeyState.conn = {};
              journeyState.steps = [
                {
                  type: 'ride',
                  t0: Date.UTC(2026, 10, 23, 8, 2),
                  t1: Date.UTC(2026, 10, 23, 8, 58),
                  s: {
                    line: { name: 'IC 1', category: 'IC' },
                    from: { name: 'Bern', plat: '4' },
                    to: { name: 'Zürich HB', plat: '31' },
                  },
                },
                {
                  type: 'ride',
                  t0: Date.UTC(2026, 10, 23, 9, 5),
                  t1: Date.UTC(2026, 10, 23, 9, 15),
                  s: {
                    line: { name: '12', category: 'B' },
                    from: { name: 'Zürich, Bahnhofquai', plat: '–' },
                    to: { name: 'Zürich, Paradeplatz', plat: '–' },
                  },
                },
              ];

              // 1. Valid round-trip via pagehide -> reopening(to) -> copyFor(to).
              emit(winListeners, 'pagehide');
              const rawSaved = storage.getItem('journey-copy');
              assert(rawSaved !== null, 'pagehide persists journey-copy via real store.ts');
              eq(JC.copyFor('Zürich HB'), null, 'copyFor returns null before reopening(to)');

              JC.reopening('Zürich HB');
              const roundTrip = JC.copyFor('Zürich HB');
              assert(roundTrip !== null, 'copyFor returns saved copy after reopening(to)');
              eq(roundTrip!.to, 'Zürich HB', 'round-trip preserves destination');
              deepEq(
                roundTrip!.rides,
                [
                  {
                    dep: '08:02',
                    line: 'IC 1',
                    from: 'Bern',
                    fromAt: 'Platform 4',
                    arr: '08:58',
                    to: 'Zürich HB',
                    toAt: 'Platform 31',
                  },
                  {
                    dep: '09:05',
                    line: 'Bus 12',
                    from: 'Zürich, Bahnhofquai',
                    fromAt: '',
                    arr: '09:15',
                    to: 'Zürich, Paradeplatz',
                    toAt: '',
                  },
                ],
                'round-trip rides match formatted rail and numbered bus rides',
              );

              // 2. Destination and reopened mismatch checks.
              eq(JC.copyFor('Bern'), null, 'copyFor returns null when destination mismatches');
              JC.reopening('Bern');
              eq(JC.copyFor('Zürich HB'), null, 'copyFor returns null when reopened !== to');
              eq(JC.copyFor('Bern'), null, 'copyFor returns null when stored c.to !== to');
              JC.reopening('Zürich HB');

              // 3. clean(): caps rides at 12.
              const mkRide = (i: number): CopyRide => ({
                dep: '08:00',
                line: `S${i}`,
                from: `From ${i}`,
                fromAt: `Platform ${i}`,
                arr: '08:10',
                to: `To ${i}`,
                toAt: '',
              });
              const now = Date.now();
              storage.setItem(
                'journey-copy',
                JSON.stringify({
                  to: 'Zürich HB',
                  at: now,
                  end: now + 3600_000,
                  rides: Array.from({ length: 15 }, (_, i) => mkRide(i)),
                }),
              );
              const capped = JC.copyFor('Zürich HB');
              assert(capped !== null, 'capped copy loads');
              eq(capped!.rides.length, 12, 'clean() caps rides at 12');
              eq(capped!.rides[11].line, 'S11', 'clean() keeps the first 12 rides in order');

              // 4. clean(): drops rides with fields >200 chars, missing fields, non-string fields, or non-objects; keeps 200-char field.
              const ok200: CopyRide = { ...mkRide(0), from: 'a'.repeat(200) };
              const tooLong: CopyRide = { ...mkRide(1), from: 'b'.repeat(201) };
              const { toAt: _dropped, ...missingField } = mkRide(2);
              const badType = { ...mkRide(3), line: 42 };
              storage.setItem(
                'journey-copy',
                JSON.stringify({
                  to: 'Zürich HB',
                  at: now,
                  end: now + 3600_000,
                  rides: [ok200, tooLong, missingField, badType, null, 'not-an-object'],
                }),
              );
              const cleaned = JC.copyFor('Zürich HB');
              assert(cleaned !== null, 'cleaned copy keeps valid ride');
              deepEq(cleaned!.rides, [ok200], 'clean() keeps 200-char ride and drops >200-char/missing/invalid rides');

              // All rides invalid -> clean() returns null.
              storage.setItem(
                'journey-copy',
                JSON.stringify({ to: 'Zürich HB', at: now, end: now + 3600_000, rides: [tooLong, missingField] }),
              );
              eq(JC.copyFor('Zürich HB'), null, 'clean() returns null when all rides are dropped');

              // Corrupt JSON & malformed top-level shapes rejected safely.
              storage.setItem('journey-copy', '{broken-json');
              eq(JC.copyFor('Zürich HB'), null, 'corrupt JSON returns null without throwing');
              storage.setItem(
                'journey-copy',
                JSON.stringify({ to: 'Zürich HB', at: 'bad', end: now, rides: [mkRide(0)] }),
              );
              eq(JC.copyFor('Zürich HB'), null, 'non-numeric at rejected');
              storage.setItem('journey-copy', JSON.stringify({ to: 'Zürich HB', at: now, end: now, rides: 'nope' }));
              eq(JC.copyFor('Zürich HB'), null, 'non-array rides rejected');

              // 5. Expiry checks: at > 12h old or end > 30m in the past return null; just inside bounds succeeds.
              storage.setItem(
                'journey-copy',
                JSON.stringify({
                  to: 'Zürich HB',
                  at: now - 11 * 3600e3,
                  end: now - 29 * 60e3,
                  rides: [mkRide(0)],
                }),
              );
              assert(JC.copyFor('Zürich HB') !== null, 'copy within 12h at and 30m end bounds is still valid');

              storage.setItem(
                'journey-copy',
                JSON.stringify({
                  to: 'Zürich HB',
                  at: now - (12 * 3600e3 + 60_000),
                  end: now + 60_000,
                  rides: [mkRide(0)],
                }),
              );
              eq(JC.copyFor('Zürich HB'), null, 'copy with at > 12h old returns null');

              storage.setItem(
                'journey-copy',
                JSON.stringify({
                  to: 'Zürich HB',
                  at: now - 60_000,
                  end: now - (30 * 60e3 + 60_000),
                  rides: [mkRide(0)],
                }),
              );
              eq(JC.copyFor('Zürich HB'), null, 'copy with end > 30m in the past returns null');

              // 6. copyGone() clears stored key and reopening state.
              storage.setItem(
                'journey-copy',
                JSON.stringify({ to: 'Zürich HB', at: now, end: now + 60_000, rides: [mkRide(0)] }),
              );
              assert(JC.copyFor('Zürich HB') !== null, 'valid copy present before copyGone()');
              JC.copyGone();
              eq(storage.getItem('journey-copy'), null, 'copyGone() removes journey-copy key from storage');
              eq(JC.copyFor('Zürich HB'), null, 'copyFor returns null immediately after copyGone()');
              JC.reopening('Zürich HB');
              eq(JC.copyFor('Zürich HB'), null, 'copyFor still returns null after re-calling reopening()');
            },
          ),
      );
    } finally {
      useBackend(undefined);
    }
  },
);

test('pricing-history.ts migrates legacy JSON-tuple id timestamps and backfills departure', () => {
  const storage = memStorage();
  useBackend(storage);
  keepTripsWhen(() => true);
  try {
    const legacyId = JSON.stringify([
      'Bern',
      'Zürich HB',
      '2026-11-23T08:02:00+01:00',
      [['IC1', 'Bern', 'Zürich HB', '2026-11-23T08:02:00+01:00', '2026-11-23T09:00:00+01:00']],
    ]);
    const withExistingDepId = JSON.stringify([
      'Basel SBB',
      'Bern',
      '2026-11-24T09:00:00+01:00',
      [['IC6', 'Basel SBB', 'Bern', '2026-11-24T09:00:00+01:00']],
    ]);
    storage.setItem(
      'pricing-trip-history-v1',
      JSON.stringify([
        { id: legacyId, from: 'Bern', to: 'Zürich HB', date: '2026-11-23', fare: 56, halfFare: 28 },
        {
          id: withExistingDepId,
          from: 'Basel SBB',
          to: 'Bern',
          date: '2026-11-24',
          departure: '2026-11-24T08:00:00.000Z',
        },
        { id: 'plain-legacy-id', from: 'Thun', to: 'Bern', date: '2026-11-25' },
        { id: 'dropped-unconfirmed', from: 'A', to: 'B', date: '2026-11-25', confirmed: false },
        { id: 'dropped-no-date', from: 'A', to: 'B' },
      ]),
    );

    const trips = PRICING_HISTORY.list();
    eq(trips.length, 3, 'drops unconfirmed and malformed rows while keeping valid legacy rows');

    const expectedMigratedId = JSON.stringify([
      'Bern',
      'Zürich HB',
      '2026-11-23T07:02:00.000Z',
      [['IC1', 'Bern', 'Zürich HB', '2026-11-23T07:02:00.000Z', '2026-11-23T09:00:00+01:00']],
    ]);
    eq(trips[0].id, expectedMigratedId, 'normalizes departure and ride[3] to UTC ISO, keeping other ride slots intact');
    eq(trips[0].departure, '2026-11-23T07:02:00.000Z', 'backfills missing departure from legacy id tuple');
    eq(trips[1].departure, '2026-11-24T08:00:00.000Z', 'preserves existing departure field');
    eq(trips[2].id, 'plain-legacy-id', 'non-JSON id kept as-is');
    eq(trips[2].departure, undefined, 'non-JSON id does not fabricate departure');

    // Migrated entry matches lookup using normalized UTC timestamps.
    const found = PRICING_HISTORY.findConfirmed({
      from: 'Bern',
      to: 'Zürich HB',
      departure: '2026-11-23T07:02:00.000Z',
      rides: [['IC1', 'Bern', 'Zürich HB', '2026-11-23T07:02:00.000Z', '2026-11-23T09:00:00+01:00']],
    });
    eq(found?.id, expectedMigratedId, 'findConfirmed matches migrated legacy entry');

    // Corrupt or non-array storage falls back safely to [].
    storage.setItem('pricing-trip-history-v1', '{"not":"an-array"}');
    deepEq(PRICING_HISTORY.list(), [], 'non-array falls back to []');
    storage.setItem('pricing-trip-history-v1', '{broken-json');
    deepEq(PRICING_HISTORY.list(), [], 'corrupt JSON falls back to []');
  } finally {
    keepTripsWhen(null);
    useBackend(undefined);
  }
});

await testAsync(
  'extensions/runtime.ts EXTENSIONS.start() enables all catalog add-ons when onboarding="done" and leaves them off on fresh devices',
  async () => {
    const activated: string[] = [];
    const fakeDoc = {
      baseURI: 'https://guard.test/',
      head: {
        append: (el: { onload?: () => void }) => {
          queueMicrotask(() => el.onload?.());
        },
      },
      createElement: (tag: string) =>
        tag === 'canvas'
          ? { getContext: (kind: string) => (kind === 'webgl2' ? {} : null) }
          : { dataset: {} as Record<string, string>, remove: nothing },
    };
    const prevNav = Object.getOwnPropertyDescriptor(globalThis, 'navigator');
    Object.defineProperty(globalThis, 'navigator', {
      configurable: true,
      value: { mediaDevices: { getUserMedia: async () => ({}) } },
    });

    type RuntimeMod = {
      EXTENSIONS: {
        start(): Promise<void>;
        list(): { manifest: { id: string }; installed: boolean; enabled: boolean; status: string }[];
        isOn(id: string): boolean;
        get(id: string): { installed: boolean; enabled: boolean; status: string } | null;
      };
    };

    try {
      await withGlobals({ document: fakeDoc, window: { isSecureContext: true } }, () =>
        withMocks(
          [
            [
              'lazy.ts',
              {
                LoadError: class LoadError extends Error {
                  failure = 'offline';
                },
                load: async (_base: string, part: () => Promise<unknown>) => {
                  const id = /['"]\.\/([^/'"]+)\/index\.ts['"]/.exec(String(part))?.[1] ?? 'unknown';
                  return {
                    activate: () => {
                      activated.push(id);
                    },
                  };
                },
              },
              SRC_URL,
            ],
            ['engine.ts', { KANTE: {} }, SRC_URL],
            ['toast.ts', { showToast: nothing }, SRC_URL],
            [
              'layers.ts',
              {
                LAYERS: {
                  kind: () => anyProxy(),
                  drop: nothing,
                  readAddress: () => nothing,
                  openAddress: nothing,
                  onUnclaimed: nothing,
                  settle: () => '',
                  of: () => ({ close: nothing }),
                },
              },
              SRC_URL,
            ],
            ['extensions/start-time.ts', { askedFor: () => false, startWhen: nothing }, SRC_URL],
          ],
          async () => {
            // 1. Existing device (onboarding === 'done', app-extensions absent) enables all real catalog add-ons.
            const sExisting = memStorage({ onboarding: 'done' });
            useBackend(sExisting);
            activated.length = 0;
            const { EXTENSIONS: extExisting } = (await import(
              new URL('extensions/runtime.ts?guard=existing', SRC_URL).href
            )) as RuntimeMod;
            await extExisting.start();
            const catalogIds = extExisting.list().map((info) => info.manifest.id);
            assert(catalogIds.length >= 8, `expected full runtime catalog (>=8 add-ons, got ${catalogIds.length})`);
            const expectedAllOn = Object.fromEntries(catalogIds.map((id) => [id, true]));
            deepEq(
              JSON.parse(sExisting.getItem('app-extensions') || 'null'),
              { v: 1, on: expectedAllOn },
              'existing device migrates all catalog add-ons on in app-extensions',
            );
            deepEq([...activated].sort(), [...catalogIds].sort(), 'all real catalog add-ons activated');
            assert(
              catalogIds.every((id) => extExisting.isOn(id)),
              'every catalog add-on reports isOn === true',
            );

            // 2. Fresh device (onboarding absent, app-extensions absent) leaves all catalog add-ons off/available.
            const sFresh = memStorage();
            useBackend(sFresh);
            activated.length = 0;
            const { EXTENSIONS: extFresh } = (await import(
              new URL('extensions/runtime.ts?guard=fresh', SRC_URL).href
            )) as RuntimeMod;
            await extFresh.start();
            deepEq(
              JSON.parse(sFresh.getItem('app-extensions') || 'null'),
              { v: 1, on: {} },
              'fresh device persists empty add-on map',
            );
            deepEq(activated, [], 'fresh device activates no add-ons');
            assert(
              extFresh.list().every((info) => !info.installed && !info.enabled && info.status === 'available'),
              'fresh device leaves all catalog add-ons available and off',
            );

            // 3. Existing device with app-extensions already stored preserves user choices without re-migrating.
            const sKept = memStorage({
              onboarding: 'done',
              'app-extensions': JSON.stringify({ v: 1, on: { places: false } }),
            });
            useBackend(sKept);
            activated.length = 0;
            const { EXTENSIONS: extKept } = (await import(
              new URL('extensions/runtime.ts?guard=kept', SRC_URL).href
            )) as RuntimeMod;
            await extKept.start();
            deepEq(
              JSON.parse(sKept.getItem('app-extensions') || 'null'),
              { v: 1, on: { places: false } },
              'stored app-extensions preserved verbatim',
            );
            deepEq(activated, [], 'disabled add-on is not activated');
            eq(extKept.get('places')?.status, 'off', 'disabled add-on stays off');
            eq(extKept.get('events')?.status, 'available', 'uninstalled add-on stays available');
          },
        ),
      );
    } finally {
      useBackend(undefined);
      if (prevNav) Object.defineProperty(globalThis, 'navigator', prevNav);
      else Reflect.deleteProperty(globalThis, 'navigator');
    }
  },
);

await testAsync(
  'inline/first-visit.ts sets onboarding="done" for all historical USED_BEFORE keys and data-onboarding="first" for ?intro=1',
  async () => {
    let seq = 0;
    const runFirstVisit = async (search: string, init: Record<string, string> = {}) => {
      const storage = memStorage(init);
      const dataset: Record<string, string> = {};
      await withGlobals(
        {
          location: { search },
          document: { documentElement: { dataset } },
          localStorage: storage,
        },
        () => import(new URL(`inline/first-visit.ts?guard=${++seq}`, SRC_URL).href),
      );
      return { storage, dataset };
    };

    // Independent literal list of legacy keys so removing any key from production USED_BEFORE fails this guard.
    const HISTORICAL_KEYS = ['app-settings', 'app-language', 'lastLocation', 'theme', 'event-preferences'] as const;
    for (const key of HISTORICAL_KEYS) {
      const { storage, dataset } = await runFirstVisit('', { [key]: '1' });
      eq(storage.getItem('onboarding'), 'done', `historical key "${key}" sets onboarding=done`);
      eq(dataset.onboarding, undefined, `historical key "${key}" does not set data-onboarding`);
    }

    // Fresh visit without query or prior keys leaves both unset.
    {
      const { storage, dataset } = await runFirstVisit('');
      eq(storage.getItem('onboarding'), null, 'fresh visit does not set onboarding');
      eq(dataset.onboarding, undefined, 'fresh visit does not set data-onboarding');
    }

    // ?intro=1 activates onboarding attribute without writing onboarding=done even if a historical key exists.
    {
      const { storage, dataset } = await runFirstVisit('?intro=1', { theme: 'dark' });
      eq(dataset.onboarding, 'first', '?intro=1 sets data-onboarding="first"');
      eq(storage.getItem('onboarding'), null, '?intro=1 does not mark onboarding=done');
    }

    // ?intro=0 marks onboarding=done without showing tour even on empty storage.
    {
      const { storage, dataset } = await runFirstVisit('?intro=0');
      eq(storage.getItem('onboarding'), 'done', '?intro=0 sets onboarding=done');
      eq(dataset.onboarding, undefined, '?intro=0 does not set data-onboarding');
    }

    // Existing onboarding value is preserved even when a historical key exists.
    {
      const { storage } = await runFirstVisit('', { onboarding: 'seen', theme: 'light' });
      eq(storage.getItem('onboarding'), 'seen', 'existing onboarding value is not overwritten');
    }

    // Blocked localStorage is handled without throwing.
    await withGlobals(
      {
        location: { search: '' },
        document: { documentElement: { dataset: {} } },
        localStorage: {
          getItem() {
            throw new Error('SecurityError');
          },
          setItem() {
            throw new Error('SecurityError');
          },
        },
      },
      () => import(new URL(`inline/first-visit.ts?guard=${++seq}`, SRC_URL).href),
    );
  },
);

// ============================================================================
// 3. Service Worker (apps/web/src/sw/sw.ts) untested paths
// ============================================================================
group('Service Worker (sw.ts) routing, storable checks, Range bypass, SWR & cache trims');

{
  const ORIGIN = 'https://guard.test';
  const SCOPE = `${ORIGIN}/`;

  class MemoryCache {
    entries = new Map<string, { body: ArrayBuffer; init: ResponseInit }>();
    failNextPut: Error | null = null;
    async match(key: string | Request) {
      const e = this.entries.get(typeof key === 'string' ? key : key.url);
      return e ? new Response(e.body.slice(0), e.init) : undefined;
    }
    async put(key: string | Request, res: Response) {
      if (this.failNextPut) {
        const err = this.failNextPut;
        this.failNextPut = null;
        throw err;
      }
      const body = await res.arrayBuffer();
      this.entries.set(typeof key === 'string' ? key : key.url, {
        body,
        init: { status: res.status, statusText: res.statusText, headers: res.headers },
      });
    }
    async delete(key: string | Request) {
      return this.entries.delete(typeof key === 'string' ? key : key.url);
    }
    async keys() {
      return [...this.entries.keys()].map((url) => ({ url }));
    }
  }

  const stores = new Map<string, MemoryCache>();
  const cachesStub = {
    async open(name: string) {
      if (!stores.has(name)) stores.set(name, new MemoryCache());
      return stores.get(name)!;
    },
    async keys() {
      return [...stores.keys()];
    },
    async delete(name: string) {
      return stores.delete(name);
    },
  };

  const fetched: string[] = [];
  let answer: (url: string) => Promise<Response> = () => Promise.reject(new Error('unexpected fetch'));
  const fetchStub = (input: string | { url: string }) => {
    const url = typeof input === 'string' ? input : input.url;
    fetched.push(url);
    return answer(url);
  };

  const listeners = new Map<string, (event: unknown) => void>();
  const selfStub = {
    location: { origin: ORIGIN },
    registration: { scope: SCOPE, navigationPreload: { enable: async () => {} } },
    navigator: { onLine: true },
    clients: { claim: async () => {}, matchAll: async () => [], get: async () => undefined },
    addEventListener: (type: string, fn: (event: unknown) => void) => listeners.set(type, fn),
    skipWaiting: async () => {},
  };

  const makeRes = (
    body: string,
    opts: { type?: string; contentType?: string; url?: string; status?: number; redirected?: boolean } = {},
  ): Response => {
    const res = new Response(body, {
      status: opts.status ?? 200,
      headers: opts.contentType ? { 'content-type': opts.contentType } : {},
    });
    const kind = {
      type: { value: opts.type ?? 'cors' },
      url: { value: opts.url ?? SCOPE },
      redirected: { value: opts.redirected ?? false },
    };
    Object.defineProperties(res, kind);
    const clone = res.clone.bind(res);
    Object.defineProperty(res, 'clone', { value: () => Object.defineProperties(clone(), kind) });
    return res;
  };

  const dispatchFetch = (opts: { url: string; method?: string; headers?: Record<string, string>; cache?: string }) => {
    let answered: Promise<Response> | null = null;
    const pending: Promise<unknown>[] = [];
    listeners.get('fetch')!({
      request: {
        method: opts.method ?? 'GET',
        url: opts.url,
        mode: 'cors',
        headers: new Headers(opts.headers),
        cache: opts.cache ?? 'default',
      },
      clientId: '',
      resultingClientId: '',
      respondWith: (p: Promise<Response>) => {
        answered = p;
      },
      waitUntil: (p: Promise<unknown>) => {
        pending.push(p);
      },
    });
    const res = answered as Promise<Response> | null;
    return {
      res,
      settled: async () => {
        await res?.catch(() => {});
        for (let i = 0; i < pending.length; i++) await pending[i];
      },
    };
  };

  await withGlobals({ caches: cachesStub, fetch: fetchStub, self: selfStub, WindowClient: class {} }, async () => {
    const swPath = '../src/sw/sw.ts?guard=1'; // dynamic specifier so Node tsconfig skips worker globals
    await import(swPath);
    await settle();

    await testAsync('storeFor() routes external tile hosts and normalizes vectortiles shards', async () => {
      fetched.length = 0;
      answer = (url) => Promise.resolve(makeRes(`body:${url}`, { url, contentType: 'application/octet-stream' }));

      const cases: [url: string, storeName: string, expectedKey: string][] = [
        [
          'https://vectortiles0.geo.admin.ch/tiles/ch.swisstopo.base.vt/v1.0.0/14/8530/5750.pbf',
          'santiago-map-vector-v1',
          'https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.base.vt/v1.0.0/14/8530/5750.pbf',
        ],
        [
          'https://vectortiles2.geo.admin.ch/styles/ch.swisstopo.lightbasemap.vt/style.json',
          'santiago-map-static-v1',
          'https://vectortiles.geo.admin.ch/styles/ch.swisstopo.lightbasemap.vt/style.json',
        ],
        [
          'https://wmts.geo.admin.ch/1.0.0/ch.swisstopo.swissimage/default/current/3857/14/8530/5750.jpeg',
          'santiago-map-raster-v1',
          'https://wmts.geo.admin.ch/1.0.0/ch.swisstopo.swissimage/default/current/3857/14/8530/5750.jpeg',
        ],
        [
          'https://tiles.mapterhorn.com/12/2132/1437.webp',
          'santiago-map-terrain-v1',
          'https://tiles.mapterhorn.com/12/2132/1437.webp',
        ],
        [
          'https://3d.geo.admin.ch/ch.swisstopo.swissbuildings3d.3d/v1/14/8530/5750.b3dm',
          'santiago-map-buildings-v1',
          'https://3d.geo.admin.ch/ch.swisstopo.swissbuildings3d.3d/v1/14/8530/5750.b3dm',
        ],
        [
          'https://3d.geo.admin.ch/ch.swisstopo.swissbuildings3d.3d/v1/tileset.json',
          'santiago-map-static-v1',
          'https://3d.geo.admin.ch/ch.swisstopo.swissbuildings3d.3d/v1/tileset.json',
        ],
      ];

      for (const [url, storeName, expectedKey] of cases) {
        const hit = dispatchFetch({ url });
        assert(hit.res !== null, `SW handles ${url}`);
        eq(await (await hit.res!).text(), `body:${url}`, `returns fetched body for ${url}`);
        await hit.settled();
        const cache = stores.get(storeName);
        assert(!!cache && !!(await cache.match(expectedKey)), `${url} stored in ${storeName} as ${expectedKey}`);
      }

      // Another vectortiles shard hits the normalized cache key without calling fetch.
      fetched.length = 0;
      const shard = dispatchFetch({
        url: 'https://vectortiles3.geo.admin.ch/tiles/ch.swisstopo.base.vt/v1.0.0/14/8530/5750.pbf',
      });
      assert(shard.res !== null, 'vectortiles3 handled');
      eq(
        await (await shard.res!).text(),
        'body:https://vectortiles0.geo.admin.ch/tiles/ch.swisstopo.base.vt/v1.0.0/14/8530/5750.pbf',
        'vectortiles3 serves normalized entry cached from vectortiles0',
      );
      await shard.settled();
      eq(fetched.length, 0, 'normalized vectortiles hit makes no network fetch');

      // Unrecognized external URLs are left to the browser.
      for (const ignored of [
        'https://example.com/12/2132/1437.webp',
        'https://wmts.geo.admin.ch/1.0.0/ch.swisstopo.other/14/8530/5750.jpeg',
        'https://tiles.mapterhorn.com/12/2132/1437.png',
        'https://3d.geo.admin.ch/ch.swisstopo.swissbuildings3d.3d/v1/readme.txt',
      ]) {
        eq(dispatchFetch({ url: ignored }).res, null, `unmatched external URL ignored: ${ignored}`);
      }
    });

    await testAsync('non-storable responses (HTML for .js/.json, redirects, 404, opaque) are not cached', async () => {
      const badCases: [label: string, url: string, storeName: string, resOpts: Parameters<typeof makeRes>[1]][] = [
        [
          'HTML returned for .js',
          `${ORIGIN}/main-ABCDEFGH.js`,
          'santiago-map-code-v1',
          { type: 'basic', contentType: 'text/html; charset=utf-8' },
        ],
        [
          'HTML returned for .json',
          `${ORIGIN}/places-0123456789/tile.json`,
          'santiago-map-data-v1',
          { type: 'basic', contentType: 'text/html' },
        ],
        [
          'redirected .js',
          `${ORIGIN}/chunk-BCDEFGHJ.js`,
          'santiago-map-code-v1',
          { type: 'basic', contentType: 'text/javascript', redirected: true },
        ],
        [
          'redirected .json',
          `${ORIGIN}/places-0123456789/redir.json`,
          'santiago-map-data-v1',
          { type: 'basic', contentType: 'application/json', redirected: true },
        ],
        [
          '404 raster tile',
          'https://wmts.geo.admin.ch/1.0.0/ch.swisstopo.swissimage/default/current/3857/14/1/2.jpeg',
          'santiago-map-raster-v1',
          { type: 'cors', contentType: 'image/jpeg', status: 404 },
        ],
        [
          'opaque raster tile',
          'https://wmts.geo.admin.ch/1.0.0/ch.swisstopo.swissimage/default/current/3857/14/1/3.jpeg',
          'santiago-map-raster-v1',
          { type: 'opaque', contentType: 'image/jpeg' },
        ],
      ];

      for (const [label, url, storeName, resOpts] of badCases) {
        answer = () => Promise.resolve(makeRes('bad', { ...resOpts, url }));
        const hit = dispatchFetch({ url });
        assert(hit.res !== null, `${label}: SW intercepts request`);
        await hit.settled();
        eq(await stores.get(storeName)?.match(url), undefined, `${label}: not cached in ${storeName}`);
      }

      // Positive control: valid non-redirected .js and .json with matching MIME are cached.
      const goodJs = `${ORIGIN}/good-ABCDEFGH.js`;
      answer = () =>
        Promise.resolve(makeRes('export {};', { type: 'basic', contentType: 'text/javascript', url: goodJs }));
      const jsHit = dispatchFetch({ url: goodJs });
      await jsHit.settled();
      assert(!!(await stores.get('santiago-map-code-v1')?.match(goodJs)), 'valid .js cached in code store');

      const goodJson = `${ORIGIN}/places-0123456789/good.json`;
      answer = () => Promise.resolve(makeRes('{}', { type: 'basic', contentType: 'application/json', url: goodJson }));
      const jsonHit = dispatchFetch({ url: goodJson });
      await jsonHit.settled();
      assert(!!(await stores.get('santiago-map-data-v1')?.match(goodJson)), 'valid .json cached in data store');
    });

    await testAsync('Range and non-GET requests bypass SW caching even when URL is cached', async () => {
      const binUrl = `${ORIGIN}/platforms-0123456789.bin`;
      const bigData = await cachesStub.open('santiago-map-big-data-v1');
      await bigData.put(
        binUrl,
        new Response('0123456789abcdef', { headers: { 'content-type': 'application/octet-stream' } }),
      );

      fetched.length = 0;
      for (const url of [
        binUrl,
        'https://vectortiles0.geo.admin.ch/tiles/ch.swisstopo.base.vt/v1.0.0/14/8530/5750.pbf',
        `${ORIGIN}/good-ABCDEFGH.js`,
      ]) {
        const bypassed = dispatchFetch({ url, headers: { Range: 'bytes=0-3' } });
        eq(bypassed.res, null, `Range request bypasses SW for ${url}`);
      }
      eq(dispatchFetch({ url: `${ORIGIN}/good-ABCDEFGH.js`, method: 'POST' }).res, null, 'POST request bypasses SW');
      eq(fetched.length, 0, 'bypassed requests invoke no SW fetch');
    });

    await testAsync(
      'stale-while-revalidate serves cached response immediately and refreshes stale entries in background',
      async () => {
        const vectorCache = await cachesStub.open('santiago-map-vector-v1');
        const staticCache = await cachesStub.open('santiago-map-static-v1');

        // Fresh VECTOR tile (< 7d old) serves cache without background network fetch.
        const freshUrl = 'https://vectortiles1.geo.admin.ch/tiles/ch.swisstopo.base.vt/v1.0.0/14/8530/5751.pbf';
        const freshKey = 'https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.base.vt/v1.0.0/14/8530/5751.pbf';
        await vectorCache.put(
          freshKey,
          new Response('fresh-vector-cached', {
            headers: { 'content-type': 'application/octet-stream', 'x-stored-at': String(Date.now()) },
          }),
        );
        fetched.length = 0;
        answer = () => Promise.reject(new Error('should not revalidate fresh VECTOR entry'));
        const freshHit = dispatchFetch({ url: freshUrl });
        assert(freshHit.res !== null, 'SW handles fresh VECTOR tile');
        eq(await (await freshHit.res!).text(), 'fresh-vector-cached', 'fresh VECTOR served from cache');
        await freshHit.settled();
        eq(fetched.length, 0, 'fresh VECTOR makes no background fetch');

        // Stale VECTOR tile (> 7d old) serves cached body immediately while network is still pending, then updates cache.
        const staleUrl = 'https://vectortiles2.geo.admin.ch/tiles/ch.swisstopo.base.vt/v1.0.0/14/8530/5752.pbf';
        const staleKey = 'https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.base.vt/v1.0.0/14/8530/5752.pbf';
        await vectorCache.put(
          staleKey,
          new Response('stale-vector-body', {
            headers: {
              'content-type': 'application/octet-stream',
              'x-stored-at': String(Date.now() - 8 * 864e5),
            },
          }),
        );
        const netVec = defer<Response>();
        fetched.length = 0;
        answer = () => netVec.p;
        const staleHit = dispatchFetch({ url: staleUrl });
        assert(staleHit.res !== null, 'SW handles stale VECTOR tile');
        eq(
          await (await staleHit.res!).text(),
          'stale-vector-body',
          'stale VECTOR returns cached body immediately before network resolves',
        );
        netVec.res(
          makeRes('fresh-vector-body', { url: staleUrl, type: 'cors', contentType: 'application/octet-stream' }),
        );
        await staleHit.settled();
        eq(fetched, [staleUrl], 'stale VECTOR triggers background revalidation fetch');
        const updatedVec = await vectorCache.match(staleKey);
        assert(!!updatedVec, 'updated VECTOR entry present in cache');
        eq(await updatedVec!.text(), 'fresh-vector-body', 'VECTOR cache updated with fresh network response');
        assert(
          Date.now() - Number(updatedVec!.headers.get('x-stored-at')) < 60_000,
          'VECTOR x-stored-at refreshed after revalidation',
        );

        // STATIC entry (maxAgeMs = 0) serves cached immediately and refreshes in background even when just stored.
        const staticUrl = 'https://3d.geo.admin.ch/ch.swisstopo.swissbuildings3d.3d/v1/tileset.json';
        await staticCache.put(
          staticUrl,
          new Response('{"v":1}', {
            headers: { 'content-type': 'application/json', 'x-stored-at': String(Date.now() - 10) },
          }),
        );
        const netStatic = defer<Response>();
        fetched.length = 0;
        answer = () => netStatic.p;
        const staticHit = dispatchFetch({ url: staticUrl });
        assert(staticHit.res !== null, 'SW handles STATIC entry');
        eq(await (await staticHit.res!).text(), '{"v":1}', 'STATIC serves cached response immediately');
        netStatic.res(makeRes('{"v":2}', { url: staticUrl, type: 'cors', contentType: 'application/json' }));
        await staticHit.settled();
        eq(fetched, [staticUrl], 'STATIC (maxAgeMs=0) triggers background revalidation');
        eq(await (await staticCache.match(staticUrl))?.text(), '{"v":2}', 'STATIC cache updated with fresh response');
      },
    );

    await testAsync(
      'QuotaExceededError half-trims code cache while protecting every safePageFiles() entry',
      async () => {
        const pageCache = await cachesStub.open('santiago-map-page-v1');
        const codeCache = await cachesStub.open('santiago-map-code-v1');
        pageCache.entries.clear();
        codeCache.entries.clear();

        const safeMain = `${ORIGIN}/main-AAAAAAAA.js`;
        const safeBoot = `${ORIGIN}/boot-BBBBBBBB.js`;
        const safeLook = `${ORIGIN}/look-shell-0123456789.css`;
        const keptHtml =
          '<!doctype html><html><head>' +
          '<script type="module" src="main-AAAAAAAA.js"></script>' +
          '<script type="application/json" id="boot-files">["boot-BBBBBBBB.js"]</script>' +
          '<script type="application/json" id="look-files">["look-shell-0123456789.css"]</script>' +
          '</head></html>';
        await pageCache.put(SCOPE, new Response(keptHtml, { headers: { 'content-type': 'text/html' } }));

        // Seed the 3 safe page files FIRST so insertion-order trim would evict them first if unprotected.
        await codeCache.put(safeMain, new Response('//main', { headers: { 'content-type': 'text/javascript' } }));
        await codeCache.put(safeBoot, new Response('//boot', { headers: { 'content-type': 'text/javascript' } }));
        await codeCache.put(safeLook, new Response('/*look*/', { headers: { 'content-type': 'text/css' } }));

        const extras = Array.from({ length: 10 }, (_, i) => `${ORIGIN}/extra${i}-ABCDEFGH.js`);
        for (const u of extras) {
          await codeCache.put(u, new Response(`//${u}`, { headers: { 'content-type': 'text/javascript' } }));
        }
        eq(codeCache.entries.size, 13, 'seeded 3 safePageFiles + 10 non-page entries');

        const overflowUrl = `${ORIGIN}/overflow-ABCDEFGH.js`;
        codeCache.failNextPut = new DOMException('full', 'QuotaExceededError');
        answer = (url) =>
          Promise.resolve(makeRes('//overflow', { url, type: 'basic', contentType: 'text/javascript' }));

        const hit = dispatchFetch({ url: overflowUrl });
        assert(hit.res !== null, 'SW handles overflowing code request');
        eq(
          await (await hit.res!).text(),
          '//overflow',
          'page still receives network response when put throws quota error',
        );
        await hit.settled();

        // Half-trim target = Math.floor(13 / 2) = 6 non-page entries kept, 4 oldest non-page evicted, all 3 safe kept.
        eq(codeCache.entries.size, 9, 'QuotaExceededError trims 4 oldest non-page entries and keeps 6 + 3 safe');
        for (const safeUrl of [safeMain, safeBoot, safeLook]) {
          assert(!!(await codeCache.match(safeUrl)), `safePageFiles entry preserved: ${safeUrl}`);
        }
        for (const evicted of extras.slice(0, 4)) {
          eq(await codeCache.match(evicted), undefined, `oldest non-page entry evicted: ${evicted}`);
        }
        for (const retained of extras.slice(4)) {
          assert(!!(await codeCache.match(retained)), `newer non-page entry retained: ${retained}`);
        }
        eq(await codeCache.match(overflowUrl), undefined, 'failed quota write is not cached');
      },
    );

    await testAsync('periodic TRIM_EVERY trim evicts big-data cache down to s.max (10)', async () => {
      const bigData = await cachesStub.open('santiago-map-big-data-v1');
      bigData.entries.clear();

      const seeds = Array.from({ length: 14 }, (_, i) => `${ORIGIN}/seed${String(i).padStart(2, '0')}-0123456789.bin`);
      for (const u of seeds) {
        await bigData.put(u, new Response(`seed:${u}`, { headers: { 'content-type': 'application/octet-stream' } }));
      }
      eq(bigData.entries.size, 14, 'seeded 14 entries (> max 10) in big-data cache');

      answer = (url) =>
        Promise.resolve(makeRes(`bin:${url}`, { url, type: 'basic', contentType: 'application/octet-stream' }));

      // sinceTrim starts primed at TRIM_EVERY - 1 (24), so the very first put hits TRIM_EVERY (25) and trims to 10.
      const triggerUrl = `${ORIGIN}/trigger-0123456789.bin`;
      const firstHit = dispatchFetch({ url: triggerUrl });
      assert(firstHit.res !== null, 'SW handles big-data fetch');
      await firstHit.settled();
      eq(bigData.entries.size, 10, 'first put hits primed TRIM_EVERY and trims big-data to max 10');
      for (const evicted of seeds.slice(0, 5)) {
        eq(await bigData.match(evicted), undefined, `oldest seeded entry evicted: ${evicted}`);
      }
      for (const kept of [...seeds.slice(5), triggerUrl]) {
        assert(!!(await bigData.match(kept)), `newest 10 entry kept: ${kept}`);
      }

      // After reset to 0, 24 subsequent puts do not trim, and the 25th put (TRIM_EVERY = 25) trims back to 10.
      const cadence = Array.from(
        { length: 25 },
        (_, i) => `${ORIGIN}/cadence${String(i + 1).padStart(2, '0')}-0123456789.bin`,
      );
      for (const u of cadence.slice(0, 24)) {
        const h = dispatchFetch({ url: u });
        await h.settled();
      }
      eq(bigData.entries.size, 34, '24 puts after trim do not trigger early trim');

      const trim25 = dispatchFetch({ url: cadence[24] });
      await trim25.settled();
      eq(bigData.entries.size, 10, '25th put hits TRIM_EVERY and trims big-data back down to max 10');
      eq(await bigData.match(cadence[14]), undefined, 'entry outside newest 10 evicted on 25th put');
      for (const kept of cadence.slice(15)) {
        assert(!!(await bigData.match(kept)), `newest 10 cadence entry kept: ${kept}`);
      }
    });
  });
}

// ============================================================================
// 4a. signloc.ts behavioral characterization
// ============================================================================
group('signloc.ts (SIGNLOC)');

type SignLocModule = {
  SIGNLOC: {
    norm(s: string | null | undefined): string;
    parse(text: string): {
      text: string;
      words: string[];
      platforms: string[];
      ranges: [number, number][];
      sectors: string[];
      exit: boolean;
      arrows: boolean;
      platformWord: boolean;
      bare?: boolean;
    };
    match(
      text: string | ReturnType<SignLocModule['SIGNLOC']['parse']>,
      M: unknown,
      opts?: { departures?: { platform?: string | number | null; line?: string | null; to?: string | null }[] | null },
    ): {
      parsed: ReturnType<SignLocModule['SIGNLOC']['parse']>;
      observations: {
        kind: string;
        label: string;
        candidates: { x: number; y: number; li?: number | null; sigma?: number; label?: string }[];
        strength: number;
      }[];
      candidates: { x: number; y: number; li?: number | null; sigma?: number; label?: string }[];
      strength: number;
      explain: string;
    };
    apply(
      filter: { landmark(s: { t: number; candidates?: unknown[]; strength?: number | null }): unknown },
      result: ReturnType<SignLocModule['SIGNLOC']['match']>,
      t: number,
    ): unknown;
  };
};

const { SIGNLOC } = (await loadMod('signloc.ts', SRC_URL)) as SignLocModule;
const { INDOORLOC } = (await loadMod('indoorloc.ts', SRC_URL)) as {
  INDOORLOC: {
    Model(m: StationModel): unknown;
    Filter(
      m: unknown,
      opts?: { particles?: number; seed?: number },
    ): {
      init(where?: { x?: number; y?: number; r?: number; levels?: number[] }): unknown;
      landmark(s: { t: number; candidates?: unknown[]; strength?: number | null }): {
        state: string;
        x?: number;
        y?: number;
        level?: number;
      };
    };
  };
};

test('SIGNLOC.norm() folds diacritics, converts OCR pipes to l, keeps arrows and strips noise', () => {
  eq(SIGNLOC.norm('Zürich HB · G|eis 4 →'), 'zurich hb gleis 4 →', 'diacritics + pipe + arrow');
  eq(SIGNLOC.norm('Ausgänge (Bahnhofplatz)!'), 'ausgange bahnhofplatz', 'punctuation stripped');
  eq(SIGNLOC.norm('  Voies   3–5 / 6  '), 'voies 3–5 / 6', 'whitespace collapsed, dashes/slashes kept');
  eq(SIGNLOC.norm(null), '', 'null -> empty');
  eq(SIGNLOC.norm(undefined), '', 'undefined -> empty');
});

test('SIGNLOC.parse() extracts multilingual platforms, ranges, sectors, bare signs, exits and arrows', () => {
  // German platform + sector
  const p1 = SIGNLOC.parse('Gleis 4 Sektor B');
  deepEq(
    [p1.platforms, p1.sectors, p1.ranges, p1.platformWord, p1.arrows, p1.exit],
    [['4'], ['B'], [], true, false, false],
  );

  // Slash splits into individual platforms, hyphen/en-dash forms range
  deepEq(SIGNLOC.parse('Gleise 3/4').platforms, ['3', '4'], 'slash separates two platforms');
  deepEq(SIGNLOC.parse('Gleise 3/4').ranges, [], 'slash is not a range');
  deepEq(SIGNLOC.parse('Gleise 3–6').ranges, [[3, 6]], 'en-dash range');
  deepEq(SIGNLOC.parse('Voies 1 - 4').ranges, [[1, 4]], 'spaced hyphen range');
  deepEq(SIGNLOC.parse('Voies 1 - 4').platforms, [], 'spaced range endpoints removed from platforms');
  deepEq(SIGNLOC.parse('Binari 2 e 5').platforms, ['2', '5'], 'Italian connector "e"');
  deepEq(SIGNLOC.parse('Tracks 1 and 2').platforms, ['1', '2'], 'English connector "and"');

  // Kante accepts letter refs A-H; other platform words do not
  deepEq(SIGNLOC.parse('Kante B').platforms, ['B'], 'Kante accepts letter platform');
  deepEq(SIGNLOC.parse('Gleis B').platforms, [], 'Gleis ignores letter platform');

  // Sector ranges across languages
  deepEq(SIGNLOC.parse('Voie 3 Secteur A-C').sectors, ['A', 'B', 'C'], 'French sector range');
  deepEq(SIGNLOC.parse('Settori C–D').sectors, ['C', 'D'], 'Italian sector range');

  // Bare shorthand: <=4 words, exactly 1 number and >=1 sector letter, no platform word
  const bare = SIGNLOC.parse('7 B');
  deepEq([bare.platforms, bare.sectors, bare.bare, bare.platformWord], [['7'], ['B'], true, false]);
  const notBare = SIGNLOC.parse('1 2 A');
  eq(notBare.bare, undefined, 'two numbers disables bare shorthand');
  deepEq(notBare.platforms, [], 'non-bare does not invent platforms');

  // Exits and arrows (Unicode & ASCII)
  assert(SIGNLOC.parse('Ausgang Nord →').exit && SIGNLOC.parse('Ausgang Nord →').arrows, 'exit + unicode arrow');
  assert(SIGNLOC.parse('Sortie <-').exit && SIGNLOC.parse('Sortie <-').arrows, 'French exit + ASCII arrow');
  assert(SIGNLOC.parse('Accès ->').exit && SIGNLOC.parse('Accès ->').arrows, 'Accès + ASCII arrow');
});

const miniStation = (): StationModel => ({
  key: 'guard-station',
  name: 'Guard Station',
  built: '2026-11-23',
  attribution: ['test'],
  origin: [7.4391, 46.9488],
  bbox: [-100, -100, 200, 200],
  uics: ['8507000'],
  levels: [
    { id: -1, z: -4.5, name: 'Underpass' },
    { id: 0, z: 0, name: 'Platforms' },
  ],
  areas: [
    {
      level: -1,
      kind: 'floor',
      name: 'Welle',
      ring: [
        [-20, -10],
        [20, -10],
        [20, 10],
        [-20, 10],
      ],
    },
    {
      level: -1,
      kind: 'room',
      name: 'Migros (West)',
      ring: [
        [30, 0],
        [40, 0],
        [40, 10],
        [30, 10],
      ],
    },
    {
      level: -1,
      kind: 'room',
      name: 'Migrolino',
      ring: [
        [50, 0],
        [60, 0],
        [60, 10],
        [50, 10],
      ],
    },
    {
      level: 0,
      kind: 'room',
      name: 'Migrolino',
      ring: [
        [-50, 0],
        [-40, 0],
        [-40, 10],
        [-50, 10],
      ],
    },
  ],
  tracks: [],
  connectors: [],
  stops: [
    { uic: '8507000', ref: '3', mode: 'rail', name: 'Guard Station', level: 0, xy: [0, 0], node: 0, nodes: [0] },
    { uic: '8507000', ref: '4', mode: 'rail', name: 'Guard Station', level: 0, xy: [0, 200], node: 1, nodes: [1] },
    { uic: '8507000', ref: '5', mode: 'rail', name: 'Guard Station', level: 0, xy: [0, 400], node: 2, nodes: [2] },
    { uic: '8507000', ref: '6', mode: 'rail', name: 'Guard Station', level: 0, xy: [80, 400], node: 3, nodes: [3] },
  ],
  props: [
    { kind: 'sector-sign', ref: '3', name: 'A', level: 0, xy: [-15, 0] },
    { kind: 'sector-sign', ref: '3', name: 'B', level: 0, xy: [15, 0] },
    { kind: 'sector-sign', ref: '4', name: 'A', level: 0, xy: [0, 200] },
  ],
  entrances: [{ name: 'Bahnhofplatz', level: 0, xy: [-70, 0], node: 0 }],
  pois: [],
  graph: {
    nodes: [
      [0, 0, 0], // 0: platform 3 (level 0)
      [0, 200, 0], // 1: platform 4 (level 0, >160m from platform 3)
      [0, 400, 0], // 2: platform 5 (level 0, >160m from platform 4)
      [80, 400, 0], // 3: platform 6 (level 0)
      [5, 0, -1], // 4: underpass bottom of stairs to platform 3
      [15, 0, -1], // 5: close second stairs bottom (<40m from node 4 -> deduplicated)
      [5, 200, -1], // 6: underpass bottom of escalator to platform 4
      [5, 400, -1], // 7: underpass bottom of lift to platform 5
      [60, 0, -1], // 8: ramp bottom to platform 3 (ek=4 -> ignored for direction)
      [25, 0, 0], // 9: same-level walk point on platform 3
    ],
    edges: [
      { a: 0, b: 4, kind: 'stairs', len: 8 },
      { a: 0, b: 5, kind: 'stairs', len: 16 },
      { a: 1, b: 6, kind: 'escalator', len: 8 },
      { a: 2, b: 7, kind: 'elevator', len: 5 },
      { a: 0, b: 8, kind: 'ramp', len: 60 },
      { a: 0, b: 9, kind: 'walk', len: 25 },
      { a: 4, b: 6, kind: 'walk', len: 200 },
      { a: 6, b: 7, kind: 'walk', len: 200 },
    ],
  },
});

test('SIGNLOC.match() resolves platforms, sectors, directional connectors, places, fuzzy typos & departure boards', () => {
  const M = INDOORLOC.Model(miniStation());

  // Platform + sector: tightest sigma (15) and highest strength (0.9)
  const ps = SIGNLOC.match('Gleis 3 Sektor B', M);
  eq(ps.observations.length, 1, 'one platform+sector observation');
  eq(ps.observations[0].kind, 'platform');
  eq(ps.observations[0].label, 'On platform 3, sector B');
  near(ps.strength, 0.9, 1e-9, 'single platform + sector strength');
  eq(ps.candidates.length, 1);
  deepEq([ps.candidates[0].x, ps.candidates[0].y, ps.candidates[0].sigma], [15, 0, 15]);

  // Platform without sector: uses platform sectors (sigma 35) if present, else platform landmark (sigma 40)
  const pWithSec = SIGNLOC.match('Gleis 3', M);
  eq(pWithSec.candidates.length, 2, 'platform 3 expands to its 2 sectors');
  eq(pWithSec.candidates[0].sigma, 35, 'sector fallback sigma 35');
  near(pWithSec.strength, 0.75, 1e-9);

  const pNoSec = SIGNLOC.match('Gleis 5', M);
  eq(pNoSec.candidates.length, 1, 'platform 5 uses platform landmark');
  eq(pNoSec.candidates[0].sigma, 40, 'no-sector platform sigma 40');

  // Two platforms without arrows: strength scaled by 0.7
  const twoPlats = SIGNLOC.match('Gleis 3/4', M);
  eq(twoPlats.observations[0].label, 'On platform 3 or 4');
  near(twoPlats.strength, 0.75 * 0.7, 1e-9, 'two-platform strength');

  // Unknown platform produces no observations
  const unknown = SIGNLOC.match('Gleis 99', M);
  eq(unknown.observations.length, 0);
  eq(unknown.strength, 0);
  eq(unknown.explain, 'Nothing on this sign matches this station');

  // Directional arrow -> underpass endpoints of stairs/escalator/lift only, deduplicated within 40m, excluding ramp/walk
  const dir1 = SIGNLOC.match('Gleis 3 →', M);
  eq(dir1.observations[0].kind, 'direction');
  eq(dir1.observations[0].label, 'Sign to platform 3: near the way there');
  near(dir1.strength, 0.35, 1e-9);
  eq(dir1.candidates.length, 1, 'second close stairs deduplicated and ramp/same-level walk excluded');
  deepEq([dir1.candidates[0].x, dir1.candidates[0].y, dir1.candidates[0].li, dir1.candidates[0].sigma], [5, 0, 0, 25]);

  // Range >3 platforms formats label with en-dash ("3–6")
  const dirRange = SIGNLOC.match('Gleise 3-6', M);
  eq(dirRange.observations[0].kind, 'direction');
  eq(dirRange.observations[0].label, 'Sign to platforms 3–6: near the way there');
  assert(dirRange.candidates.length >= 3, 'collects vertical connectors for platforms 3, 4, 5');

  // Named places: exit without vs with exit keyword, passage, parenthetical shop, multi-occurrence shop
  const exitDirect = SIGNLOC.match('Bahnhofplatz', M);
  eq(exitDirect.observations[0].label, 'Exit “Bahnhofplatz”');
  eq(exitDirect.candidates[0].sigma, 30);
  near(exitDirect.strength, 0.5, 1e-9);

  const exitSign = SIGNLOC.match('Ausgang Bahnhofplatz', M);
  eq(exitSign.observations[0].label, 'Sign to exit “Bahnhofplatz”');
  eq(exitSign.candidates[0].sigma, 60);
  near(exitSign.strength, 0.3, 1e-9);

  const passage = SIGNLOC.match('Welle', M);
  eq(passage.observations[0].label, 'Passage “Welle”');
  eq(passage.candidates[0].sigma, 40);
  near(passage.strength, 0.55, 1e-9);

  const shop = SIGNLOC.match('Migros', M);
  eq(shop.observations[0].label, 'Shop/service “Migros (West)”', 'parenthetical stripped for matching');
  eq(shop.candidates[0].sigma, 25);

  const multi = SIGNLOC.match('Migrolino', M);
  eq(multi.observations[0].label, 'Shop/service “Migrolino” (2 places)');
  near(multi.strength, 0.5 / Math.sqrt(2), 1e-9, 'strength divided by sqrt(n)');

  // Fuzzy OCR typo match (>=0.82) vs too distant (<0.82)
  const fuzzy = SIGNLOC.match('Bahnhofplaz', M);
  eq(fuzzy.observations[0].kind, 'exit', '1-char typo on 12-char name matches');
  near(fuzzy.strength, 0.5 * (11 / 12), 1e-9, 'fuzzy strength scaled by similarity');
  eq(SIGNLOC.match('Bahnhxxyz', M).observations.length, 0, 'distant typo does not match');

  // Departure board matching
  const deps = [
    { platform: '99', line: 'IC 1', to: 'Zürich HB' },
    { platform: '4', line: 'IC 8', to: 'Zürich HB' },
    { platform: '3', line: 'IC 1', to: 'Zürich HB' },
  ];
  const board = SIGNLOC.match('IC 1 Zürich HB 08:02', M, { departures: deps });
  eq(board.observations[0].kind, 'board');
  eq(board.observations[0].label, 'Departure board: IC 1 to Zürich HB → platform 3');
  eq(board.candidates[0].sigma, 45);
  near(board.strength, 0.5, 1e-9);

  // Multi-observation descending strength sort & pre-parsed SignLocParse equivalence
  const combo = SIGNLOC.match('Gleis 3 Sektor B · Welle', M);
  eq(combo.observations.length, 2);
  assert(combo.observations[0].strength > combo.observations[1].strength, 'sorted descending by strength');
  eq(combo.explain, 'On platform 3, sector B · Passage “Welle”');
  deepEq(SIGNLOC.match(SIGNLOC.parse('Gleis 3 Sektor B · Welle'), M), combo, 'pre-parsed input matches string input');
});

test('SIGNLOC.apply() feeds observations in order to IndoorFilter and converges a real seeded filter', () => {
  const M = INDOORLOC.Model(miniStation());
  const empty = SIGNLOC.match('Unrelated text', M);
  const calls: { t: number; count: number; strength: number | null | undefined }[] = [];
  const spyFilter = {
    landmark(s: { t: number; candidates?: unknown[]; strength?: number | null }) {
      calls.push({ t: s.t, count: s.candidates?.length ?? 0, strength: s.strength });
      return { state: 'tracking', n: calls.length };
    },
  };

  eq(SIGNLOC.apply(spyFilter, empty, 10), null, 'empty match returns null');
  eq(calls.length, 0, 'empty match does not call filter.landmark');

  const combo = SIGNLOC.match('Gleis 3 Sektor B · Welle', M);
  const applied = SIGNLOC.apply(spyFilter, combo, 25) as { state: string; n: number };
  eq(calls.length, 2, 'invokes landmark once per observation');
  deepEq(
    calls.map((c) => [c.t, c.strength]),
    [
      [25, 0.9],
      [25, 0.55],
    ],
    'passes timestamp and observation strengths in descending order',
  );
  eq(applied.n, 2, 'returns final estimate');

  // End-to-end deterministic real filter update
  const filter = INDOORLOC.Filter(M, { particles: 200, seed: 42 });
  filter.init({});
  const est = SIGNLOC.apply(filter, SIGNLOC.match('Gleis 3 Sektor B', M), 2) as {
    state: string;
    x: number;
    y: number;
    level: number;
  };
  eq(est.state, 'tracking', 'real filter tracks after sign observation');
  eq(est.level, 0, 'real filter converges to platform level 0');
  assert(
    Math.hypot(est.x - 15, est.y - 0) < 25,
    `converges near sector B (got ${est.x.toFixed(1)}, ${est.y.toFixed(1)})`,
  );
});

// ============================================================================
// 4b. engine-walk.ts behavioral characterization
// ============================================================================
group('engine-walk.ts (walkParts & routed)');

const { walkParts, routed } = (await loadMod('engine-walk.ts', SRC_URL)) as {
  walkParts(leg: Walk): {
    lines: LngLat[][];
    walks: {
      coords: LngLat[];
      levels: (number | null)[];
      steps: null;
      dist: number | null;
      dirs: { kind: string; text: string; coords: LngLat[]; connector?: string; from?: number; to?: number }[];
      net: boolean;
      door: { ll: LngLat; type: string; addr: string } | null;
      facts: {
        stairsUp: number;
        stairsDown: number;
        escalators: number;
        lifts: number;
        stepFree: boolean;
        approximate: boolean;
      };
      climb?: number;
      approxTo?: number | null;
      approxFrom?: number | null;
      approx?: boolean;
      covered?: { kind: string; from: number; to: number; coords: LngLat[] }[];
    }[];
    floors: { at: LngLat; from: number; to: number; connector?: string }[];
  };
  routed(leg: Walk):
    | (ReturnType<typeof walkParts>['walks'][0] & {
        noPath?: boolean;
        floors: { at: LngLat; from: number; to: number; connector?: string }[];
        walkS: number;
      })
    | null;
};

const P0: LngLat = [7.4391, 46.9488];
type WalkInit = Omit<Exclude<MessageInitShape<typeof WalkSchema>, { $typeName: string }>, 'geometry'>;
const mkWalk = (pts: LngLat[], init: WalkInit = {}): Walk =>
  create(WalkSchema, {
    kind: WalkKind.DIRECT,
    durationS: 120,
    distanceM: 150,
    approximate: false,
    geometry: pathOf(pts),
    ...init,
  });

test('routed() returns null for <2 points and emits straight walk for approximate legs', () => {
  eq(routed(mkWalk([])), null, 'empty geometry -> null');
  eq(routed(mkWalk([P0])), null, 'single-point geometry -> null');

  const pts = [P0, east(P0, 80)];
  const approx = routed(
    mkWalk(pts, {
      approximate: true,
      durationS: 75,
      distanceM: 80,
      steps: [
        { kind: WalkStepKind.STAIRS_UP, text: 'Stairs', distM: 10, durS: 15, from: 0, to: 1, level: 0, toLevel: 1 },
      ],
    }),
  );
  assert(approx !== null, 'approximate walk returns object');
  eq(approx!.approx, true, 'approx flag set');
  eq(approx!.noPath, true, 'noPath flag set');
  eq(approx!.dist, 80, 'keeps distanceM');
  eq(approx!.walkS, 75, 'keeps durationS as walkS');
  deepEq(approx!.floors, [], 'approximate walk suppresses floors');
  eq(approx!.facts.approximate, true, 'facts marks approximate');
});

test('walkParts() maps vertical connectors, interpolates flight levels, extracts floors, facts, climb & covered', () => {
  const pts: LngLat[] = [0, 20, 30, 40, 50, 60, 70, 80].map((m) => east(P0, m));
  const leg = mkWalk(pts, {
    durationS: 140,
    distanceM: 80,
    climbM: 9,
    stairsUp: 18,
    stairsDown: 0,
    escalators: 1,
    lifts: 2,
    stepFree: false,
    levels: [0, 0, null, 1, 0, 0, -1, 0].map((l) => (l == null ? {} : { level: l })),
    covered: [
      { kind: CoverKind.ARCADE, from: 0, to: 2 },
      { kind: CoverKind.INDOORS, from: 4, to: 7 },
    ],
    steps: [
      { kind: WalkStepKind.DEPART, text: 'Head east', distM: 20, durS: 15, from: 0, to: 1 },
      { kind: WalkStepKind.STAIRS_UP, text: 'Up stairs', distM: 20, durS: 25, from: 1, to: 3, level: 0, toLevel: 1 },
      {
        kind: WalkStepKind.ESCALATOR_DOWN,
        text: 'Down escalator',
        distM: 10,
        durS: 15,
        from: 3,
        to: 4,
        level: 1,
        toLevel: 0,
      },
      { kind: WalkStepKind.RAMP_UP, text: 'Ramp', distM: 10, durS: 10, from: 4, to: 5 },
      { kind: WalkStepKind.LIFT, text: 'Lift down', distM: 10, durS: 20, from: 5, to: 6, level: 0, toLevel: -1 },
      { kind: WalkStepKind.LIFT, text: 'Lift up', distM: 10, durS: 20, from: 6, to: 7, level: -1, toLevel: 0 },
      { kind: WalkStepKind.ARRIVE, text: 'Arrive', distM: 0, durS: 0, from: 7, to: 7 },
    ],
  });

  const { lines, walks, floors } = walkParts(leg);
  eq(lines.length, 1);
  const w = walks[0];
  eq(w.dirs.length, 6, 'ARRIVE step is omitted');
  deepEq(
    w.dirs.map((d) => [d.kind, d.connector ?? null, d.from ?? null, d.to ?? null]),
    [
      ['depart', null, null, null],
      ['stairs-up', 'stairs', 0, 1],
      ['stairs-down', 'escalator', 1, 0],
      ['stairs-up', 'ramp', null, null],
      ['stairs-down', 'lift', 0, -1],
      ['stairs-up', 'lift', -1, 0],
    ],
    'maps flat and vertical step kinds and lift directions',
  );
  near(w.levels[2]!, 0.5, 0.02, 'midpoint of equal-length stair flight interpolated to level 0.5');
  eq(w.levels[3], 1, 'flight end snaps exactly to target level');
  eq(floors.length, 4, 'floors includes every dir with a floor change');
  deepEq(
    floors.map((f) => [f.from, f.to, f.connector]),
    [
      [0, 1, 'stairs'],
      [1, 0, 'escalator'],
      [0, -1, 'lift'],
      [-1, 0, 'lift'],
    ],
    'floor changes record from, to and connector',
  );
  eq(w.climb, 9, 'climbM forwarded when > 0');
  deepEq(
    w.facts,
    { stairsUp: 18, stairsDown: 0, escalators: 1, lifts: 2, stepFree: false, approximate: false },
    'factsOf forwarded',
  );
  deepEq(
    w.covered!.map((c) => [c.kind, c.from, c.to, c.coords.length]),
    [
      ['arcade', 0, 2, 3],
      ['indoors', 4, 7, 4],
    ],
    'covered spans mapped with wordOf and sliced coords',
  );

  // climb omitted when climbM is 0
  eq(walkParts(mkWalk([P0, east(P0, 20)], { climbM: 0 })).walks[0].climb, undefined, 'zero climbM omitted');
});

test('walkParts() handles partial and full approxStart/approxEnd spans and vertical zero-distance climbs', () => {
  const pts: LngLat[] = [0, 30, 60, 100, 140].map((m) => east(P0, m));
  const partial = walkParts(
    mkWalk(pts, {
      approxStart: 1,
      approxEnd: 3,
      steps: [
        { kind: WalkStepKind.DEPART, text: 'Unmapped head', distM: 30, durS: 20, from: 0, to: 1 },
        { kind: WalkStepKind.WALK, text: 'Mapped middle', distM: 70, durS: 50, from: 1, to: 3 },
        { kind: WalkStepKind.WALK, text: 'Unmapped tail', distM: 40, durS: 30, from: 3, to: 4 },
      ],
    }),
  ).walks[0];
  eq(partial.approxTo, 1);
  eq(partial.approxFrom, 3);
  eq(partial.approx, undefined, 'partial unmapped walk is not marked fully approx');
  deepEq(
    partial.dirs.map((d) => [d.kind, d.text]),
    [
      ['depart', 'Walk about 30 m where no way is mapped'],
      ['walk', 'Mapped middle'],
      ['walk', 'Then about 40 m where no way is mapped'],
    ],
    'drops out-of-range flat steps, downgrades depart, and wraps head/tail notices',
  );

  // Fully unmapped when approxStart meets approxEnd
  const full = walkParts(
    mkWalk(pts, {
      approxStart: 2,
      approxEnd: 2,
      steps: [{ kind: WalkStepKind.DEPART, text: 'Anything', distM: 140, durS: 100, from: 0, to: 4 }],
    }),
  ).walks[0];
  eq(full.approx, true, 'empty routed span collapses to approx: true');
  eq(full.dirs.length, 1);
  eq(full.dirs[0].kind, 'depart');
  assert(
    full.dirs[0].text.startsWith('Walk about 140 m where no way is mapped'),
    `full approx text: ${full.dirs[0].text}`,
  );

  // Zero horizontal distance between approxStart and approxEnd BUT climbs across levels -> stays routed!
  const liftPts: LngLat[] = [P0, east(P0, 20), east(P0, 20), east(P0, 40)];
  const verticalOnly = walkParts(
    mkWalk(liftPts, {
      approxStart: 1,
      approxEnd: 2,
      levels: [0, 0, 1, 1].map((level) => ({ level })),
      steps: [{ kind: WalkStepKind.LIFT, text: 'Take lift', distM: 0, durS: 20, from: 1, to: 2, level: 0, toLevel: 1 }],
    }),
  ).walks[0];
  eq(verticalOnly.approx, undefined, 'zero-horizontal floor climb prevents collapsing to all-approx');
  assert(
    verticalOnly.dirs.some((d) => d.kind === 'stairs-up' && d.connector === 'lift'),
    'vertical lift step preserved',
  );
});

test('walkParts() suppresses unreliable transfer distance and emits door, noStepFreeDoor & flatter notices', () => {
  const pts = [P0, east(P0, 100)];

  // Transfer or officialMinS with step durations exceeding durationS + 150 suppresses dist -> null
  const longTransfer = walkParts(
    mkWalk(pts, {
      kind: WalkKind.TRANSFER,
      durationS: 120,
      distanceM: 350,
      steps: [{ kind: WalkStepKind.WALK, text: 'Walk', distM: 350, durS: 271, from: 0, to: 1 }],
    }),
  ).walks[0];
  eq(longTransfer.dist, null, 'transfer with pathS > durationS + 150 suppresses dist');

  const officialWalk = walkParts(
    mkWalk(pts, {
      kind: WalkKind.DIRECT,
      officialMinS: 180,
      durationS: 120,
      distanceM: 350,
      steps: [{ kind: WalkStepKind.WALK, text: 'Walk', distM: 350, durS: 280, from: 0, to: 1 }],
    }),
  ).walks[0];
  eq(officialWalk.dist, null, 'officialMinS with pathS > durationS + 150 suppresses dist');

  const normalDirect = walkParts(
    mkWalk(pts, {
      kind: WalkKind.DIRECT,
      durationS: 120,
      distanceM: 350,
      steps: [{ kind: WalkStepKind.WALK, text: 'Walk', distM: 350, durS: 300, from: 0, to: 1 }],
    }),
  ).walks[0];
  eq(normalDirect.dist, 350, 'direct walk without officialMinS keeps distanceM');

  const withinSlackTransfer = walkParts(
    mkWalk(pts, {
      kind: WalkKind.TRANSFER,
      durationS: 120,
      distanceM: 200,
      steps: [{ kind: WalkStepKind.WALK, text: 'Walk', distM: 200, durS: 270, from: 0, to: 1 }],
    }),
  ).walks[0];
  eq(withinSlackTransfer.dist, 200, 'transfer at exact threshold (durationS + 150) keeps distanceM');

  // Door variants, noStepFreeDoor & flatter hint
  const withAddrDoor = walkParts(
    mkWalk(pts, {
      noStepFreeDoor: true,
      door: { pos: coord(pts[1]), kind: DoorKind.ADDRESS, addr: 'Kramgasse 12' },
      flatter: { lessClimbM: 18, extraS: 120 },
      steps: [{ kind: WalkStepKind.DEPART, text: 'Walk along street', distM: 100, durS: 80, from: 0, to: 1 }],
    }),
  ).walks[0];
  deepEq(
    withAddrDoor.dirs.map((d) => d.text),
    [
      'There is time for a flatter way: 18 m less uphill, 2 min longer',
      'Walk along street',
      'No step-free entrance is mapped for this building',
      'In at the entrance, Kramgasse 12',
    ],
    'flatter prepended, noStepFreeDoor and addressed door appended',
  );
  eq(withAddrDoor.door?.type, 'address');

  const mainDoorShortFlatter = walkParts(
    mkWalk(pts, {
      door: { pos: coord(pts[1]), kind: DoorKind.MAIN },
      flatter: { lessClimbM: 12, extraS: 20 },
      steps: [{ kind: WalkStepKind.DEPART, text: 'Walk', distM: 100, durS: 80, from: 0, to: 1 }],
    }),
  ).walks[0];
  eq(
    mainDoorShortFlatter.dirs[0].text,
    'There is time for a flatter way: 12 m less uphill',
    '<1 min extra omits duration',
  );
  eq(mainDoorShortFlatter.dirs.at(-1)!.text, 'In at the main entrance', 'DoorKind.MAIN message');

  const genericDoor = walkParts(
    mkWalk(pts, {
      door: { pos: coord(pts[1]), kind: DoorKind.YES },
      steps: [{ kind: WalkStepKind.DEPART, text: 'Walk', distM: 100, durS: 80, from: 0, to: 1 }],
    }),
  ).walks[0];
  eq(genericDoor.dirs.at(-1)!.text, 'In at the door marked on the map', 'generic door message');

  const flatterEmpty = walkParts(mkWalk(pts, { flatter: { lessClimbM: 10, extraS: 60 }, steps: [] })).walks[0];
  deepEq(flatterEmpty.dirs, [], 'flatter is not emitted when walk has no dirs');
});

finish('baseline_guards');
