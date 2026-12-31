// The new look's signs on the map (?look=13), in the sizes and forms of the iPhone's MapDraw.swift: few and quiet, grey on a small sheet, and only stops, pins and what is
// chosen in petrol. Ids are those of overlays.ts (`drawCanvasSprite`) and of map13-ground.ts (`s13|…`); the last part is the theme.
import { MAP_LAYERS } from '../map-layers.ts';
type Ctx = CanvasRenderingContext2D;
export type Sign = { img: HTMLCanvasElement; ratio: number };
export const FONT =
  '-apple-system, BlinkMacSystemFont, system-ui, "Segoe UI", Roboto, "Helvetica Neue", Arial, sans-serif';
export const TONES = {
  light: {
    sheet: '#FFFFFF',
    edge: '#E5E5E5',
    ink: '#444444',
    accent: '#176B87',
    onAccent: '#FFFFFF',
    ground: '#FFFFFF',
  },
  dark: {
    sheet: '#212121',
    edge: '#444444',
    ink: '#E5E5E5',
    accent: '#65B5CE',
    onAccent: '#151515',
    ground: '#151515',
  },
} as const;
type Tones = (typeof TONES)['light' | 'dark'];
let probe: Ctx | null = null;
const wide = (t: string, font: string) =>
  Math.ceil(
    Object.assign((probe ??= document.createElement('canvas').getContext('2d')!), { font }).measureText(t).width,
  );
/** A picture of w × h points with `bleed` round it for its shadow. */
function sign(w: number, h: number, bleed: number, draw: (c: Ctx, w: number, h: number) => void): Sign {
  const ratio = Math.min(3, Math.max(2, Math.ceil(window.devicePixelRatio || 1)));
  const img = Object.assign(document.createElement('canvas'), {
      width: Math.ceil((w + 2 * bleed) * ratio),
      height: Math.ceil((h + 2 * bleed) * ratio),
    }),
    c = img.getContext('2d', { willReadFrequently: true })!;
  c.scale(ratio, ratio);
  c.translate(bleed, bleed);
  draw(c, w, h);
  return { img, ratio };
}
function fill(c: Ctx, colour: string, path: () => void, shadow?: [blur: number, y: number, alpha: number]) {
  c.save();
  if (shadow)
    Object.assign(c, {
      shadowColor: `rgba(0,0,0,${shadow[2]})`,
      shadowBlur: shadow[0] * c.getTransform().a,
      shadowOffsetY: shadow[1] * c.getTransform().a,
    });
  c.beginPath();
  path();
  Object.assign(c, { fillStyle: colour }).fill();
  c.restore();
}
const disc = (c: Ctx, x: number, y: number, r: number, colour: string, shadow?: [number, number, number]) =>
  fill(c, colour, () => c.arc(x, y, r, 0, Math.PI * 2), shadow);
const plate = (
  c: Ctx,
  inset: number,
  w: number,
  h: number,
  r: number,
  colour: string,
  shadow?: [number, number, number],
) => fill(c, colour, () => c.roundRect(inset, inset, w - 2 * inset, h - 2 * inset, r), shadow);
/** A small sheet for a glyph or some words, with a thin edge. */
const sheet = (c: Ctx, w: number, h: number, r: number, t: Tones) => (
  plate(c, 0, w, h, r, t.edge, [2.5, 0.5, 0.18]), plate(c, 0.75, w, h, r - 0.75, t.sheet)
);
const text = (c: Ctx, s: string, x: number, y: number, font: string, colour: string, centred = false) =>
  Object.assign(c, {
    font,
    fillStyle: colour,
    textBaseline: 'middle',
    textAlign: centred ? 'center' : 'left',
  }).fillText(s, x, y);
const line = (c: Ctx, d: string, colour: string, width: number) =>
  Object.assign(c, { strokeStyle: colour, lineWidth: width, lineCap: 'round', lineJoin: 'round' }).stroke(
    new Path2D(d),
  );
/** Down a slope, bent forward, a pole behind. */
const SKIER = 'M2.5 15.5L20.5 21.8M12.4 9L8 11.4L12.6 14.2L10.6 18.2M12.4 9L15.4 11.6L19 11.6M8 11.4L3.4 9.6';
/** `parts`: the id cut at its bars. null: not one of the look's own, the app draws it as before. */
export function sign13(parts: string[], dark: boolean): Sign | null {
  const t = TONES[dark ? 'dark' : 'light'],
    [kind, name = ''] = parts;
  switch (kind) {
    case 's13': {
      if (name === 'station' || name === 'station_far') {
        const s = name === 'station' ? 12 : 10;
        return sign(s, s, 2, (c) => (plate(c, 0, s, s, 2.5, t.sheet, [1.5, 0, 0.2]), plate(c, 1.5, s, s, 1, t.accent)));
      }
      if (name === 'edge') {
        // (a platform, bay or pier: its number, on a sheet that is made once and grows with the zoom)
        const r = 11,
          font = `600 ${r * 1.3}px ${FONT}`,
          w = Math.max(2 * r, wide(parts[2], font) + r * 0.9);
        return sign(
          w,
          2 * r,
          3,
          (c) => (sheet(c, w, 2 * r, r * 0.6, t), text(c, parts[2], w / 2, r + 0.5, font, t.accent, true)),
        );
      }
      const s = name === 'dot' ? 9 : name === 'bay' ? 12 : 7;
      return sign(
        s,
        s,
        2,
        (c) => (disc(c, s / 2, s / 2, s / 2, t.sheet, [1.5, 0, 0.2]), disc(c, s / 2, s / 2, s / 2 - 1.5, t.accent)),
      );
    }
    case 'vh':
    case 'vo': {
      // a vehicle's badge: its line's number; from further away a dot. `vo`: without live data, only outlined
      const [, , bg, fg, label = ''] = parts,
        extra = parts[5] === 'x',
        open = kind === 'vo',
        font = `700 12px ${FONT}`;
      if (!label)
        return sign(
          11,
          11,
          3,
          (c) => (disc(c, 5.5, 5.5, 5.5, '#' + bg, [2, 0.5, 0.3]), open && disc(c, 5.5, 5.5, 3.5, t.sheet)),
        );
      const h = extra ? 20 : 18,
        w = Math.max(20, wide(label, font) + (extra ? 14 : 10)),
        ink = open ? t.ink : '#' + fg;
      return sign(w, h, 4, (c) => {
        plate(c, 0, w, h, 5.5, '#' + bg, [2.5, 0.5, 0.25]);
        if (open) plate(c, 1.5, w, h, 4, t.sheet);
        if (extra) {
          const inset = open ? 3 : 1.75;
          c.beginPath();
          c.roundRect(inset, inset, w - 2 * inset, h - 2 * inset, open ? 2.5 : 4);
          c.setLineDash([2.5, 2]);
          Object.assign(c, { lineWidth: 1, strokeStyle: ink }).stroke();
        }
        text(c, label, w / 2, h / 2 + 0.5, font, ink, true);
      });
    }
    case 'pl': {
      // a place: its glyph on a small white disc
      const path = MAP_LAYERS.GLYPHS[name];
      return path
        ? sign(22, 22, 6, (c) => {
            sheet(c, 22, 22, 11, t);
            c.transform(12 / 24, 0, 0, 12 / 24, 5, 5);
            line(c, path, t.ink, 2.3);
          })
        : null;
    }
    case 'area':
      return sign(28, 28, 6, (c) => {
        // a ski or bike area from afar
        sheet(c, 28, 28, 14, t);
        c.translate(6.5, 6.5);
        c.scale(15 / 24, 15 / 24);
        if (name === 'ski') disc(c, 14.8, 4.2, 2.4, t.ink);
        line(c, name === 'ski' ? SKIER : MAP_LAYERS.GLYPHS.bike, t.ink, 2.2);
      });
    default:
      return null;
  }
}
