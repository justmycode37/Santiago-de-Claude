import { map } from './map.ts';
import { WALK } from './journey-map.ts';
import { MAP_LAYERS, type MapColorName } from '../map-layers.ts';
import { contrast } from '../line-colors.ts';
import { roadNumberPlate } from '../map-style.ts';
type Ctx = CanvasRenderingContext2D;
type Sprite = { img: HTMLCanvasElement; ratio: number };
type Shadow = readonly [number, number, string?];
type GlyphOp = string | [string, number] | [number, number, number, number, number] | [number, number, number];
const FONT = 'system-ui, -apple-system, "Segoe UI", Roboto, "Helvetica Neue", Arial, sans-serif', SH: Shadow = [3, 1];
export const INK = '#14161A';
let probeCtx: Ctx | null = null;
const textW = (t: string, font: string) => Object.assign((probeCtx ??= document.createElement('canvas').getContext('2d')!), { font }).measureText(t).width;
function makeSprite(w: number, h: number, draw: (c: Ctx) => void, ratio = Math.min(3, Math.max(2, Math.ceil(window.devicePixelRatio || 1)))): Sprite {
  const img = Object.assign(document.createElement('canvas'), { width: Math.ceil(w * ratio), height: Math.ceil(h * ratio) });
  const c = img.getContext('2d', { willReadFrequently: true })!;
  c.scale(ratio, ratio);
  draw(c);
  return { img, ratio };
}
function shape(c: Ctx, col: string, lw: number, fn: () => void, sh?: Shadow) {
  if (sh) Object.assign(c, { shadowColor: sh[2] ?? 'rgba(8,10,14,.35)', shadowBlur: sh[0], shadowOffsetY: sh[1] });
  c.beginPath();
  fn();
  if (lw) Object.assign(c, { strokeStyle: col, lineWidth: lw }).stroke();
  else Object.assign(c, { fillStyle: col }).fill();
  if (sh) c.shadowColor = 'transparent';
}
const disc = (c: Ctx, x: number, y: number, r: number, col: string, lw = 0, sh?: Shadow) => shape(c, col, lw, () => c.arc(x, y, r, 0, Math.PI * 2), sh);
const pill = (c: Ctx, x: number, y: number, w: number, h: number, r: number, col: string, lw = 0, sh?: Shadow) => shape(c, col, lw, () => c.roundRect(x, y, w, h, r), sh);
const stroke = (c: Ctx, p: string, s: string, w: number) => Object.assign(c, { strokeStyle: s, lineWidth: w, lineCap: 'round', lineJoin: 'round' }).stroke(new Path2D(p));
const drawText = (c: Ctx, t: string, x: number, y: number, font: string, fillStyle: string) => Object.assign(c, { fillStyle, font, textBaseline: 'middle' }).fillText(t, x, y);
const VEHICLE_GLYPH: Record<string, GlyphOp[]> = {
  rail: ['M8 2.5h8a4 4 0 0 1 4 4V15a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2V6.5a4 4 0 0 1 4-4zM4 10h16M8 17l-2 3M16 17l2 3', ['M3 21h18', 2.4], ['M8.6 13.6h.01M15.4 13.6h.01', 2.6]],
  tram: [[6, 5.5, 12, 11.5, 3], 'M6 11.5h12M9.5 20.5l1-3.5M14.5 20.5l-1-3.5M12 5.5V3M9 3h6', ['M9.5 14.2h.01M14.5 14.2h.01', 2.6]],
  bus: [[5, 3.5, 14, 13.5, 2.5], 'M5 10.5h14M3 6v3.5M21 6v3.5', [8.2, 19, 1.9], [15.8, 19, 1.9], ['M8.6 13.8h.01M15.4 13.8h.01', 2.6]],
  boat: ['M3 18.5c1.5 1.4 3 1.4 4.5 0s3-1.4 4.5 0 3 1.4 4.5 0 3-1.4 4.5 0M5.2 15l-1-4h15.6l-1 4M8 11V6.5h8V11M12 6.5V4'],
  cable: ['M3 5.5l18-2.5M12 4.3V8M7 13h10', [7, 8, 10, 10.5, 2.5]], funicular: ['M3 20.5L21 9.5M6.5 16.6V11l9-5.5v5.6M6.5 13.4l9-5.5'],
};
const GLYPH_MAP: Record<string, string> = { rail: 'rail', rack: 'rail', tram: 'tram', metro: 'tram', boat: 'boat', cableway: 'cable', lift: 'cable', funicular: 'funicular' };
const CONN_PATH: Record<string, string> = { lift: 'M2-5h8a1 1 0 0 1 1 1v8a1 1 0 0 1-1 1H2a1 1 0 0 1-1-1v-8a1 1 0 0 1 1-1ZM6-4v8',
  stairs: 'M0 4h3v-3h3v-3h3v-3', ramp: 'M0 4h2l7-7h3', escalator: 'M0 4h2l7-7h3M0 1h2l7-7h3' };
export const vehicleGlyph = (mode: string) => GLYPH_MAP[mode] || 'bus';
const DRAW: Record<string, (p: string[], dark: boolean) => Sprite | null> = {
  vh: ([, glyph, bgH, fgH, label = '', ex], dark) => {
    const bg = '#' + bgH, fg = '#' + fgH, extra = ex === 'x', h = 26, g = 18, m = 4, font = `800 14px ${FONT}`, plain = dark ? '#0B0D10' : '#FFFFFF';
    const w = label ? Math.max(h, 18 + g + textW(label, font)) : h, rim = extra ? WALK : contrast(bg, plain) < 1.25 ? fg : plain, e = extra ? 2.2 : 1.5;
    return makeSprite(w + m * 2, h + m * 2, (c) => {
      pill(c, m - e, m - e, w + e * 2, h + e * 2, h / 2 + e, rim, 0, SH);
      pill(c, m, m, w, h, h / 2, bg);
      if (label) drawText(c, label, m + 9 + g, m + h / 2 + 0.5, font, fg);
      c.transform(g / 24, 0, 0, g / 24, m + (label ? 5 : (w - g) / 2), m + (h - g) / 2);
      for (const op of VEHICLE_GLYPH[glyph] || VEHICLE_GLYPH.bus)
        if (typeof op === 'string') stroke(c, op, fg, 2.2);
        else if (typeof op[0] === 'string') stroke(c, op[0], fg, op[1]);
        else if (op.length === 5) pill(c, ...op, fg, 2.2);
        else if (op.length === 3) disc(c, ...op, fg);
    });
  },
  sg: (p, dark) => {
    const label = p[2] || '', noun = p.length > 4 ? p[3] : '', h = 38, m = 6, sh: Shadow = [6, 2, 'rgba(8,12,24,.4)'];
    const bg = dark ? '#F2F3F5' : INK, ink = dark ? INK : '#FFFFFF', out = dark ? '#0B0D10' : '#FFFFFF';
    if (!label) return makeSprite(44, 44, (c) => ([[16, out, sh], [14.4, bg], [5.76, WALK]] as const).forEach(([r, col, s]) => disc(c, 22, 22, r, col, 0, s)));
    const f1 = `800 21px ${FONT}`, f2 = `600 11px ${FONT}`, tw = textW(label, f1), nw = noun ? textW(noun, f2) + 6 : 0, w = Math.max(h, tw + nw + 18);
    const cy = m + (h - 4.5) / 2 + 0.5, x = m + (w - tw - nw) / 2;
    return makeSprite(w + m * 2, h + m * 2, (c) => {
      pill(c, m - 1.5, m - 1.5, w + 3, h + 3, 8.5, out, 0, sh);
      pill(c, m, m, w, h, 7, bg);
      c.clip();
      Object.assign(c, { fillStyle: WALK }).fillRect(m, m + h - 4.5, w, 4.5);
      if (noun) drawText(c, noun, x, cy + 0.5, f2, ink);
      drawText(c, label, x + nw, cy, f1, ink);
    });
  },
  lv: (p, dark) => {
    const up = p[1] === 'u', label = p[2] || '', conn = p.length > 4 ? p[3] : '', font = `700 13px ${FONT}`, g = conn ? 14 : 0;
    const h = 21, m = 3, fg = dark ? '#F2F3F5' : INK, ax = m + g + 9, cy = m + h / 2, w = textW(label, font) + g + 25;
    return makeSprite(w + m * 2, h + m * 2, (c) => {
      pill(c, m, m, w, h, h / 2, dark ? '#23272E' : '#FFFFFF', 0, [4, 1]);
      pill(c, m + 0.75, m + 0.75, w - 1.5, h - 1.5, (h - 1.5) / 2, fg, 1.5);
      drawText(c, label, ax + 8, cy + 0.5, font, fg);
      c.translate(m + 5, cy);
      if (CONN_PATH[conn]) stroke(c, CONN_PATH[conn], fg, 2);
      c.translate(ax - m - 5, 0);
      stroke(c, up ? 'M0 5V-5M-4-1L0-5 4-1' : 'M0-5V5M-4 1L0 5 4 1', fg, 2);
    });
  },
  pl: ([, g, colName], dark) => {
    const path = MAP_LAYERS.GLYPHS[g], col = MAP_LAYERS.COLORS[colName as MapColorName];
    return !path || !col ? null : makeSprite(32, 32, (c) => {
      for (const [r, fill, sh] of [[13, '#FFFFFF', SH], [11.25, dark && colName === 'navy' ? '#4A6AA3' : col.fill]] as const) disc(c, 16, 16, r, fill, 0, sh);
      c.transform(15 / 24, 0, 0, 15 / 24, 8.5, 8.5);
      stroke(c, path, col.ink, 2.5);
    });
  },
  arr: () => makeSprite(9, 9, (c) => Object.assign(c, { fillStyle: INK }).fill(new Path2D('M1.2 1L8 4.5 1.2 8 2.8 4.5Z'))),
  pin: () => makeSprite(26, 26, (c) => ([[9, '#FFFFFF', 0, SH], [5.5, INK, 4]] as const).forEach(([r, col, lw, sh]) => disc(c, 13, 13, r, col, lw, sh))),
  portal: (_, dark) => makeSprite(16, 15, (c) => [dark ? INK : '#fff', dark ? '#F2F3F5' : INK].forEach((col, i) => stroke(c, 'M3 12V8A5 5 0 0 1 13 8V12', col, i ? 2 : 4))),
};
const drawCanvasSprite = (id: string, p = id.split('|')) => DRAW[p[0]]?.(p, p[p.length - 1] === 'dark') ?? null;
const canvases = new Map<string, Sprite | null>();
export function spriteImage(id: string): Sprite | null {
  if (canvases.has(id)) return canvases.get(id)!;
  const rn = id.startsWith('rn|') ? roadNumberPlate(id) : null;
  const out = rn ? { img: makeSprite(rn.data.width, rn.data.height, (c) => c.putImageData(rn.data, 0, 0), 1).img, ratio: rn.ratio } : drawCanvasSprite(id);
  if (canvases.size > 500) canvases.clear();
  return canvases.set(id, out).get(id)!;
}
export const start = () => map.setMissingStyleImageResolver((id) => {
  if (map.hasImage(id)) return;
  const rn = id.startsWith('rn|') ? roadNumberPlate(id) : null, s = rn ? null : drawCanvasSprite(id);
  const img = rn ?? (s && { data: s.img.getContext('2d')!.getImageData(0, 0, s.img.width, s.img.height), ratio: s.ratio });
  if (img) map.addImage(id, img.data, { pixelRatio: img.ratio });
});
