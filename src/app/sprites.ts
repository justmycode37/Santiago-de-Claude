import { map } from './map.ts';
import { WALK } from './journey-map.ts';
import { MAP_LAYERS, type MapColorName } from '../map-layers.ts';
import { contrast } from '../line-colors.ts';
import { roadNumberPlate } from '../map-style.ts';

interface CanvasSprite { img: HTMLCanvasElement; ratio: number }
type GlyphOp = string | [string, number] | [number, number, number, number, number] | [number, number, number];

const FONT = 'system-ui, -apple-system, "Segoe UI", Roboto, "Helvetica Neue", Arial, sans-serif';
export const INK = '#14161A';
let probeCtx: CanvasRenderingContext2D | null = null;
const textW = (text: string, font: string) => {
  probeCtx ??= document.createElement('canvas').getContext('2d')!;
  probeCtx.font = font;
  return probeCtx.measureText(text).width;
};
function mkCanvas(w: number, h: number, ratio: number): [HTMLCanvasElement, CanvasRenderingContext2D] {
  const c = document.createElement('canvas');
  c.width = Math.ceil(w * ratio);
  c.height = Math.ceil(h * ratio);
  const ctx = c.getContext('2d', { willReadFrequently: true })!;
  ctx.scale(ratio, ratio);
  return [c, ctx];
}
const shadow = (ctx: CanvasRenderingContext2D, fn: () => void, blur = 3, y = 1, color = 'rgba(8,10,14,.35)') => {
  ctx.shadowColor = color; ctx.shadowBlur = blur; ctx.shadowOffsetY = y; fn(); ctx.shadowColor = 'transparent';
};
const disc = (ctx: CanvasRenderingContext2D, x: number, y: number, r: number, fill: string) => {
  ctx.fillStyle = fill; ctx.beginPath(); ctx.arc(x, y, r, 0, Math.PI * 2); ctx.fill();
};
const pill = (ctx: CanvasRenderingContext2D, x: number, y: number, w: number, h: number, r: number, fill: string) => {
  ctx.fillStyle = fill; ctx.beginPath(); ctx.roundRect(x, y, w, h, r); ctx.fill();
};

const VEHICLE_GLYPH: Record<string, GlyphOp[]> = {
  rail: ['M8 2.5h8a4 4 0 0 1 4 4V15a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2V6.5a4 4 0 0 1 4-4zM4 10h16M8 17l-2 3M16 17l2 3', ['M3 21h18', 2.4], ['M8.6 13.6h.01M15.4 13.6h.01', 2.6]],
  tram: [[6, 5.5, 12, 11.5, 3], 'M6 11.5h12M9.5 20.5l1-3.5M14.5 20.5l-1-3.5M12 5.5V3M9 3h6', ['M9.5 14.2h.01M14.5 14.2h.01', 2.6]],
  bus: [[5, 3.5, 14, 13.5, 2.5], 'M5 10.5h14M3 6v3.5M21 6v3.5', [8.2, 19, 1.9], [15.8, 19, 1.9], ['M8.6 13.8h.01M15.4 13.8h.01', 2.6]],
  boat: ['M3 18.5c1.5 1.4 3 1.4 4.5 0s3-1.4 4.5 0 3 1.4 4.5 0 3-1.4 4.5 0M5.2 15l-1-4h15.6l-1 4M8 11V6.5h8V11M12 6.5V4'],
  cable: ['M3 5.5l18-2.5M12 4.3V8M7 13h10', [7, 8, 10, 10.5, 2.5]],
  funicular: ['M3 20.5L21 9.5M6.5 16.6V11l9-5.5v5.6M6.5 13.4l9-5.5'],
};
const GLYPH_MAP: Record<string, string> = { rail: 'rail', rack: 'rail', tram: 'tram', metro: 'tram', boat: 'boat', cableway: 'cable', lift: 'cable', funicular: 'funicular' };
export const vehicleGlyph = (mode: string) => GLYPH_MAP[mode] || 'bus';

function vehicleSprite(glyph: string, bg: string, fg: string, label: string, extra: boolean, dark: boolean, ratio: number): CanvasSprite {
  const h = 26, g = 18, m = 4, font = `800 14px ${FONT}`, w = label ? Math.max(h, 18 + g + textW(label, font)) : h;
  const [img, ctx] = mkCanvas(w + m * 2, h + m * 2, ratio);
  const plain = dark ? '#0B0D10' : '#FFFFFF', rim = extra ? WALK : contrast(bg, plain) < 1.25 ? fg : plain, e = extra ? 2.2 : 1.5;
  shadow(ctx, () => pill(ctx, m - e, m - e, w + e * 2, h + e * 2, h / 2 + e, rim));
  pill(ctx, m, m, w, h, h / 2, bg);
  ctx.save(); ctx.translate(m + (label ? 5 : (w - g) / 2), m + (h - g) / 2); ctx.scale(g / 24, g / 24);
  ctx.strokeStyle = fg; ctx.lineCap = 'round'; ctx.lineJoin = 'round';
  for (const op of VEHICLE_GLYPH[glyph] || VEHICLE_GLYPH.bus) {
    if (typeof op === 'string') { ctx.lineWidth = 2.2; ctx.stroke(new Path2D(op)); }
    else if (typeof op[0] === 'string') { ctx.lineWidth = op[1]; ctx.stroke(new Path2D(op[0])); }
    else if (op.length === 5) { ctx.lineWidth = 2.2; ctx.beginPath(); ctx.roundRect(op[0], op[1], op[2], op[3], op[4]); ctx.stroke(); }
    else if (op.length === 3) disc(ctx, op[0], op[1], op[2], fg);
  }
  ctx.restore();
  if (label) { ctx.fillStyle = fg; ctx.font = font; ctx.textBaseline = 'middle'; ctx.fillText(label, m + 9 + g, m + h / 2 + 0.5); }
  return { img, ratio };
}

function signSprite(label: string, noun: string, dark: boolean, ratio: number): CanvasSprite {
  const h = 38, m = 6, bg = dark ? '#F2F3F5' : INK, ink = dark ? INK : '#FFFFFF', outline = dark ? '#0B0D10' : '#FFFFFF';
  if (!label) {
    const r = 16, cx = m + r, [img, ctx] = mkCanvas(32 + m * 2, 32 + m * 2, ratio);
    shadow(ctx, () => disc(ctx, cx, cx, r, outline), 6, 2, 'rgba(8,12,24,.4)');
    disc(ctx, cx, cx, r - 1.6, bg); disc(ctx, cx, cx, r * 0.36, WALK);
    return { img, ratio };
  }
  const f1 = `800 21px ${FONT}`, f2 = `600 11px ${FONT}`, tw = textW(label, f1), nw = noun ? textW(noun, f2) + 6 : 0, w = Math.max(h, tw + nw + 18);
  const [img, ctx] = mkCanvas(w + m * 2, h + m * 2, ratio);
  shadow(ctx, () => pill(ctx, m - 1.5, m - 1.5, w + 3, h + 3, 8.5, outline), 6, 2, 'rgba(8,12,24,.4)');
  ctx.save(); ctx.beginPath(); ctx.roundRect(m, m, w, h, 7); ctx.clip();
  ctx.fillStyle = bg; ctx.fillRect(m, m, w, h);
  ctx.fillStyle = WALK; ctx.fillRect(m, m + h - 4.5, w, 4.5); ctx.restore();
  ctx.fillStyle = ink; ctx.textBaseline = 'middle';
  const cy = m + (h - 4.5) / 2 + 0.5;
  let x = m + (w - tw - nw) / 2;
  if (noun) { ctx.font = f2; ctx.fillText(noun, x, cy + 0.5); x += nw; }
  ctx.font = f1; ctx.fillText(label, x, cy);
  return { img, ratio };
}

function levelSprite(up: boolean, label: string, conn: string, dark: boolean, ratio: number): CanvasSprite {
  const font = `700 13px ${FONT}`, glyph = conn ? 14 : 0, h = 21, w = textW(label, font) + glyph + 25, m = 3;
  const [img, ctx] = mkCanvas(w + m * 2, h + m * 2, ratio), fg = dark ? '#F2F3F5' : INK;
  shadow(ctx, () => pill(ctx, m, m, w, h, h / 2, dark ? '#23272E' : '#FFFFFF'), 4, 1);
  ctx.strokeStyle = fg; ctx.lineWidth = 1.5;
  ctx.beginPath(); ctx.roundRect(m + 0.75, m + 0.75, w - 1.5, h - 1.5, (h - 1.5) / 2); ctx.stroke();
  const ax = m + glyph + 9, cy = m + h / 2, d = up ? -1 : 1, x = m + 5;
  ctx.lineWidth = 2; ctx.lineCap = 'round'; ctx.lineJoin = 'round'; ctx.beginPath();
  if (conn === 'lift') { ctx.roundRect(x + 1, cy - 5, 10, 10, 1); ctx.moveTo(x + 6, cy - 4); ctx.lineTo(x + 6, cy + 4); }
  else if (conn === 'stairs') { ctx.moveTo(x, cy + 4); for (let k = 0; k < 3; k++) { ctx.lineTo(x + (k + 1) * 3, cy + 4 - k * 3); ctx.lineTo(x + (k + 1) * 3, cy + 1 - k * 3); } }
  else if (conn === 'escalator' || conn === 'ramp') {
    for (const dy of conn === 'escalator' ? [4, 1] : [4]) { ctx.moveTo(x, cy + dy); ctx.lineTo(x + 2, cy + dy); ctx.lineTo(x + 9, cy + dy - 7); ctx.lineTo(x + 12, cy + dy - 7); }
  }
  ctx.moveTo(ax, cy - 5 * d); ctx.lineTo(ax, cy + 5 * d);
  ctx.moveTo(ax - 4, cy + d); ctx.lineTo(ax, cy + 5 * d); ctx.lineTo(ax + 4, cy + d);
  ctx.stroke();
  ctx.fillStyle = fg; ctx.font = font; ctx.textBaseline = 'middle'; ctx.fillText(label, ax + 8, cy + 0.5);
  return { img, ratio };
}

function drawCanvasSprite(id: string): CanvasSprite | null {
  const ratio = Math.min(3, Math.max(2, Math.ceil(window.devicePixelRatio || 1))), p = id.split('|'), dark = p[p.length - 1] === 'dark';
  if (p[0] === 'vh') return vehicleSprite(p[1], '#' + p[2], '#' + p[3], p[4] || '', p[5] === 'x', dark, ratio);
  if (p[0] === 'sg') return signSprite(p[2] || '', p.length > 4 ? p[3] : '', dark, ratio);
  if (p[0] === 'lv') return levelSprite(p[1] === 'u', p[2] || '', p.length > 4 ? p[3] : '', dark, ratio);
  if (p[0] === 'pl') {
    const path = MAP_LAYERS.GLYPHS[p[1]], col = MAP_LAYERS.COLORS[p[2] as MapColorName];
    if (!path || !col) return null;
    const [img, ctx] = mkCanvas(32, 32, ratio);
    shadow(ctx, () => disc(ctx, 16, 16, 13, '#FFFFFF'));
    disc(ctx, 16, 16, 11.25, dark && p[2] === 'navy' ? '#4A6AA3' : col.fill);
    ctx.translate(8.5, 8.5); ctx.scale(15 / 24, 15 / 24);
    ctx.strokeStyle = col.ink; ctx.lineWidth = 2.5; ctx.lineCap = 'round'; ctx.lineJoin = 'round'; ctx.stroke(new Path2D(path));
    return { img, ratio };
  }
  if (p[0] === 'arr') {
    const [img, ctx] = mkCanvas(9, 9, ratio);
    ctx.fillStyle = INK; ctx.beginPath(); ctx.moveTo(1.2, 1); ctx.lineTo(8, 4.5); ctx.lineTo(1.2, 8); ctx.lineTo(2.8, 4.5); ctx.closePath(); ctx.fill();
    return { img, ratio };
  }
  if (p[0] === 'pin') {
    const [img, ctx] = mkCanvas(26, 26, ratio);
    shadow(ctx, () => disc(ctx, 13, 13, 9, '#FFFFFF'));
    ctx.strokeStyle = INK; ctx.lineWidth = 4; ctx.beginPath(); ctx.arc(13, 13, 5.5, 0, Math.PI * 2); ctx.stroke();
    return { img, ratio };
  }
  if (p[0] === 'portal') {
    const [img, ctx] = mkCanvas(16, 15, ratio);
    ctx.beginPath(); ctx.moveTo(3, 12); ctx.lineTo(3, 8); ctx.arc(8, 8, 5, Math.PI, Math.PI * 2); ctx.lineTo(13, 12);
    ctx.lineCap = 'round'; ctx.lineWidth = 4; ctx.strokeStyle = dark ? INK : '#fff'; ctx.stroke();
    ctx.lineWidth = 2; ctx.strokeStyle = dark ? '#F2F3F5' : INK; ctx.stroke();
    return { img, ratio };
  }
  return null;
}

const canvases = new Map<string, CanvasSprite | null>();
export function spriteImage(id: string): CanvasSprite | null {
  if (canvases.has(id)) return canvases.get(id)!;
  let out = drawCanvasSprite(id);
  if (!out && id.startsWith('rn|')) {
    const sp = roadNumberPlate(id);
    if (sp) {
      const c = document.createElement('canvas'); c.width = sp.data.width; c.height = sp.data.height;
      c.getContext('2d')!.putImageData(sp.data, 0, 0);
      out = { img: c, ratio: sp.ratio };
    }
  }
  if (canvases.size > 500) canvases.clear();
  canvases.set(id, out);
  return out;
}

export function start() {
  map.setMissingStyleImageResolver((id) => {
    if (map.hasImage(id)) return;
    const rn = id.startsWith('rn|') ? roadNumberPlate(id) : null;
    if (rn) { map.addImage(id, rn.data, { pixelRatio: rn.ratio }); return; }
    const s = drawCanvasSprite(id);
    if (s) map.addImage(id, s.img.getContext('2d')!.getImageData(0, 0, s.img.width, s.img.height), { pixelRatio: s.ratio });
  });
}
