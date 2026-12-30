// What there is to read on the level that is shown, after the iPhone's LevelsMapLayer.swift: the numbers of its platforms, its sectors, passages, ways out and shops, at the height of its floor. MapLibre writes on
// the land only, so these are pictures in a WebGL layer of their own. And what the map writes on the land there is out of the way as long as one looks under it.
import { platformKey } from '../../station-identity.ts';
import type * as maplibregl from 'maplibre-gl';
import type { FilterSpecification, GeoJSONSource } from 'maplibre-gl';
import { currentTheme } from '../../theme.ts';
import { makeBuf, program, setUniforms, type Program } from '../buildings.ts';
import { FONT, TONES, sign13 } from '../map13-signs.ts';
import { map } from '../map.ts';
import { PLATFORMS } from '../platform-store.ts';
import { addMapTap, openPlatform } from '../platforms.ts';
import type { P } from './field.ts';
import { outside } from './filters.ts';
import * as pit from './pit.ts';
import type { Scene } from './scene.ts';
import type { Sign, SignKind } from './signs.ts';

const LAYER = 'levels-signs',
  BLOCK = 'levels-names',
  NOTHING = 'levels-nothing';
/** From this zoom on each side of an island has its own number. */
const EDGES = 18;
/** From which zoom it is read, which one stays where two would lie on each other (the lower), and its words' size, points, and weight. */
const LOOK: Record<SignKind, { from: number; rank: number; size?: number; weight?: number; glyph?: string }> = {
  platform: { from: 16.2, rank: 0 },
  island: { from: 16.2, rank: 0 },
  passage: { from: 16.2, rank: 1, size: 13, weight: 600 },
  exit: { from: 16.8, rank: 2, size: 12, weight: 600, glyph: 'M-3.2 5V-5h6.4V5M-5 5H5M1.2 0v.6' },
  up: { from: 16.8, rank: 2, size: 12, weight: 600, glyph: 'M0 4.5V-4.5M-3.8-.7 0-4.5 3.8-.7' },
  toilets: { from: 17.4, rank: 3, glyph: 'WC' },
  lockers: { from: 17.4, rank: 3, glyph: 'M-4.5-2.5h9v6.5h-9zM-1.8-2.5v-2h3.6v2' },
  info: { from: 17.4, rank: 3, glyph: 'M0-.8V4M0-3.8v.1' },
  'meeting-point': { from: 17.4, rank: 3, glyph: 'M-5 0h3.2M5 0H1.8M0-5v3.2M0 5V1.8M0 0v.1' },
  shop: { from: 17.6, rank: 4, size: 11, weight: 500 },
  sector: { from: 17.8, rank: 5, size: 11, weight: 500 },
  tickets: { from: 18.6, rank: 6, glyph: 'M-5-3h10v2a1 1 0 0 0 0 2v2h-10v-2a1 1 0 0 0 0-2z' },
};
/** One on the picture of them all: where, how large, where its spot is in it, points. */
interface Mark {
  sign: Sign;
  at: [number, number, number];
  from: number;
  to: number;
  rank: number;
  x: number;
  y: number;
  w: number;
  h: number;
  ax: number;
  ay: number;
  much: number;
  /** Where it is in the picture now, points; null: not there. */
  seen: P | null;
}
const S = {
  gl: null as WebGL2RenderingContext | null,
  prog: null as Program | null,
  quads: null as WebGLBuffer | null,
  vao: null as WebGLVertexArrayObject | null,
  tex: null as WebGLTexture | null,
  key: '',
  sheet: null as HTMLCanvasElement | null,
  marks: [] as Mark[],
  at: 0,
  broken: false,
};
const RATIO = Math.min(3, Math.max(2, Math.ceil(window.devicePixelRatio || 1))),
  WIDE = 1024 / RATIO,
  BLEED = 3;

// The picture of them all

type Drawn = { w: number; h: number; ax: number; ay: number; draw(c: CanvasRenderingContext2D): void };
const probe = document.createElement('canvas').getContext('2d')!;
/** In two lines, where one would be too long. */
function linesOf(text: string, font: string): string[] {
  probe.font = font;
  const words = text.split(/(?<=[\s/-])/);
  if (probe.measureText(text).width <= 150 || words.length < 2) return [text];
  let best = [text],
    least = Infinity;
  for (let k = 1; k < words.length; k++) {
    const two = [words.slice(0, k).join('').trim(), words.slice(k).join('').trim()],
      wide = Math.max(...two.map((t) => probe.measureText(t).width));
    if (wide < least) [best, least] = [two, wide];
  }
  return best;
}
function drawn(s: Sign, dark: boolean): Drawn | null {
  const t = TONES[dark ? 'dark' : 'light'],
    { size = 0, weight = 0, glyph } = LOOK[s.kind];
  if (s.kind === 'platform' || s.kind === 'island') {
    const made = sign13(['s13', 'edge', s.text], dark);
    if (!made) return null;
    const k = (10 / 11 / made.ratio) as number,
      [w, h] = [made.img.width * k, made.img.height * k];
    return { w, h, ax: w / 2, ay: h / 2, draw: (c) => c.drawImage(made.img, 0, 0, w, h) };
  }
  const font = `${weight} ${size}px ${FONT}`,
    lines = size && s.text ? linesOf(s.text, font) : [],
    wide = Math.max(0, ...lines.map((l) => ((probe.font = font), Math.ceil(probe.measureText(l).width)))),
    high = lines.length * size * 1.2,
    disc = glyph ? 18 : 0,
    gap = disc && lines.length ? 4 : 0,
    w = disc + gap + wide + 2 * BLEED,
    h = Math.max(disc, high) + 2 * BLEED;
  if (!disc && !lines.length) return null;
  return {
    ...{ w, h, ax: disc ? BLEED + disc / 2 : w / 2, ay: h / 2 },
    draw(c) {
      if (glyph) {
        c.save();
        c.translate(BLEED + disc / 2, h / 2);
        Object.assign(c, {
          shadowColor: 'rgba(0,0,0,.22)',
          shadowBlur: 2.5 * RATIO,
          shadowOffsetY: 0.5 * RATIO,
          fillStyle: t.sheet,
        });
        c.beginPath();
        c.arc(0, 0, disc / 2, 0, Math.PI * 2);
        c.fill();
        Object.assign(c, {
          shadowColor: 'transparent',
          fillStyle: t.ink,
          strokeStyle: t.ink,
          lineWidth: 1.6,
          lineCap: 'round',
          lineJoin: 'round',
        });
        if (glyph === 'WC') {
          Object.assign(c, { font: `700 7.5px ${FONT}`, textAlign: 'center', textBaseline: 'middle' }).fillText(
            'WC',
            0,
            0.4,
          );
        } else c.scale(0.95, 0.95), c.stroke(new Path2D(glyph));
        c.restore();
      }
      Object.assign(c, { font, textBaseline: 'middle', textAlign: disc ? 'left' : 'center', lineJoin: 'round' });
      Object.assign(c, {
        strokeStyle: dark ? 'rgba(21,21,21,.85)' : 'rgba(255,255,255,.9)',
        lineWidth: 3,
        fillStyle: t.ink,
      });
      lines.forEach((l, n) => {
        const [x, y] = [disc ? BLEED + disc + gap : w / 2, h / 2 + (n - (lines.length - 1) / 2) * size * 1.2];
        c.strokeText(l, x, y);
        c.fillText(l, x, y);
      });
    },
  };
}
function make(s: Scene, floor: number, dark: boolean) {
  const own = s.signs.filter((x) => x.floor === floor),
    // (an island has one sign from afar, and one at each edge from near)
    paired = new Set(own.filter((x) => x.kind === 'island').flatMap((x) => x.text.split('/')));
  S.marks = [];
  const all: { d: Drawn; m: Mark }[] = [];
  let [x, y, row] = [1, 1, 0];
  for (const sign of own) {
    const d = drawn(sign, dark);
    if (!d) continue;
    if (x + d.w + 1 > WIDE) [x, y, row] = [1, y + row + 1, 0];
    const look = LOOK[sign.kind];
    const m: Mark = {
      sign,
      at: [sign.xy[0], sign.xy[1], s.floors[floor].z + 0.3],
      from: sign.kind === 'platform' && paired.has(sign.text) ? EDGES : look.from,
      to: sign.kind === 'island' ? EDGES : Infinity,
      rank: look.rank,
      ...{ x, y, w: d.w, h: d.h, ax: d.ax, ay: d.ay, much: 0, seen: null },
    };
    all.push({ d, m });
    x += d.w + 1;
    row = Math.max(row, d.h);
  }
  S.marks = all.map((a) => a.m).sort((a, b) => a.rank - b.rank);
  const sheet = document.createElement('canvas');
  sheet.width = 1024;
  sheet.height = Math.max(4, Math.ceil((y + row + 1) * RATIO));
  const c = sheet.getContext('2d')!;
  for (const { d, m } of all) {
    c.setTransform(RATIO, 0, 0, RATIO, m.x * RATIO, m.y * RATIO);
    d.draw(c);
  }
  S.sheet = sheet;
  if (S.gl && S.tex) S.gl.deleteTexture(S.tex);
  S.tex = null;
}

// In the picture

const VS = `#version 300 es
precision highp float; layout(location = 0) in vec4 a_at; layout(location = 1) in float a_much; out vec2 v_uv; out float v_much;
void main() { v_uv = a_at.zw; v_much = a_much; gl_Position = vec4(a_at.xy, 0.0, 1.0); }`,
  FS = `#version 300 es
precision highp float; in vec2 v_uv; in float v_much; uniform sampler2D u_sheet; out vec4 fragColor;
void main() { fragColor = texture(u_sheet, v_uv) * v_much; }`;
function setup(g: WebGL2RenderingContext) {
  S.prog = program(g, VS, FS, ['u_sheet']);
  g.bindVertexArray(null);
  S.quads = makeBuf(g, new Float32Array(0));
  S.vao = g.createVertexArray();
  g.bindVertexArray(S.vao);
  g.bindBuffer(g.ARRAY_BUFFER, S.quads);
  g.enableVertexAttribArray(0);
  g.vertexAttribPointer(0, 4, g.FLOAT, false, 20, 0);
  g.enableVertexAttribArray(1);
  g.vertexAttribPointer(1, 1, g.FLOAT, false, 20, 16);
  g.bindVertexArray(null);
}
function bring(g: WebGL2RenderingContext) {
  S.tex = g.createTexture();
  g.bindTexture(g.TEXTURE_2D, S.tex);
  g.pixelStorei(g.UNPACK_FLIP_Y_WEBGL, false);
  g.pixelStorei(g.UNPACK_PREMULTIPLY_ALPHA_WEBGL, true);
  g.texImage2D(g.TEXTURE_2D, 0, g.RGBA, g.RGBA, g.UNSIGNED_BYTE, S.sheet!);
  g.pixelStorei(g.UNPACK_PREMULTIPLY_ALPHA_WEBGL, false);
  for (const k of [g.TEXTURE_MIN_FILTER, g.TEXTURE_MAG_FILTER]) g.texParameteri(g.TEXTURE_2D, k, g.LINEAR);
  for (const k of [g.TEXTURE_WRAP_S, g.TEXTURE_WRAP_T]) g.texParameteri(g.TEXTURE_2D, k, g.CLAMP_TO_EDGE);
}
function draw(g: WebGL2RenderingContext) {
  const now = pit.shown(),
    { frame } = pit;
  if (!now || !frame.on) return void ((S.key = ''), (S.marks = []));
  const dark = currentTheme() === 'dark',
    key = `${now.scene.key}/${now.floor}/${dark}`;
  if (key !== S.key) make(now.scene, now.floor, dark), (S.key = key);
  if (!S.marks.length) return;
  if (!S.prog) setup(g);
  g.activeTexture(g.TEXTURE0);
  if (!S.tex) bring(g);
  const t = performance.now(),
    step = Math.min(50, t - S.at) / 200,
    { clientWidth: w, clientHeight: h } = map.getCanvas(),
    k = g.drawingBufferWidth / w,
    zoom = map.getZoom(),
    m = frame.matrix,
    taken: [number, number, number, number][] = [],
    quads: number[] = [];
  S.at = t;
  let isMoving = false;
  for (const it of S.marks) {
    const [x, y, up] = it.at,
      z = up * frame.rise,
      d = m[3] * x + m[7] * y + m[11] * z + m[15];
    it.seen = null;
    if (d <= 0) continue;
    const px = ((m[0] * x + m[4] * y + m[8] * z + m[12]) / d / 2 + 0.5) * w,
      py = (0.5 - (m[1] * x + m[5] * y + m[9] * z + m[13]) / d / 2) * h,
      // (to whole points of the screen: letters stay sharp)
      left = Math.round((px - it.ax) * k) / k,
      top = Math.round((py - it.ay) * k) / k,
      box: [number, number, number, number] = [left + 1, top + 1, left + it.w - 1, top + it.h - 1];
    const fits =
      zoom >= it.from &&
      zoom < it.to &&
      box[2] > 0 &&
      box[3] > 0 &&
      box[0] < w &&
      box[1] < h &&
      !taken.some((o) => box[0] < o[2] && box[2] > o[0] && box[1] < o[3] && box[3] > o[1]);
    const goal = +(fits && frame.share > 0.4);
    if (fits) taken.push(box);
    it.much = goal > it.much ? Math.min(goal, it.much + step) : Math.max(goal, it.much - step);
    if (it.much !== goal) isMoving = true;
    if (!it.much) continue;
    if (goal) it.seen = [px, py];
    const [x0, y0, x1, y1] = [
        (left / w) * 2 - 1,
        1 - (top / h) * 2,
        ((left + it.w) / w) * 2 - 1,
        1 - ((top + it.h) / h) * 2,
      ],
      { width, height } = S.sheet!,
      [u0, v0, u1, v1] = [it.x / width, it.y / height, (it.x + it.w) / width, (it.y + it.h) / height].map(
        (v) => v * RATIO,
      );
    const [a, b, c, e] = [
      [x0, y0, u0, v0, it.much],
      [x1, y0, u1, v0, it.much],
      [x0, y1, u0, v1, it.much],
      [x1, y1, u1, v1, it.much],
    ]; // prettier-ignore
    quads.push(...a, ...b, ...c, ...c, ...b, ...e);
  }
  if (isMoving) map.triggerRepaint();
  if (!quads.length) return;
  g.bindVertexArray(null);
  g.bindBuffer(g.ARRAY_BUFFER, S.quads);
  g.bufferData(g.ARRAY_BUFFER, new Float32Array(quads), g.STREAM_DRAW);
  g.useProgram(S.prog!.p);
  setUniforms(g, S.prog!.u, {});
  g.uniform1i(S.prog!.u.u_sheet, 0);
  g.bindTexture(g.TEXTURE_2D, S.tex);
  [g.CULL_FACE, g.STENCIL_TEST, g.SCISSOR_TEST, g.DEPTH_TEST].forEach((c) => g.disable(c));
  g.colorMask(true, true, true, true);
  g.enable(g.BLEND);
  g.blendFuncSeparate(g.ONE, g.ONE_MINUS_SRC_ALPHA, g.ONE, g.ONE_MINUS_SRC_ALPHA);
  g.bindVertexArray(S.vao);
  g.drawArrays(g.TRIANGLES, 0, quads.length / 5);
  g.bindVertexArray(null);
}
const layer: maplibregl.CustomLayerInterface = {
  id: LAYER,
  type: 'custom',
  onAdd: (_m, g) => {
    const own = g as WebGL2RenderingContext;
    if (S.gl === own && S.vao && own.isVertexArray(S.vao)) return;
    Object.assign(S, { gl: own, prog: null, quads: null, vao: null, tex: null });
  },
  render: (g) => {
    if (S.broken) return;
    try {
      draw(g as WebGL2RenderingContext);
    } catch (e) {
      if (g.isContextLost()) return;
      S.broken = true;
      console.warn('The signs of a station: off for this visit:', e);
    }
  },
};

// The map's own names

/** So many metres apart lie the pictures of nothing that keep the place free of names: the map gives way to what is above. */
const STEP = 24;
/** What is covered; null: nobody knows, the map's style is another. */
let covered: string | null = '';
/** Names and numbers on the land where it is open are out of the way. */
function cover() {
  const now = pit.shown(),
    key = openNow();
  try {
    const source = map.getSource<GeoJSONSource>(BLOCK),
      isThere = !!source && !!map.getLayer(BLOCK);
    if (key === covered && (isThere || !key)) return;
    if (!key && !isThere) return void (covered = '');
    if (!map.getSource('route')) return;
    const points: LngLat[] = [],
      field = now && pit.fieldOf(now.scene, now.floor);
    if (now && field) {
      const [x0, y0] = field.corner,
        [w, h] = field.size;
      for (let y = y0; y < y0 + h; y += STEP)
        for (let x = x0; x < x0 + w; x += STEP) if (field.holds(x, y)) points.push(pit.placeOf(now.scene, [x, y]));
    }
    const data = {
      type: 'Feature' as const,
      properties: {},
      geometry: { type: 'MultiPoint' as const, coordinates: points },
    };
    if (source) source.setData(data);
    else map.addSource(BLOCK, { type: 'geojson', data });
    if (!map.hasImage(NOTHING)) map.addImage(NOTHING, { width: 32, height: 32, data: new Uint8Array(32 * 32 * 4) });
    if (!map.getLayer(BLOCK)) {
      const px = (z: number) => (STEP / ((40075016.686 * Math.cos((47 * Math.PI) / 180)) / (512 * 2 ** z)) / 32) * 1.05;
      map.addLayer({
        id: BLOCK,
        type: 'symbol',
        source: BLOCK,
        layout: {
          'icon-image': NOTHING,
          'icon-allow-overlap': true,
          'icon-padding': 0,
          'icon-size': ['interpolate', ['exponential', 2], ['zoom'], 15, px(15), 22, px(22)],
        },
      });
    }
    covered = key;
  } catch {}
}
/** Stops and platform numbers lie over each other, whatever is there: they are filtered out. The map then makes the tiles they are in anew, which costs it a frame or two: after the levels have gone over, not in
 *  the middle of that. */
const FILTERED = ['platform-dot', 'platform-ref', 'stations', 'stops_near', 'stops_far'],
  AFTER_MS = 500;
let planned: string | null = '',
  timer = 0;
const openNow = () => ((now) => (now ? `${now.scene.key}/${now.scene.floors[now.floor].field}` : ''))(pit.shown());
function filterSoon() {
  const key = openNow();
  if (key === planned) return;
  planned = key;
  clearTimeout(timer);
  timer = window.setTimeout(() => {
    try {
      const now = pit.shown(),
        area = now && {
          type: 'MultiPolygon' as const,
          coordinates: now.scene.floors[now.floor].rings
            .map((r) => r.points)
            .filter((r) => r.length > 2)
            .map((r) => [[...r, r[0]].map((p) => pit.placeOf(now.scene, [p[0], p[1]]))]),
        };
      for (const id of FILTERED)
        if (map.getLayer(id))
          map.setFilter(id, outside(map.getFilter(id) as FilterSpecification | undefined, area), { validate: false });
    } catch {
      planned = null;
    }
  }, AFTER_MS);
}
function addLayers() {
  if (S.broken || !pit.shown()) return;
  try {
    if (map.getSource('route') && !map.getLayer(LAYER)) map.addLayer(layer);
  } catch {}
}

/** A platform's sign opens its departures, as it does on the map from above. */
function tap(p: { x: number; y: number }) {
  let best: { m: Mark; d: number } | null = null;
  for (const m of S.marks) {
    if (!m.sign.stop || !m.seen) continue;
    const d = Math.hypot(Math.max(0, Math.abs(m.seen[0] - p.x) - m.w / 2 + 8), m.seen[1] - p.y);
    if (d < 22 && d < (best?.d ?? Infinity)) best = { m, d };
  }
  if (!best) return null;
  const { sign } = best.m,
    i =
      sign.kind === 'platform'
        ? (PLATFORMS.get(sign.stop!)?.edges.findIndex((e) => e.key === platformKey(sign.text)) ?? -1)
        : -1;
  return { d: best.d, open: () => void openPlatform({ properties: { id: sign.stop!, i: i < 0 ? null : i } }) };
}

export function start() {
  const both = () => (cover(), filterSoon(), addLayers());
  pit.onShown(both);
  map.on('styledata', both);
  map.on('style.load', () => ((covered = planned = null), both()));
  addMapTap(tap);
}
