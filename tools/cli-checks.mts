// Diagnostic & parity checks CLI: vehicle-replay | formation-parity | check-ppocr.
// Usage: node tools/cli-checks.mts <vehicle-replay|formation-parity|check-ppocr> [options]
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import zlib from 'node:zlib';
import { loadRules, rulesNow } from '../apps/web/src/rules.ts';
import { openSight, sightText } from '../apps/web/src/sight.ts';
import { withRules } from '../apps/web/tests/test-util.mts';
import type { Formation } from '../apps/web/src/gen/kante/v1/engine_pb.js';
import { tileOf } from '../apps/web/src/geo.ts';
import type { Vehicle } from '../apps/web/src/kante-api.ts';
import { DrawnLines, RAIL_CLASSES, railBridges, tileLines } from '../apps/web/src/live-lines.ts';
import { RoadDesk, RoadsAhead } from '../apps/web/src/roads.ts';
import {
  KANTE_LIVE,
  VehicleFleet,
  coverBox,
  tramStopMark,
  type AskedBox,
  type LayoutVehicle,
} from '../apps/web/src/live.ts';
import { makeClock } from '../apps/web/src/now.ts';
import { loadModels, readRegion, type OcrImage, type OcrRuntime } from '../apps/web/src/ppocr.ts';
import { fromSwiss } from '../apps/web/src/swiss-time.ts';
import { parseFormation, type TrainCoach } from '../apps/web/src/train-formation.ts';
import { parseTripFormation, type TripFormationStop } from './formation-reference.mts';
import { MODELS_CACHE, fetchModels } from '../apps/web/scripts/models.mts';
import { ENGINE_URL, ensure, groupBy, inc, kanteClient, opt, pool, runCmd, sleep } from './lib.mts';

export interface Drawn {
  k: string;
  mode: string;
  cars: [[number, number], [number, number]][];
  tunnel?: boolean[];
  tunnelNearest?: boolean[];
}
export interface Layout {
  name: string;
  lines(view: KanteBbox, box: KanteBbox, get: (x: number, y: number) => Promise<Uint8Array>): Promise<void>;
  answer(list: Vehicle[], t: number, atMs: number): void;
  frame(ms: number, view: KanteBbox): Drawn[];
}
await runCmd(
  {
    'vehicle-replay': vehicleReplay,
    'formation-parity': formationParity,
    'check-ppocr': checkPpocr,
  },
  'Usage: node tools/cli-checks.mts <vehicle-replay|formation-parity|check-ppocr> [options]',
);
async function vehicleReplay(args: string[]) {
  const o = (k: string, d = '') => opt(k, d, args),
    kante = kanteClient(o('--engine', 'http://127.0.0.1:8161'));
  const [CX, CY] = o('--at', '7.4440,46.9480').split(',').map(Number),
    MINUTES = +o('--minutes', '10'),
    LAYOUT = o('--layout'),
    TILES = o('--tiles');
  const FPS = 60,
    EVERY = 15,
    PAN_S = 90,
    PAN_M = +o('--pan', '600'),
    SHOW = +o('--show', '0'),
    VIEW_W = 0.012,
    VIEW_H = 0.008;
  const kx = 111320 * Math.cos((CY * Math.PI) / 180),
    KY = 110540,
    shownEv = new Map<string, number>(),
    tileBytes = new Map<string, Uint8Array>();
  const TILE_URL = 'https://vectortiles.geo.admin.ch/tiles/ch.swisstopo.base.vt/v1.0.0/14/{x}/{y}.pbf';
  const ev = (kind: string, text: string) => {
    const n = shownEv.get(kind) || 0;
    if (n < SHOW) {
      console.log(`  [${kind}] ${text}`);
      shownEv.set(kind, n + 1);
    }
  };
  const tile = async (x: number, y: number): Promise<Uint8Array> => {
    const key = `${x}_${y}`,
      cached = tileBytes.get(key);
    if (cached) return cached;
    const file = TILES && path.join(TILES, `14_${key}.pbf`),
      had = Boolean(file && fs.existsSync(file));
    const b = had
      ? new Uint8Array(fs.readFileSync(file))
      : new Uint8Array(await (await fetch(TILE_URL.replace('{x}', String(x)).replace('{y}', String(y)))).arrayBuffer());
    if (file && !had) fs.writeFileSync(file, b);
    return tileBytes.set(key, b).get(key)!;
  };
  function pageLayout(): Layout {
    const pre = 'window.PLATFORM_DATA.tramMarks = ',
      packed = fs
        .readFileSync(new URL('../data/stops/platforms.js', import.meta.url), 'utf8')
        .split('\n')
        .find((s) => s.startsWith(pre));
    const marks = packed && JSON.parse(packed.slice(pre.length).trim().replace(/;$/, ''));
    const rails = new DrawnLines(),
      fleet = new VehicleFleet<LayoutVehicle>();
    let perf = 0,
      list: LayoutVehicle[] = [],
      known = false;
    const clock = makeClock({ now: () => perf, perf: () => perf, param: null, fromSwiss });
    KANTE_LIVE.setTramMarks((ll, line) => tramStopMark(marks, ll, line));
    KANTE_LIVE.setRailBridges((pts) => railBridges(pts, rails));
    let see: KanteBbox | null = null;
    const coming: unknown[] = [],
      file = async (address: string) => {
        const [x, y] = address
          .match(/\/14\/(\d+)\/(\d+)\.pbf$/)!
          .slice(1)
          .map(Number);
        return new Response((await tile(x, y)) as Uint8Array<ArrayBuffer>);
      },
      desk = new RoadDesk(
        (m) => roads.answer(m),
        ([x, y], b) => rails.add(`${x}/${y}`, tileLines(b, 14, x, y, 'transportation', RAIL_CLASSES)),
        file,
      ),
      roads = new RoadsAhead({
        rules: rulesNow,
        rulesUrl: () => '',
        now: () => perf / 1000,
        later: () => {},
        post: (m) => (coming.push(desk.take(m, rulesNow() ?? null)), true),
        view: () => see && { zoom: 17, tilted: false, box: see, at: [CX, CY], public: true, dear: false },
        laid: () => {},
      });
    return {
      name: 'now',
      async lines(_view, box) {
        see = box;
        roads.look();
        while (coming.length) await coming.shift();
        KANTE_LIVE.linesCame();
      },
      answer(vs, t, atMs) {
        clock.noteT(t, atMs);
        const news = vs.map((v) => ({ ...v, line: v.line || {}, t })),
          rows = news.map((v) => ({ v })),
          got = fleet.answer({ scope: 'all', time: t, clock: atMs / 1000, at: [CX, CY], rows });
        if (!got) return;
        [known, list] = [
          true,
          [...got.show.map((i) => news[i]), ...list.filter((v) => got.keep.includes(VehicleFleet.key(v)))],
        ];
      },
      frame(ms, view) {
        if (!known) return [];
        perf = ms;
        const box: KanteBbox = [view[0] - 0.01, view[1] - 0.01, view[2] + 0.01, view[3] + 0.01];
        const got = fleet.frame(list, clock.engineNow(), ms / 1000, { box, zoom: 17, roads: true });
        if (got.lay) roads.lay();
        return got.placed
          .filter((P) => P.cars)
          .map((P) => ({
            k: P.k,
            mode: String(P.v.line.mode),
            tunnel: P.tunnel,
            tunnelNearest: P.make.rail
              ? P.cars!.map(([a, b]) => rails.tunnelAt([(a[0] + b[0]) / 2, (a[1] + b[1]) / 2], a, b))
              : undefined,
            cars: P.cars!.map(
              ([a, b]) =>
                [
                  [a[0] * kx, a[1] * KY],
                  [b[0] * kx, b[1] * KY],
                ] as [[number, number], [number, number]],
            ),
          }));
      },
    };
  }
  const layout = LAYOUT
    ? (
        (await import('file://' + path.resolve(LAYOUT).replace(/\\/g, '/'))) as { makeLayout: () => Layout }
      ).makeLayout()
    : pageLayout();
  const T0 = +o('--t0', String(Math.floor(Date.now() / 600000) * 600)),
    END = MINUTES * 60;
  const viewAt = (
    s: number,
    k = Math.floor(s / PAN_S),
    dx = ((k % 4 === 1 ? 1 : k % 4 === 3 ? -1 : 0) * PAN_M) / kx,
    dy = ((k % 4 === 2 ? 1 : 0) * PAN_M) / KY,
  ): KanteBbox => [CX + dx - VIEW_W / 2, CY + dy - VIEW_H / 2, CX + dx + VIEW_W / 2, CY + dy + VIEW_H / 2];
  const answers: { at: number; t: number; list: Vehicle[] }[] = [],
    boxes: { at: number; box: KanteBbox }[] = [];
  let box: AskedBox | null = null,
    boxFrom = 0,
    seed = 7;
  const rnd = () => (seed = (seed * 1103515245 + 12345) % 2147483648) / 2147483648;
  for (let s = 0; s < END; s++) {
    const next = coverBox(viewAt(s), box);
    if (next && !next.same) boxes.push({ at: (boxFrom = s), box: (box = next).box });
    if ((s - boxFrom) % EVERY === 0) {
      const real = T0 + s + rnd(),
        res = await kante.vehicles({ bbox: KANTE_LIVE.bboxOf(box!.box), t: Math.floor(real) });
      answers.push({ at: (real - T0 + 0.1 + 0.3 * rnd()) * 1000, t: res.t, list: res.vehicles });
    }
  }
  const pans = new Set(Array.from({ length: Math.ceil(END / PAN_S) }, (_, k) => k * PAN_S));
  type Stat = Record<
    'frames' | 'back' | 'backM' | 'side' | 'sideM' | 'leaps' | 'hard' | 'stopGo' | 'overlapS' | 'overlaps',
    number
  >;
  type Track = {
    m: [number, number];
    backRun: number;
    sideRun: number;
    v: number[];
    hard: boolean;
    stopAt: number;
    fast: boolean;
  };
  type FlagState = [boolean[], number[], boolean[], number[]];
  const tracks = new Map<string, Track>(),
    by = new Map<string, Stat>(),
    flags = new Map<string, FlagState>();
  const emptyStat = (): Stat => ({
    frames: 0,
    back: 0,
    backM: 0,
    side: 0,
    sideM: 0,
    leaps: 0,
    hard: 0,
    stopGo: 0,
    overlapS: 0,
    overlaps: 0,
  });
  const stat = (mode: string) => ensure(by, mode, emptyStat);
  const bump = (st: Stat, k: 'leaps' | 'hard' | 'stopGo' | 'overlaps', kind: string, msg: string) => {
    st[k]++;
    ev(kind, msg);
  };
  const endRun = (st: Stat, k: 'back' | 'side', km: 'backM' | 'sideM', run: number, tag: string) => {
    if (run >= 0.3) {
      [st[k], st[km]] = [st[k] + 1, st[km] + run];
      ev(k, `${tag}: ${run.toFixed(2)} m`);
    }
    return 0;
  };
  const WIDTH: Record<string, number> = {
    tram: 2.4,
    bus: 2.55,
    ondemand: 2.55,
    rail: 2.9,
    metro: 2.7,
    rack: 2.65,
    funicular: 2.6,
  };
  const rect = (
    p: number[],
    q: number[],
    w: number,
    dx = q[0] - p[0],
    dy = q[1] - p[1],
    l = Math.hypot(dx, dy) || 1,
    nx = (-dy / l) * (w / 2),
    ny = (dx / l) * (w / 2),
  ) => [
    [p[0] + nx, p[1] + ny],
    [q[0] + nx, q[1] + ny],
    [q[0] - nx, q[1] - ny],
    [p[0] - nx, p[1] - ny],
  ];
  const carsOverlap = (
    p1: number[],
    q1: number[],
    w1: number,
    p2: number[],
    q2: number[],
    w2: number,
    A = rect(p1, q1, w1),
    B = rect(p2, q2, w2),
  ) =>
    [A, B].every((R) =>
      [0, 1].every((i) => {
        const ax = R[i + 1][0] - R[i][0],
          ay = R[i + 1][1] - R[i][1],
          l = Math.hypot(ax, ay) || 1;
        const a = A.map((c) => (c[0] * ax + c[1] * ay) / l),
          b = B.map((c) => (c[0] * ax + c[1] * ay) / l);
        return !(Math.min(...a) > Math.max(...b) - 0.1 || Math.min(...b) > Math.max(...a) - 0.1);
      }),
    );
  const tickFlags = (cur: boolean[], prev: boolean[], at: number[], s: number, out: number[], off: number) =>
    cur.forEach((x, j) => {
      if (x !== prev[j])
        [out[off], out[off + 1], at[j], prev[j]] = [out[off] + 1, out[off + 1] + (s - at[j] < 5 ? 1 : 0), s, x];
    });
  const tun = [0, 0, 0, 0];
  let cpu = 0,
    frames = 0,
    drawnMax = 0,
    ai = 0,
    overlapping = new Set<string>();
  for (let f = 0; f < END * FPS; f++) {
    const ms = (f * 1000) / FPS,
      s = ms / 1000,
      view = viewAt(s);
    if (pans.has(Math.round(s * FPS) / FPS) || f === 0)
      await layout.lines(view, [...boxes].reverse().find((x) => x.at <= s)!.box, tile);
    while (ai < answers.length && answers[ai].at <= ms)
      layout.answer(answers[ai].list, answers[ai].t, answers[ai++].at);
    const c0 = performance.now(),
      drawn = layout.frame(ms, view),
      now = new Set<string>();
    [cpu, frames, drawnMax] = [cpu + performance.now() - c0, frames + 1, Math.max(drawnMax, drawn.length)];
    for (const d of drawn) {
      const [p, q] = d.cars[d.cars.length >> 1],
        m: [number, number] = [(p[0] + q[0]) / 2, (p[1] + q[1]) / 2],
        hl = Math.hypot(q[0] - p[0], q[1] - p[1]);
      if (m[0] < view[0] * kx || m[0] > view[2] * kx || m[1] < view[1] * KY || m[1] > view[3] * KY) continue;
      now.add(d.k);
      if (d.tunnel && d.tunnelNearest) {
        const fl = ensure(
          flags,
          d.k,
          (): FlagState => [
            d.tunnel!.slice(),
            d.tunnel!.map(() => -1e9),
            d.tunnelNearest!.slice(),
            d.tunnel!.map(() => -1e9),
          ],
        );
        tickFlags(d.tunnel, fl[0], fl[1], s, tun, 0);
        tickFlags(d.tunnelNearest, fl[2], fl[3], s, tun, 2);
      }
      const tr = tracks.get(d.k),
        st = stat(d.mode);
      st.frames++;
      if (!tr || !hl) {
        tracks.set(d.k, { m, backRun: 0, sideRun: 0, v: [], hard: false, stopAt: -1, fast: false });
        continue;
      }
      const h = [(q[0] - p[0]) / hl, (q[1] - p[1]) / hl],
        dm = [m[0] - tr.m[0], m[1] - tr.m[1]];
      const along = dm[0] * h[0] + dm[1] * h[1],
        side = Math.abs(-dm[0] * h[1] + dm[1] * h[0]),
        moved = Math.hypot(dm[0], dm[1]);
      tr.m = m;
      if (moved > 3) {
        bump(st, 'leaps', 'leap', `${d.mode} ${d.k} at ${s.toFixed(2)} s: ${moved.toFixed(1)} m`);
        Object.assign(tr, { backRun: 0, sideRun: 0, v: [] });
        continue;
      }
      const v = Math.max(0, along) * FPS;
      if (tr.v.push(v) > 16) tr.v.shift();
      if (tr.v.length === 16) {
        const acc = (tr.v[12] + tr.v[13] + tr.v[14] + tr.v[15] - (tr.v[0] + tr.v[1] + tr.v[2] + tr.v[3])) / (48 / FPS),
          hard = Math.abs(acc) > 3.5;
        if (hard && !tr.hard) bump(st, 'hard', 'hard', `${d.mode} ${d.k} at ${s.toFixed(2)} s: ${acc.toFixed(1)} m/s²`);
        tr.hard = hard;
      }
      if (v > 2) {
        if (tr.stopAt >= 0 && tr.fast && s - tr.stopAt < 3)
          bump(st, 'stopGo', 'stopgo', `${d.mode} ${d.k} at ${s.toFixed(2)} s`);
        Object.assign(tr, { stopAt: -1, fast: true });
      } else if (v < 0.2 && tr.stopAt < 0 && tr.fast) tr.stopAt = s;
      tr.backRun = along < -0.01 ? tr.backRun - along : endRun(st, 'back', 'backM', tr.backRun, `${d.mode} ${d.k}`);
      tr.sideRun =
        side > Math.max(0.03, 0.35 * Math.abs(along))
          ? tr.sideRun + side
          : endRun(st, 'side', 'sideM', tr.sideRun, `${d.mode} ${d.k}`);
    }
    for (const k of tracks.keys()) if (!now.has(k)) tracks.delete(k);
    const shown = drawn.filter((d) => now.has(d.k)),
      still = new Set<string>();
    for (let a = 0; a < shown.length; a++)
      for (let b = a + 1; b < shown.length; b++) {
        const A = shown[a],
          B = shown[b],
          wa = WIDTH[A.mode] || 2.5,
          wb = WIDTH[B.mode] || 2.5;
        if (Math.abs(A.cars[0][0][0] - B.cars[0][0][0]) > 400 || Math.abs(A.cars[0][0][1] - B.cars[0][0][1]) > 400)
          continue;
        const hit = A.cars.some(([p, q]) =>
          B.cars.some(([r2, t2]) => {
            const da = [q[0] - p[0], q[1] - p[1]],
              db = [t2[0] - r2[0], t2[1] - r2[1]];
            return (
              Math.abs(da[0] * db[0] + da[1] * db[1]) / (Math.hypot(da[0], da[1]) * Math.hypot(db[0], db[1]) || 1) >=
                0.7 && carsOverlap(p, q, wa, r2, t2, wb)
            );
          }),
        );
        if (!hit) continue;
        const key = A.k < B.k ? `${A.k} ${B.k}` : `${B.k} ${A.k}`,
          st = stat(A.mode);
        still.add(key);
        st.overlapS += 1 / FPS;
        if (!overlapping.has(key)) bump(st, 'overlaps', 'overlap', `${A.mode}/${B.mode} ${key} at ${s.toFixed(2)} s`);
      }
    overlapping = still;
  }
  console.log(
    `${layout.name}: ${MINUTES} min from ${T0} at ${CX},${CY}, ${answers.length} answers, ${boxes.length} boxes; ` +
      `max ${drawnMax} drawn; ${(cpu / frames).toFixed(2)} ms/frame`,
  );
  const row = (
    name: string,
    x: Stat,
    vh = x.frames / FPS / 3600,
    p = (v: number, n: number) => String(v).padStart(n),
  ) =>
    console.log(
      `  ${name.padEnd(9)} ${vh.toFixed(1).padStart(5)} vh  back ${p(x.back, 4)} (${x.backM.toFixed(1)} m)  side ${p(x.side, 4)} (${x.sideM.toFixed(1)} m)  ` +
        `leaps ${p(x.leaps, 3)}  hard ${p(x.hard, 4)} (${(x.hard / vh).toFixed(1)}/vh)  stopGo ${p(x.stopGo, 3)}  overlaps ${p(x.overlaps, 3)} (${x.overlapS.toFixed(0)} s)`,
    );
  const all = emptyStat();
  for (const [m, x] of [...by].sort()) {
    row(m, x);
    for (const k of Object.keys(all) as (keyof Stat)[]) all[k] += x[k];
  }
  row('all', all);
  if (tun[0] || tun[2])
    console.log(
      `  tunnels: changes ${tun[0]}, flickers ${tun[1]}; nearest-line: changes ${tun[2]}, flickers ${tun[3]}`,
    );
}
async function formationParity(args: string[]) {
  withRules();
  await loadRules();
  interface Train {
    evu: string;
    operator: string;
    number: string;
    category: string;
    trip: string;
    date: string;
    dep: number;
    from: string;
  }
  interface EndCompare {
    uic: string;
    tapi: number;
    engine: number;
    count: boolean;
    classes: boolean;
    sectors: boolean;
    tapiSig?: string;
    engineSig?: string;
  }
  interface Row {
    train: Train;
    tapi: string;
    engine: string;
    miss: boolean;
    ends?: EndCompare[];
  }
  const o = (k: string, d = '') => opt(k, d, args),
    ENGINE = o('--engine', ENGINE_URL);
  const WANT = +o('--trains', '2000'),
    RATE = +o('--rate', '24'),
    OUT = o('--out');
  const SKIP = new Set(
    o('--skip')
      .split(',')
      .filter(Boolean)
      .flatMap((f) =>
        (JSON.parse(fs.readFileSync(f, 'utf8')) as Row[]).map(
          (r) => `${r.train.evu}/${r.train.date}/${r.train.number}`,
        ),
      ),
  );
  const TAPI = 'https://transport.opendata.ch/v1/',
    AGENT = 'santiago-de-claude-tools/1.0 (formation parity)';
  const EVU: [RegExp, string][] = [
    [/^SBB$/, 'SBBP'],
    [/^BLS/, 'BLSP'],
    [/^THURBO$/i, 'THURBO'],
    [/^RhB$/, 'RhB'],
    [/^SOB/, 'SOB'],
    [/^ZB$/, 'ZB'],
    [/^SZU$/, 'SZU'],
    [/^TPF/, 'TPF'],
    [/^OeBB$/, 'OeBB'],
    [/^VDBB$/, 'VDBB'],
    [/^MBC/, 'MBC'],
    [/^TRN|transN/i, 'TRN'],
  ];
  const STATIONS = [
    'Zürich HB|Bern|Basel SBB|Genève|Lausanne|Luzern|St. Gallen|Chur|Olten|Winterthur|Biel/Bienne|Fribourg/Freiburg|Neuchâtel|Thun|Spiez|Brig|Visp|Interlaken Ost|Zug',
    'Arth-Goldau|Bellinzona|Lugano|Schaffhausen|Aarau|Baden|Rapperswil SG|Wädenswil|Pfäffikon SZ|Herisau|Wattwil|Weinfelden|Frauenfeld|Romanshorn|Kreuzlingen|Wil SG',
    'Sargans|Landquart|Davos Platz|St. Moritz|Disentis/Mustér|Thusis|Klosters Platz|Engelberg|Stans|Meiringen|Sarnen|Bulle|Romont FR|Palézieux|La Chaux-de-Fonds|Le Locle',
    'Morges|Bière|Oensingen|Balsthal|Zürich Selnau|Sihlwald|Burgdorf|Langenthal|Solothurn|Zweisimmen|Montreux|Yverdon-les-Bains|Sion|Martigny|Delémont|Zürich Oerlikon',
    'Zürich Stadelhofen|Uster|Bülach|Lenzburg|Brugg AG|Langnau i.E.|Konolfingen|Murten/Morat|Payerne|Ilanz|Poschiavo|Scuol-Tarasp|Samedan|Glarus|Ziegelbrücke|Einsiedeln',
    'Arosa|Giswil|Lyss|Moutier|Porrentruy|Nyon|Vevey|Aigle|Sierre/Siders|Locarno|Mendrisio|Liestal|Laufen|Frick|Wohlen AG|Rotkreuz|Sursee|Huttwil|Belp|Schwarzenburg',
    'Buttes|Châtel-St-Denis|Broc-Fabrique|Affoltern am Albis|Meilen|Dietikon|Wetzikon ZH|Rorschach|Altstätten SG|Stein am Rhein|Neuhausen|Koblenz|Zofingen',
    'Langnau am Albis-Gattikon|Le Day|Les Brenets|Les Ponts-de-Martel|Apples|Pontresina|Tirano|Erstfeld|Flüelen|Brunnen|Schwyz|Wolhusen|Escholzmatt|Hasle-Rüegsau',
    'Ramsei|Sumiswald-Grünen|Kerzers|Ins|Estavayer-le-Lac|Avenches',
  ]
    .join('|')
    .split('|');
  async function retry<T>(max: number, delay: number, fn: (last: boolean) => Promise<T | undefined>): Promise<T> {
    for (let i = 0; ; i++) {
      const res = await fn(i >= max);
      if (res !== undefined) return res;
      await sleep(delay);
    }
  }
  const getJson = (url: string) =>
    retry<{ status: number; json: any }>(2, 3000, async (last) => {
      try {
        const r = await fetch(url, { headers: { 'User-Agent': AGENT }, signal: AbortSignal.timeout(20_000) });
        return r.status < 500 || last ? { status: r.status, json: await r.json().catch(() => null) } : undefined;
      } catch {
        return last ? { status: 0, json: null } : undefined;
      }
    });
  const fmt = new Intl.DateTimeFormat('en-CA', {
    timeZone: 'Europe/Zurich',
    year: 'numeric',
    month: '2-digit',
    day: '2-digit',
    hour: '2-digit',
    minute: '2-digit',
    hourCycle: 'h23',
  });
  const swiss = (
    ms: number,
    p = Object.fromEntries(fmt.formatToParts(new Date(ms)).map((x) => [x.type, x.value])),
  ) => ({ day: `${p.year}-${p.month}-${p.day}`, minute: `${p.year}-${p.month}-${p.day} ${p.hour}:${p.minute}` });
  const now = Date.now(),
    trains = new Map<string, Train>(),
    ops = new Map<string, number>();
  await pool(
    STATIONS.flatMap((s) => [-60, 0, 60].map((m) => ({ s, at: now + m * 60e3 }))),
    4,
    async ({ s, at }) => {
      const q = new URLSearchParams([
        ['station', s],
        ['datetime', swiss(at).minute],
        ['limit', '100'],
        ['transportations[]', 'train'],
      ]);
      for (const j of (await getJson(TAPI + 'stationboard?' + q)).json?.stationboard || []) {
        const dep = Date.parse(j.stop?.departure || '');
        if (!(dep >= now - 90 * 60e3 && dep <= now + 120 * 60e3)) continue;
        inc(ops, j.operator);
        const evu = EVU.find(([re]) => re.test(String(j.operator || '')))?.[1],
          number = String(j.name || '').replace(/^0+/, '');
        if (!evu || !/^\d{1,6}$/.test(number) || !j.trip?.id) continue;
        const date = j.trip.date || swiss(dep).day,
          key = `${evu}/${date}/${number}`,
          had = trains.get(key);
        if (!SKIP.has(key) && (!had || dep < had.dep))
          trains.set(key, {
            evu,
            operator: j.operator,
            number,
            category: j.category || '',
            trip: j.trip.id,
            date,
            dep,
            from: s,
          });
      }
    },
  );
  console.error(
    `operators seen: ${[...ops]
      .sort((a, b) => b[1] - a[1])
      .map(([o, n]) => `${o} ${n}`)
      .join(', ')}`,
  );
  const kante = kanteClient(ENGINE, AGENT);
  let lastEngine = 0;
  const engineFormation = (t: Train) =>
    retry<{ formation: Formation } | { code: number; message: string }>(4, 20_000, async (last) => {
      const wait = lastEngine + 60e3 / RATE - Date.now();
      if (wait > 0) await sleep(wait);
      lastEngine = Date.now();
      try {
        return { formation: await kante.getFormation({ evu: t.evu, date: t.date, train: t.number }) };
      } catch (e) {
        const code = (e as { code?: number }).code ?? -1,
          message = (e as { rawMessage?: string }).rawMessage || String(e);
        return ![4, 8, 14].includes(code) || last ? { code, message } : undefined;
      }
    });
  const seats = (cs: TrainCoach[] | null) => (cs || []).filter((c) => !['loco', 'other', 'luggage'].includes(c.kind));
  const sig = (cs: TrainCoach[]) => cs.map((c) => `${c.cls}${c.sectors.join('')}`).join(' ');
  const compareEnd = (f: Formation, stops: TripFormationStop[], uic: string, arriving: boolean): EndCompare => {
    const a = seats(parseTripFormation(stops, uic)),
      b = seats(parseFormation(f, uic, null, arriving)),
      revs = [b, [...b].reverse()];
    const classes = revs.some((bb) => a.map((c) => c.cls).join(' ') === bb.map((c) => c.cls).join(' '));
    const sectors =
      a.length === b.length && revs.some((bb) => a.every((c, i) => c.sectors.every((s) => bb[i].sectors.includes(s))));
    return {
      uic,
      tapi: a.length,
      engine: b.length,
      count: a.length === b.length,
      classes,
      sectors,
      ...((a.length !== b.length || !classes) && { tapiSig: sig(a), engineSig: sig(b) }),
    };
  };
  const byEvu = groupBy(
    [...trains.values()].sort((a, b) => a.dep - b.dep),
    (t) => t.evu,
  );
  console.error(`${trains.size} trains: ${[...byEvu].map(([e, ts]) => `${e} ${ts.length}`).join(', ')}`);
  const queues = [...byEvu.values()].map((ts) => [...ts]),
    sample: Train[] = [];
  while (sample.length < WANT && queues.some((q) => q.length))
    for (const q of queues) if (q.length && sample.length < WANT) sample.push(q.shift()!);
  sample.sort((a, b) => a.dep - b.dep);
  console.error(`asking for ${sample.length} trains, ${RATE}/min (~${Math.ceil(sample.length / RATE)} min)`);
  const rows: Row[] = [],
    started = Date.now();
  await pool(sample, 3, async (t) => {
    const r = await getJson(TAPI + 'formation?' + new URLSearchParams({ id: t.trip, date: t.date }));
    const stops: TripFormationStop[] = Array.isArray(r.json?.stops) ? r.json.stops : [],
      withC = stops.filter((s) => s.coaches?.length);
    const tapi = r.status !== 200 ? `http ${r.status}` : withC.length ? 'coaches' : String(r.json?.status || 'none'),
      e = await engineFormation(t);
    const engine =
      'formation' in e
        ? e.formation.vehicles.length
          ? 'coaches'
          : 'empty'
        : e.code === 5
          ? 'none'
          : `error ${e.code} ${e.message}`;
    const row: Row = { train: t, tapi, engine, miss: tapi === 'coaches' && (engine === 'none' || engine === 'empty') };
    if (tapi === 'coaches' && 'formation' in e && e.formation.vehicles.length) {
      const first = withC[0],
        last = withC.at(-1)!,
        cmp = (s: TripFormationStop, arr: boolean) => compareEnd(e.formation, stops, String(s.station?.id), arr);
      row.ends = last !== first ? [cmp(first, false), cmp(last, true)] : [cmp(first, false)];
    }
    rows.push(row);
    if (row.miss) console.error(`  miss  ${t.evu} ${t.category} ${t.number} (${t.date}, ${t.trip})`);
    if (rows.length % 100 === 0) {
      console.error(
        `  ${rows.length}/${sample.length} in ${Math.round((Date.now() - started) / 60e3)} min, ${rows.filter((x) => x.miss).length} misses`,
      );
      if (OUT) fs.writeFileSync(OUT, JSON.stringify(rows, null, 1));
    }
  });
  if (OUT) fs.writeFileSync(OUT, JSON.stringify(rows, null, 1));
  const cnt = (rs: Row[], f: (r: Row) => boolean) => rs.filter(f).length;
  const ends = rows.flatMap((r) => r.ends || []),
    pct = (n: number, d: number) => (d ? `${n}/${d} (${((100 * n) / d).toFixed(1)} %)` : '0/0');
  console.log(`engine: ${ENGINE}\ntrains: ${rows.length}`);
  for (const [evu] of byEvu) {
    const rs = rows.filter((r) => r.train.evu === evu);
    if (!rs.length) continue;
    console.log(
      `  ${evu.padEnd(7)} ${String(rs.length).padStart(5)}  tapi ${cnt(rs, (r) => r.tapi === 'coaches')}, engine ${cnt(rs, (r) => r.engine === 'coaches')}, ` +
        `both ${cnt(rs, (r) => r.tapi === 'coaches' && r.engine === 'coaches')}, engine-only ${cnt(rs, (r) => r.tapi !== 'coaches' && r.engine === 'coaches')}, ` +
        `misses ${cnt(rs, (r) => r.miss)}, errors ${cnt(rs, (r) => r.engine.startsWith('error'))}`,
    );
  }
  console.log(`misses: ${cnt(rows, (r) => r.miss)}; errors: ${cnt(rows, (r) => r.engine.startsWith('error'))}`);
  console.log(
    `ends ${ends.length}: count ${pct(ends.filter((e) => e.count).length, ends.length)}, ` +
      `classes ${pct(ends.filter((e) => e.classes).length, ends.length)}, sectors ${pct(ends.filter((e) => e.sectors).length, ends.length)}`,
  );
  for (const r of rows.filter((x) => x.miss))
    console.log(`  miss ${r.train.evu} ${r.train.category} ${r.train.number} ${r.train.date} ${r.train.trip}`);
}
async function checkPpocr(args: string[]) {
  const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
  const readPng = (file: string): OcrImage => {
    const b = fs.readFileSync(file),
      idat: Buffer[] = [];
    let width = 0,
      height = 0,
      type = 0;
    for (let p = 8; p < b.length; ) {
      const len = b.readUInt32BE(p),
        kind = b.toString('latin1', p + 4, p + 8),
        chunk = b.subarray(p + 8, p + 8 + len);
      if (kind === 'IHDR') {
        [width, height, type] = [chunk.readUInt32BE(0), chunk.readUInt32BE(4), chunk[9]];
        if (chunk[8] !== 8 || chunk[12]) throw new Error('unsupported PNG');
      } else if (kind === 'IDAT') idat.push(chunk);
      p += 12 + len;
    }
    const bpp = type === 6 ? 4 : type === 2 ? 3 : 0;
    if (!bpp) throw new Error(`unsupported PNG colour type ${type}`);
    const raw = zlib.inflateSync(Buffer.concat(idat)),
      stride = width * bpp,
      px = new Uint8Array(height * stride),
      data = new Uint8Array(width * height * 4);
    for (let y = 0; y < height; y++) {
      const f = raw[y * (stride + 1)],
        row = raw.subarray(y * (stride + 1) + 1, (y + 1) * (stride + 1));
      for (let x = 0; x < stride; x++) {
        const a = x >= bpp ? px[y * stride + x - bpp] : 0,
          up = y ? px[(y - 1) * stride + x] : 0,
          ul = y && x >= bpp ? px[(y - 1) * stride + x - bpp] : 0;
        const pa = Math.abs(up - ul),
          pb = Math.abs(a - ul),
          pc = Math.abs(a + up - 2 * ul);
        px[y * stride + x] =
          (row[x] + [0, a, up, (a + up) >> 1, pa <= pb && pa <= pc ? a : pb <= pc ? up : ul][f]) & 255;
      }
    }
    for (let i = 0; i < width * height; i++)
      for (let k = 0; k < 4; k++) data[i * 4 + k] = k < bpp ? px[i * bpp + k] : 255;
    return { data, width, height };
  };
  const ort = (await import('onnxruntime-web' as string)) as OcrRuntime & { env: { wasm: { numThreads: number } } },
    dir = opt('--models', '', args);
  ort.env.wasm.numThreads = 1;
  if (!dir) await fetchModels();
  const tLoad = Date.now(),
    models = await loadModels(ort, async (u) => {
      const b = fs.readFileSync(
        dir
          ? path.join(dir, u.includes('_det_') ? 'det.onnx' : 'rec.onnx')
          : path.join(MODELS_CACHE, u.slice('models/hf/'.length)),
      );
      return b.buffer.slice(b.byteOffset, b.byteOffset + b.byteLength) as ArrayBuffer;
    });
  console.log(`models ready in ${Date.now() - tLoad} ms`);
  const board = [
    ['10', 'Ostermundigen, Rüti'],
    ['10', 'Köniz, Schliern'],
    ['9', 'Wabern, Tram-Endstation'],
  ].map(([line, destination]) => ({ line, destination }));
  withRules();
  const sight = openSight(await loadRules());
  sight.departures(board, 0);
  let failed = 0;
  for (const name of ['near', 'far']) {
    const img = readPng(path.join(ROOT, 'shared', 'fixtures', `ppocr-display-${name}.png`)),
      t0 = Date.now(),
      words = await readRegion(models, img),
      { shows } = sight.compare(sight.display(words.map(sightText), [0, 0, 1, 1], 1, [])),
      ok = shows === 'wanted';
    if (!ok) failed++;
    const found = words.map((w) => `"${w.text}" ${w.score.toFixed(2)}`).join(', ');
    console.log(
      `${ok ? 'ok  ' : 'FAIL'}  ${name} ${img.width}×${img.height}, ${Date.now() - t0} ms: ${found} → ${shows}`,
    );
  }
  process.exit(failed ? 1 : 0);
}
