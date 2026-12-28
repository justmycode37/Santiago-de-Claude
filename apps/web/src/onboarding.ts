// Optional introduction: welcome, Bern tram demo, walking speed & access questions, then the map.
import * as maplibregl from 'maplibre-gl';
import { SETTINGS, type Settings } from './settings.ts';
import { LAYERS } from './layers.ts';
import { STYLES, STYLE_URL, makeDarkStyle, roadNumberPlate } from './map-style.ts';
import { ONBOARDING_KEY } from './onboarding-key.ts';
export { ONBOARDING_KEY };
import { stationFrame } from './geo.ts';
import { cumLength, nearestOnLine, pointAtLength } from './geom2d.ts';
import { mk } from './dom.ts';
import { lookIs13 } from './shell/look.ts';

type NeedKey = 'wheelchair' | 'stepFree' | 'fewerStairs' | 'noEscalators' | 'lowVision';
type Act = 1 | 2 | 3;
type PageName = 'welcome' | 'demo' | 'speed' | 'access';
type XY = [x: number, y: number];
interface Demo {
  over: Promise<'finished' | 'skipped' | 'unavailable'>;
  close(): void;
  next(): boolean;
}
type Line = ReturnType<typeof byLength>;
type Clock = ReturnType<typeof makeClock>;
const html = document.documentElement,
  reducedMotion = () => !!matchMedia?.('(prefers-reduced-motion: reduce)').matches;
const SPEED_NOTES = [
  'A careful pace, or with small children',
  'A stroll',
  'The pace timetables assume',
  'Walking with a purpose',
  'Almost a jog',
];
const SPEEDS = SETTINGS.speedPresets.map((s, i, all) => ({
  ...s,
  note: all.length === SPEED_NOTES.length ? SPEED_NOTES[i] : '',
}));
const NEEDS: readonly [NeedKey, string, string, string, string][] = [
  [
    'wheelchair',
    'navy',
    'I use a wheelchair',
    'Step-free routes that also avoid barriers a wheelchair can’t pass.',
    '<circle cx="10" cy="4.5" r="1.7" fill="currentColor" stroke="none" /><path d="M10 8v6h5.5l2.5 5M10 10.8h4.5M7.3 12.2a5 5 0 1 0 5.9 7" />',
  ],
  [
    'stepFree',
    'sun',
    'I can’t take stairs or escalators',
    'For example with a pushchair, a walking aid or heavy luggage.',
    '<path d="M3 18.5h18V9.5z" />',
  ],
  [
    'fewerStairs',
    'tang',
    'Stairs are hard for me',
    'Takes a lift or ramp when the detour is small.',
    '<path d="M4 20h5v-5h5v-5h5V5" />',
  ],
  ['noEscalators', 'rose', 'I avoid escalators', '', '<path d="M3 15.5h4.5L15 7h6M3 20h6.5L17 11.5h4" />'],
  [
    'lowVision',
    'rose',
    'I’m blind or have low vision',
    'Events and groups for you, with the Community events add-on. Doesn’t change routes yet.',
    '<path d="M2.5 12S6 5.5 12 5.5 21.5 12 21.5 12 18 18.5 12 18.5 2.5 12 2.5 12z" /><circle cx="12" cy="12" r="3" />',
  ],
];
const impliedBy: Partial<Record<NeedKey, (p: Settings) => boolean>> = {
  stepFree: (p) => p.wheelchair,
  fewerStairs: (p) => p.stepFree,
  noEscalators: (p) => p.stepFree,
};
const WALK_1: XY[] = [
  [-68.8, -200.8],
  [-78.4, -198.5],
  [-85.7, -204.2],
  [-93, -202.3],
  [-94.1, -202.8],
  [-98.6, -207.9],
  [-99.9, -210.4],
];
const WALK_3: XY[] = [
  [120.3, -126.7],
  [118.7, -120.3],
  [117.6, -116.1],
  [116.8, -113.1],
  [116.6, -112.4],
  [116.4, -108.7],
  [103.6, -104.1],
  [100, -93.2],
  [94.9, -84.9],
  [94.9, -83.1],
  [94.3, -81.3],
  [93.3, -80.1],
  [86, -66],
  [79.4, -53.1],
  [75.8, -38.9],
];
const TRACK: XY[] = [
  [-124.94, -292.28],
  [-101.92, -209.02],
  [-98.92, -201.22],
  [-96.81, -197.73],
  [-93.51, -193.85],
  [-88.1, -189.5],
  [-81.77, -185.81],
  [-68.47, -179.57],
  [-60.85, -176.88],
  [-51.79, -174.12],
  [-32.43, -169.1],
  [6.48, -159.55],
  [45.36, -150.04],
  [61.27, -145.76],
  [75.1, -141.14],
  [141.57, -117.85],
  [181.2, -104.6],
];
const MODEL = stationFrame([7.4391, 46.9488]),
  toLngLat = (p: XY): [number, number] => MODEL.toLL(p[0], p[1]);
const clamp = (v: number, a: number, b: number) => Math.max(a, Math.min(b, v));
const smooth = (t: number, u = clamp(t, 0, 1)) => u * u * u * (u * (u * 6 - 15) + 10);
const gentle = (t: number, u = clamp(t, 0, 1)) => u * u * (3 - 2 * u);
function byLength(line: XY[]) {
  const cum = cumLength(line),
    total = cum[cum.length - 1],
    at = (s: number): XY => pointAtLength(line, cum, clamp(s, 0, total)) as XY;
  return {
    total,
    at,
    nearest: (p: XY) => nearestOnLine(line, cum, p[0], p[1])?.s ?? 0,
    bearing: (s: number, a = at(s - 4), b = at(s + 4)) => (Math.atan2(b[0] - a[0], b[1] - a[1]) * 180) / Math.PI,
  };
}
const track = byLength(TRACK),
  walk1 = byLength(WALK_1),
  walk3 = byLength(WALK_3);
const S0 = track.nearest([-102.4, -207.2]) - 9,
  S1 = track.nearest([113, -127.9]) - 9;
const LINE = '9',
  WALK_MS = 1.3,
  SPEED_1 = 1.5,
  SPEED_3 = 1.9,
  Z_WALK = 18.6,
  Z_RIDE = 17.7,
  LOAD_MS = 12000,
  PACE = 3,
  FAST = 2;
const svg = (inner: string) => `<svg viewBox="0 0 24 24" aria-hidden="true">${inner}</svg>`;
const ICONS = {
  walk: svg(
    '<circle cx="12.5" cy="4.6" r="1.8" fill="currentColor" stroke="none" />' +
      '<path d="M12.5 8.2l-2.6 5 3.1 2.6.6 5M9.9 13.2l-1.2 3.6-2.4 3M12.5 8.2l3.2 2.6 2.8.6M12.3 8.4l-3.6 1.4-.9 3" />',
  ),
  tram: svg(
    '<rect x="5.5" y="5" width="13" height="12.5" rx="3" /><path d="M5.5 11.5h13M9 20.5l1.5-3M15 20.5l-1.5-3M9 5l3-2.5L15 5" />' +
      '<circle cx="9" cy="14.5" r=".9" fill="currentColor" stroke="none" /><circle cx="15" cy="14.5" r=".9" fill="currentColor" stroke="none" />',
  ),
  wait: svg('<circle cx="12" cy="12" r="8.5" /><path d="M12 7.5V12l3 2" />'),
  off: svg(
    '<path d="M12 21s-6.5-5.6-6.5-10.5a6.5 6.5 0 0 1 13 0C18.5 15.4 12 21 12 21z" /><circle cx="12" cy="10.5" r="2.4" />',
  ),
};
const CARDS = {
  walk1: ['walk', 'Walk to tram platform B', `Across Hirschengraben, 40 m. Tram ${LINE} comes in 1 min`],
  wait: ['wait', `Waiting for tram ${LINE}`, 'Bern, Hirschengraben, platform B'],
  ride: ['tram', `You’re on tram ${LINE}`, 'The app noticed that you got on. Next stop: Bern, Bahnhof'],
  there: ['off', 'Bern, Bahnhof: get off here', 'Then a short walk to the main entrance of the station'],
  walk3: ['walk', 'Walk to the main entrance', 'Across Bahnhofplatz and under the Baldachin, 100 m'],
  done: ['off', 'You have arrived', 'Bern main station, main entrance'],
} as const satisfies Record<string, readonly [keyof typeof ICONS, string, string]>;
const ACT_SAYS = [
  '',
  'Walking across Hirschengraben to the tram stop.',
  'On tram 9 to Bern, Bahnhof. The app noticed that you got on.',
  'Walking from the tram stop to the main entrance of the station.',
];
function makeClock() {
  const waits = new Set<{ left: number; ok: () => void }>(),
    timers: number[] = [];
  let rate = PACE,
    dead = false,
    last = performance.now();
  const id = window.setInterval(() => {
    const now = performance.now(),
      dt = Math.min(250, now - last) * rate;
    last = now;
    for (const w of [...waits])
      if ((w.left -= dt) <= 0) {
        waits.delete(w);
        w.ok();
      }
  }, 40);
  return {
    rate: () => rate,
    set: (r: number) => {
      rate = r;
    },
    wait: (ms: number) =>
      new Promise<void>((ok) => {
        if (!dead) waits.add({ left: ms, ok });
      }),
    real: (ms: number) =>
      new Promise<void>((ok) => {
        if (!dead) timers.push(window.setTimeout(ok, ms));
      }),
    stop() {
      dead = true;
      clearInterval(id);
      waits.clear();
      timers.forEach(clearTimeout);
    },
  };
}
function makeTrip(host: HTMLElement, clock: Clock) {
  const box = Object.assign(mk('div', 'ob-trip'), {
    innerHTML:
      '<div class="ob-trip-map"></div><div class="ob-card" role="status"><span class="ob-card-ic"></span><span class="ob-card-t"><b></b><small></small></span></div>',
  });
  host.appendChild(box);
  const card = box.querySelector<HTMLElement>('.ob-card')!,
    icEl = card.querySelector('.ob-card-ic')!,
    titleEl = card.querySelector('b')!,
    subEl = card.querySelector('small')!;
  const showCard = (k: keyof typeof CARDS) => {
    const [kind, title, sub] = CARDS[k];
    [card.dataset.kind, icEl.innerHTML, titleEl.textContent, subEl.textContent] = [kind, ICONS[kind], title, sub];
  };
  showCard('walk1');
  let map: maplibregl.Map | null = null,
    puck: maplibregl.Marker | null = null,
    puckEl: HTMLElement | null = null;
  let raf = 0,
    dead = false,
    settled = false,
    loaded = false,
    tiled = false,
    cam: { c: XY; b: number } | null = null;
  let resolveReady!: (ok: boolean) => void;
  const ready = new Promise<boolean>((r) => {
    resolveReady = r;
  });
  const dropMap = () => {
    try {
      map?.remove();
    } catch {
      /* ignore */
    }
    map = null;
  };
  const place = (you: XY, center: XY, zoom: number, bearing: number) => {
    if (!map) return;
    puck?.setLngLat(toLngLat(you));
    map.jumpTo({ center: toLngLat(center), zoom, bearing, pitch: 54 });
    cam = { c: center, b: bearing };
  };
  const view = (line: Line, s: number, ahead: number, zoom: number, bearing: number) =>
    place(line.at(s), line.at(s + ahead), zoom, bearing);
  const asTram = (on: boolean) => puckEl?.classList.toggle('tram', on);
  const settle = (ok: boolean) => {
    if (settled) return;
    settled = true;
    clearTimeout(timer);
    if (!ok) {
      dropMap();
      puck = puckEl = null;
    }
    resolveReady(ok);
  };
  const timer = window.setTimeout(() => settle(false), LOAD_MS),
    both = () => {
      if (loaded && tiled) settle(true);
    };
  try {
    const dark = html.dataset.theme === 'dark',
      have = STYLES[dark ? 'dark' : 'light'];
    const loadStyle = have
      ? Promise.resolve(have)
      : fetch(STYLE_URL)
          .then((r) => r.json())
          .then((base) => {
            try {
              return dark ? makeDarkStyle(base) : base;
            } catch {
              return base;
            }
          });
    loadStyle
      .then((st) => {
        if (dead || settled) return settle(false);
        map = new maplibregl.Map({
          container: box.querySelector<HTMLElement>('.ob-trip-map')!,
          style: st,
          interactive: false,
          attributionControl: false,
          center: toLngLat(walk1.at(8)),
          zoom: Z_WALK,
          bearing: walk1.bearing(4),
          pitch: 54,
          maxPitch: 60,
          pixelRatio: Math.min(window.devicePixelRatio || 1, 2),
          fadeDuration: 0,
          refreshExpiredTiles: false,
        });
        map.on('error', () => {});
        map.setMissingStyleImageResolver((id) => {
          const s = !map || map.hasImage(id) ? null : roadNumberPlate(id);
          if (s) map!.addImage(id, s.data, { pixelRatio: s.ratio });
        });
        map.on('sourcedata', (e) => {
          if (tiled || !(e as { tile?: unknown }).tile || String(e.sourceId).startsWith('ob-')) return;
          tiled = true;
          both();
        });
        map.once('load', () => {
          if (dead || settled || !map) return settle(false);
          const m = map;
          try {
            const flat = (st.layers as maplibregl.LayerSpecification[]).find(
              (l) => l.type === 'fill' && 'source-layer' in l && l['source-layer'] === 'building',
            ) as { source: string } | undefined;
            if (flat)
              m.addLayer({
                id: 'ob-trip-houses',
                type: 'fill-extrusion',
                source: flat.source,
                'source-layer': 'building',
                minzoom: 15,
                paint: {
                  'fill-extrusion-color': lookIs13() ? (dark ? '#333333' : '#ECECEC') : dark ? '#3a3d47' : '#e9e6e0',
                  'fill-extrusion-opacity': 0.94,
                  'fill-extrusion-height': ['coalesce', ['get', 'render_height'], ['get', 'height'], 15],
                },
              });
          } catch {
            /* ignore */
          }
          const layout = { 'line-cap': 'round', 'line-join': 'round' } as const;
          const addLine = (
            id: string,
            coords: [number, number][],
            color: string,
            width: number,
            edge: string,
            edgeWidth: number,
          ) => {
            m.addSource(id, {
              type: 'geojson',
              data: { type: 'Feature', properties: {}, geometry: { type: 'LineString', coordinates: coords } },
            });
            for (const [s, c, w] of [
              ['-case', edge, edgeWidth],
              ['-line', color, width],
            ] as const)
              m.addLayer({ id: id + s, type: 'line', source: id, layout, paint: { 'line-color': c, 'line-width': w } });
          };
          const ride = Array.from({ length: Math.floor((S1 - S0 + 56) / 2) + 1 }, (_, i) =>
            toLngLat(track.at(S0 - 30 + i * 2)),
          );
          addLine('ob-ride', ride, '#d6001c', 6.5, dark ? '#1c1c1e' : '#ffffff', 11);
          for (const [id, w] of [
            ['ob-walk1', WALK_1],
            ['ob-walk3', WALK_3],
          ] as const)
            lookIs13()
              ? addLine(id, w.map(toLngLat), dark ? '#65B5CE' : '#176B87', 6.5, dark ? '#151515' : '#ffffff', 11)
              : addLine(id, w.map(toLngLat), '#FFD34B', 7, '#14161A', 10);
          const addMarker = (cls: string, content: string, at: XY) => {
            const element = Object.assign(mk('div', cls), { innerHTML: content });
            return [
              element,
              new maplibregl.Marker({ element, anchor: 'center' }).setLngLat(toLngLat(at)).addTo(m),
            ] as const;
          };
          const stops: readonly [XY, string, string][] = [
            [track.at(S0), 'Hirschengraben', 'left'],
            [track.at(S1), 'Bern, Bahnhof', 'right'],
            [walk3.at(walk3.total), 'Main entrance', 'right'],
          ];
          for (const [at, name, side] of stops) addMarker('ob-stop ' + side, `<i></i><span>${name}</span>`, at);
          [puckEl, puck] = addMarker(
            'ob-puck',
            `<span class="ob-puck-you"></span><span class="ob-puck-tram">${ICONS.tram}<b>${LINE}</b></span>`,
            walk1.at(0),
          );
          view(walk1, 0, 8, Z_WALK, walk1.bearing(4));
          loaded = true;
          both();
        });
      })
      .catch(() => settle(false));
  } catch {
    settle(false);
  }
  const glide = (
    line: Line,
    s0: number,
    s1: number,
    T: number,
    ease: (t: number) => number,
    ahead: number,
    zoom: (u: number) => number,
    aim = (s: number) => line.bearing(s + ahead * 1.4),
  ) =>
    new Promise<void>((finished) => {
      let went = 0,
        last = 0;
      const tick = (now: number) => {
        if (dead) return finished();
        const dt = last ? Math.min(100, now - last) : 0;
        last = now;
        went += dt * clock.rate();
        const u = clamp(went / T, 0, 1),
          s = s0 + (s1 - s0) * ease(u),
          to = line.at(s + ahead);
        const c = cam ? cam.c : to,
          b = cam ? cam.b : aim(s),
          kc = 1 - Math.exp(-dt / 350),
          kb = 1 - Math.exp(-dt / 900);
        place(
          line.at(s),
          [c[0] + (to[0] - c[0]) * kc, c[1] + (to[1] - c[1]) * kc],
          zoom(u),
          b + (((aim(s) - b + 540) % 360) - 180) * kb,
        );
        if (u < 1) raf = requestAnimationFrame(tick);
        else finished();
      };
      raf = requestAnimationFrame(tick);
    });
  const hop = (from: XY, to: XY, T: number, zoom: (u: number) => number, aim: number) => {
    const step = byLength([from, to]);
    return glide(step, 0, step.total, T, smooth, 0, zoom, () => aim);
  };
  const walkTime = (line: Line, speed: number) => (line.total / (WALK_MS * speed)) * 1000;
  const STILLS: Record<Act, [keyof typeof CARDS, Line, number, number, number, number]> = {
    1: ['wait', walk1, walk1.total, 8, Z_WALK, walk1.bearing(walk1.total - 6)],
    2: ['there', track, S1, -10, Z_RIDE, track.bearing(S1 - 20)],
    3: ['done', walk3, walk3.total, -14, Z_WALK - 0.3, walk3.bearing(walk3.total - 10)],
  };
  return {
    ready,
    async play(onAct: (act: Act) => void) {
      const steps: (() => Promise<void> | void)[] = [
        () => showCard('walk1'),
        () => asTram(false),
        () => glide(walk1, 0, walk1.total, walkTime(walk1, SPEED_1), gentle, 8, () => Z_WALK),
        () => onAct(2),
        () => showCard('wait'),
        () =>
          hop(
            walk1.at(walk1.total),
            track.at(S0),
            900,
            (u) => Z_WALK + (Z_RIDE - Z_WALK) * smooth(u),
            track.bearing(S0 + 22),
          ),
        () => clock.wait(2400),
        () => asTram(true),
        () => showCard('ride'),
        () => clock.wait(1700),
        () => glide(track, S0, S1, 9000, smooth, 16, (u) => Z_RIDE - 0.55 * Math.sin(Math.PI * u)),
        () => showCard('there'),
        () => clock.wait(1500),
        () => onAct(3),
        () => asTram(false),
        () => showCard('walk3'),
        () => hop(track.at(S1), walk3.at(0), 900, () => Z_RIDE, walk3.bearing(14)),
        () =>
          glide(
            walk3,
            0,
            walk3.total,
            walkTime(walk3, SPEED_3),
            gentle,
            10,
            (u) => Z_RIDE + (Z_WALK - Z_RIDE) * smooth(u * 4),
          ),
        () => showCard('done'),
      ];
      for (const fn of steps) {
        if (dead) return;
        await fn();
      }
    },
    still(act: Act) {
      ready.then((ok) => {
        if (!ok || dead) return;
        asTram(act === 2);
        const [k, line, s, ahead, z, b] = STILLS[act];
        showCard(k);
        view(line, s, ahead, z, b);
      });
    },
    destroy() {
      dead = true;
      settle(false);
      cancelAnimationFrame(raf);
      dropMap();
      box.remove();
    },
  };
}
let ending: (() => void) | null = null;
const demoLayer = LAYERS.kind('intro-demo', {
  close: () => {
    ending?.();
  },
});
function startDemo(host: HTMLElement, onState: (state: Act | 'arrived' | 'error', act: Act) => void): Demo {
  const still = reducedMotion(),
    ac = new AbortController(),
    opt = { signal: ac.signal };
  let end!: (how: 'finished' | 'skipped' | 'unavailable') => void,
    act: Act = 1;
  let arrived = false,
    failed = false,
    ended = false,
    fast = false,
    shown = false;
  const over = new Promise<'finished' | 'skipped' | 'unavailable'>((r) => {
      end = r;
    }),
    clock = makeClock(),
    trip = makeTrip(host, clock);
  const plan = Object.assign(mk('div', 'ob-plan on'), {
    innerHTML:
      `<div class="ob-plan-in"><p class="ob-plan-k">Your trip</p><h2>Hirschengraben to Bern main station</h2><ol class="ob-legs">` +
      `<li class="walk"><i>${ICONS.walk}</i><span><b>Walk to the tram</b><small>Across Hirschengraben to platform B, 40 m</small></span></li>` +
      `<li class="tram"><i>${ICONS.tram}</i><span><b>Tram ${LINE}</b><small>One stop to Bern, Bahnhof</small></span></li>` +
      `<li class="walk"><i>${ICONS.walk}</i><span><b>Walk to the station</b><small>Under the Baldachin to the main entrance, 100 m</small></span></li>` +
      `</ol><div class="ob-plan-bar"><i></i></div><p class="ob-plan-err" hidden>The map for the demo could not be loaded.</p></div>`,
  });
  host.appendChild(plan);
  const hold = Object.assign(mk('button', 'ob-fast'), {
    type: 'button',
    innerHTML: `${svg('<path d="M4 6.5l7 5.5-7 5.5zM13 6.5l7 5.5-7 5.5z" />')}<span><b>Hold</b><em>${FAST}×</em></span>`,
  });
  hold.setAttribute('aria-label', `Hold to play ${FAST === 2 ? 'twice' : FAST + ' times'} as fast`);
  if (!still) host.appendChild(hold);
  const setFast = (on: boolean) => {
    if (fast === on || still || ended) return;
    fast = on;
    clock.set(on ? PACE * FAST : PACE);
    host.classList.toggle('ob-fasting', on);
  };
  const key = (e: KeyboardEvent) => {
    if (e.key !== ' ' && e.key !== 'Enter') return;
    e.preventDefault();
    setFast(e.type === 'keydown');
  };
  host.addEventListener(
    'pointerdown',
    (e) => {
      if (!(e.target as HTMLElement).closest('a')) setFast(true);
    },
    opt,
  );
  host.addEventListener('contextmenu', (e) => e.preventDefault(), opt);
  for (const n of ['keydown', 'keyup'] as const) hold.addEventListener(n, key, opt);
  for (const n of ['pointerup', 'pointercancel', 'blur'] as const)
    window.addEventListener(n, () => setFast(false), opt);
  demoLayer.open();
  const stopRun = () => {
    setFast(false);
    clock.stop();
    trip.destroy();
    hold.remove();
  };
  const finish = () => {
    if (ended) return;
    ended = true;
    stopRun();
    ac.abort();
    if (ending === finish) ending = null;
    demoLayer.closed();
    host.classList.remove('ob-fasting');
    plan.remove();
    end(failed ? 'unavailable' : arrived ? 'finished' : 'skipped');
  };
  const arrive = () => {
    if (arrived || ended) return;
    arrived = true;
    setFast(false);
    hold.remove();
    onState('arrived', 3);
  };
  const fail = () => {
    if (ended || arrived || failed) return;
    failed = true;
    stopRun();
    plan.classList.add('on');
    plan.querySelector<HTMLElement>('.ob-plan-bar')!.hidden = true;
    plan.querySelector<HTMLElement>('.ob-plan-err')!.hidden = false;
    onState('error', act);
  };
  onState(1, 1);
  Promise.all([clock.real(still ? 400 : 3800), trip.ready]).then(async ([, ok]) => {
    if (ended || !ok) return void (!ended && fail());
    await clock.real(350);
    if (ended) return;
    plan.classList.remove('on');
    shown = true;
    if (still) return trip.still(act);
    await clock.real(700);
    await trip.play((nextAct) => {
      if (!ended) onState((act = nextAct), nextAct);
    });
    if (ended) return;
    await clock.real(400);
    arrive();
  });
  ending = finish;
  return {
    over,
    close: finish,
    next() {
      if (!still || ended || arrived || failed) return false;
      if (!shown) return true;
      if (act === 3) return false;
      onState((act = act === 1 ? 2 : 3), act);
      trip.still(act);
      if (act === 3) arrive();
      return true;
    },
  };
}
const ART =
  '<svg class="ob-art" viewBox="0 0 340 190" aria-hidden="true">' +
  '<path class="a-block" d="M0 0h118l-14 52H0zM150 0h190v38H140zM0 118h62l-20 72H0zM214 142h126v48H200z" />' +
  '<rect class="a-mon" x="96" y="76" width="18" height="18" rx="5" /><path class="a-case" d="M62 150C84 112 118 108 150 118s62 4 84-22 26-40 46-48" />' +
  '<path class="a-way" d="M62 150C84 112 118 108 150 118M234 96C256 70 260 56 280 48" /><path class="a-tram" d="M150 118C182 128 212 122 234 96" />' +
  '<path class="a-chev" d="M100 124l8-5-2 9" /><circle class="a-stop" cx="150" cy="118" r="6.5" /><circle class="a-stop" cx="234" cy="96" r="6.5" />' +
  '<path class="a-you" d="M62 136l11 26-11-6-11 6z" transform="rotate(32 62 150)" /><circle class="a-pin" cx="280" cy="48" r="9" />' +
  '<rect class="a-bay" x="136" y="134" width="26" height="26" rx="7" /><text class="a-bay-t" x="149" y="153">B</text>' +
  '<rect class="a-line" x="184" y="92" width="26" height="22" rx="7" /><text class="a-bay-t" x="197" y="109">9</text></svg>';
const speedRows = SPEEDS.map(
  (s, i) =>
    `<label class="set-row"><span class="set-text"><b id="obSpeedT${i}">${s.label}</b>` +
    `${s.note ? `<small id="obSpeedD${i}">${s.note}</small>` : ''}</span><span class="ob-kmh" id="obSpeedK${i}">${s.kmh} km/h</span>` +
    `<input class="ob-pick" type="radio" name="obSpeed" value="${s.kmh}" aria-labelledby="obSpeedT${i}"` +
    ` aria-describedby="obSpeedK${i}${s.note ? ` obSpeedD${i}` : ''}" /></label>`,
).join('');
const needRows = NEEDS.map(
  ([key, color, title, note, icon]) =>
    `<label class="set-row">` +
    `<span class="set-ic" style="--c:var(--${color})${color === 'sun' ? ';--f:#344D77' : ''}" aria-hidden="true"><svg viewBox="0 0 24 24">${icon}</svg></span>` +
    `<span class="set-text"><b id="obNeedT-${key}">${title}</b>${note ? `<small id="obNeedD-${key}">${note}</small>` : ''}</span>` +
    `<input class="switch" type="checkbox" role="switch" data-need="${key}" aria-labelledby="obNeedT-${key}"` +
    `${note ? ` aria-describedby="obNeedD-${key}"` : ''} /></label>`,
).join('');
const pageShell = (name: string, cls: string, body: string, primary: [string, string], quiet: [string, string]) =>
  `<div class="ob-page${cls ? ' ' + cls : ''}" data-page="${name}" hidden><div class="ob-scroll"><div class="ob-inner">${body}</div></div>` +
  `<div class="ob-actions"><button class="ob-btn primary" type="button" data-go="${primary[0]}">${primary[1]}</button>` +
  `<button class="ob-btn quiet" type="button" data-go="${quiet[0]}">${quiet[1]}</button></div></div>`;
const MARKUP =
  pageShell(
    'welcome',
    'ob-welcome',
    `${ART}<h1 id="obT-welcome" tabindex="-1">Want to see what the app can do for you?</h1>` +
      `<p class="ob-lead">Walk to the tram, ride one stop and walk to Bern main station, guided by the app. About half a minute.</p>`,
    ['demo', 'Yes, show me'],
    ['speed', 'Skip demo'],
  ) +
  `<div class="ob-demo" data-page="demo" hidden><h1 class="ob-sr" id="obT-demo" tabindex="-1">The demo: a walk, a tram ride and a walk in Bern</h1>` +
  `<div id="obDemoHost"></div><div class="ob-actions"><ol class="ob-acts" id="obActs" aria-hidden="true">` +
  `<li>Walk to the stop</li><li>Tram 9</li><li>Walk to the station</li></ol>` +
  `<button class="ob-btn soft" id="obSkip" type="button">Skip the demo</button></div><p class="ob-sr" id="obDemoSay" role="status"></p></div>` +
  pageShell(
    'speed',
    '',
    `<p class="ob-step">Question 1 of 2</p><h1 id="obT-speed" tabindex="-1">How fast do you walk?</h1>` +
      `<p class="ob-lead">Used for every walk. Not sure? Leave it on Normal.</p><div class="set-group" role="radiogroup" aria-labelledby="obT-speed">${speedRows}</div>` +
      `<div class="set-group" id="obAutoGroup" hidden><label class="set-row"><span class="set-text"><b id="obAutoT">Adjust to how I walk</b>` +
      `<small id="obAutoD">Measures your pace and sets the speed for you. Stays on this device.</small></span>` +
      `<input class="switch" type="checkbox" role="switch" id="obAuto" aria-labelledby="obAutoT" aria-describedby="obAutoD" /></label></div>`,
    ['access', 'Continue'],
    ['welcome', 'Back'],
  ) +
  pageShell(
    'access',
    '',
    `<p class="ob-step">Question 2 of 2</p><h1 id="obT-access" tabindex="-1">Is there anything the app should plan around?</h1>` +
      `<p class="ob-lead">Switch on what applies to you.</p><div class="set-group" role="group" aria-labelledby="obT-access">${needRows}</div>` +
      `<p class="set-foot">Stays on this device. Change it anytime in Settings.</p>` +
      `<p class="set-foot" id="obGeoNote" hidden>Next, your browser asks for your location, to show where you are and start journeys there.</p>`,
    ['done', 'Open the map'],
    ['speed', 'Back'],
  );
let el: HTMLElement | null = null,
  isOpen = false,
  demo: Demo | null = null,
  madeInert: HTMLElement[] = [],
  cssPromise: Promise<unknown> | null = null;
const themeMeta = document.querySelector('meta[name="theme-color"]'),
  $ = <E extends HTMLElement = HTMLElement>(sel: string) => el!.querySelector<E>(sel)!;
const setTheme = (node: Element, prop: string) =>
  themeMeta?.setAttribute('content', getComputedStyle(node).getPropertyValue(prop).trim());
const loadCss = () =>
  (cssPromise ||= new Promise((onload, onerror) => {
    document.head.appendChild(
      Object.assign(document.createElement('link'), { rel: 'stylesheet', href: 'onboarding.css', onload, onerror }),
    );
  }));
function build() {
  el = Object.assign(mk('section', 'ob'), { id: 'onboarding', hidden: true, innerHTML: MARKUP });
  el.setAttribute('role', 'dialog');
  el.setAttribute('aria-modal', 'true');
  document.body.appendChild(el);
  el.addEventListener('click', (e) => {
    const t = e.target as HTMLElement,
      b = t.closest<HTMLElement>('[data-go]');
    if (b) go(b.dataset.go as PageName | 'done');
    else if (t.closest('#obSkip') && demo && !demo.next()) demo.close();
  });
  el.addEventListener('change', (e) => {
    const t = e.target as HTMLInputElement;
    if (t.name === 'obSpeed') SETTINGS.set({ walkKmh: +t.value });
    else if (t.dataset.need) SETTINGS.set({ [t.dataset.need]: t.checked });
    else if (t.id === 'obAuto') SETTINGS.set({ autoSpeed: t.checked });
  });
}
function render() {
  if (!el) return;
  const p = SETTINGS.prefs(),
    best = SPEEDS.reduce((b, s, i) => (Math.abs(s.kmh - p.walkKmh) < Math.abs(SPEEDS[b].kmh - p.walkKmh) ? i : b), 0);
  el.querySelectorAll<HTMLInputElement>('input[name="obSpeed"]').forEach((input, i) => {
    input.checked = i === best;
  });
  el.querySelectorAll<HTMLInputElement>('input[data-need]').forEach((input) => {
    const k = input.dataset.need as NeedKey;
    [input.checked, input.disabled] = [!!p[k], !!impliedBy[k]?.(p)];
  });
  const auto = 'autoSpeed' in p;
  $('#obAutoGroup').hidden = !auto;
  if (auto) $<HTMLInputElement>('#obAuto').checked = !!p.autoSpeed;
}
function setInert() {
  if (el) el.inert = false;
  for (const n of document.body.children as HTMLCollectionOf<HTMLElement>) {
    if (n === el || n.inert || n.id === 'srSay' || n.id === 'toast' || /^(SCRIPT|STYLE|LINK)$/.test(n.tagName))
      continue;
    n.inert = true;
    madeInert.push(n);
  }
}
const again = () => {
  if (!isOpen) return;
  setInert();
  if (el) setTheme(el, '--sp-bg');
};
document.addEventListener('DOMContentLoaded', again);
window.addEventListener('load', again);
function page(name: PageName) {
  el!.querySelectorAll<HTMLElement>('[data-page]').forEach((p) => {
    p.hidden = p.dataset.page !== name;
  });
  el!.setAttribute('aria-labelledby', 'obT-' + name);
  const sc = el!.querySelector(`[data-page="${name}"] .ob-scroll`);
  if (sc) sc.scrollTop = 0;
  document.getElementById('obT-' + name)?.focus({ preventScroll: true });
}
function go(name: PageName | 'done') {
  if (name === 'demo') return runDemo();
  if (name === 'done') return finish();
  render();
  page(name);
}
function runDemo() {
  const skip = $('#obSkip'),
    say = $('#obDemoSay'),
    acts = $('#obActs');
  Object.assign(skip, { textContent: reducedMotion() ? 'Next' : 'Skip the demo', className: 'ob-btn soft' });
  say.textContent = '';
  page('demo');
  const mine = (demo = startDemo($('#obDemoHost'), (state, act) => {
    acts.dataset.act = String(act);
    if (typeof state === 'number') return void (say.textContent = ACT_SAYS[state]);
    Object.assign(skip, { textContent: 'Continue', className: 'ob-btn primary go' });
    say.textContent =
      state === 'error'
        ? 'The demo can’t be shown here. Continue to the questions.'
        : 'You have arrived at the main station. Continue to the questions.';
    skip.focus({ preventScroll: true });
  }));
  mine.over.then(() => {
    if (demo !== mine) return;
    demo = null;
    if (isOpen) go('speed');
  });
}
function open() {
  if (isOpen) return;
  isOpen = true;
  if (window.EARLY_GEO) window.EARLY_GEO.held = true;
  html.dataset.onboarding ||= 'again';
  loadCss()
    .then(() => {
      if (!el) build();
      el!.classList.remove('leaving');
      el!.hidden = false;
      again();
      const note = $('#obGeoNote'),
        geo = window.EARLY_GEO;
      note.hidden = true;
      if ((window as unknown as { Capacitor?: { isNativePlatform?(): boolean } }).Capacitor?.isNativePlatform?.())
        note.textContent =
          'Next, Android asks to let the app use your location, to show where you are and start journeys there.';
      if (geo && !geo.started && window.isSecureContext && navigator.geolocation) {
        if (navigator.permissions?.query)
          navigator.permissions.query({ name: 'geolocation' }).then(
            (s) => {
              note.hidden = s.state !== 'prompt';
            },
            () => {
              note.hidden = false;
            },
          );
        else note.hidden = false;
      }
      go('welcome');
    })
    .catch(() => {
      if (el) el.hidden = true;
      release();
    });
}
function release() {
  isOpen = false;
  delete html.dataset.onboarding;
  madeInert.forEach((n) => {
    n.inert = false;
  });
  madeInert = [];
  setTheme(html, '--page-bg');
  window.EARLY_GEO?.start?.();
}
function finish() {
  ONBOARDING_KEY.set('done');
  try {
    const u = new URL(location.href);
    if (u.searchParams.has('intro')) {
      u.searchParams.delete('intro');
      history.replaceState(history.state, '', u);
    }
  } catch {
    /* ignore */
  }
  const d = demo;
  demo = null;
  d?.close();
  const layer = el!;
  layer.classList.add('leaving');
  setTimeout(
    () => {
      if (!isOpen) layer.hidden = true;
    },
    reducedMotion() ? 0 : 380,
  );
  release();
  document.getElementById('menuBtn')?.focus({ preventScroll: true });
}
let replay = false;
const resetGroup = document.getElementById('mapSourcesHead') ?? document.getElementById('settingsReset')?.parentElement;
if (resetGroup) {
  const b = Object.assign(mk('button', 'set-reset', 'Take a tour'), { id: 'settingsIntro', type: 'button' }),
    group = mk('div', 'set-group set-gap');
  group.append(b);
  resetGroup.before(group);
  b.addEventListener('click', () => {
    replay = true;
    SETTINGS.close();
  });
  SETTINGS.onClose(() => {
    if (!replay) return;
    replay = false;
    open();
  });
}
SETTINGS.onChange(render);
if (html.dataset.onboarding) open();
