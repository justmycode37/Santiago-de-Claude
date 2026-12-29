// The shade under white words on a photo (the iPhone app's PhotoShade and PhotoCrop): the photo multiplied by a deep colour of its own, blue over snow, green over a
// lake, only as deep as white needs on that very part of it. Pure numbers; poster.ts reads the photo and draws.
export type Rgb = [number, number, number];
export interface Box {
  x: number;
  y: number;
  width: number;
  height: number;
}
/** White words have to have this much contrast (WCAG AA), with more contrast asked for that (AAA). */
export const WORDS = 4.5,
  STRONG = 7;
/** The brightest specks left out, and a little more than asked for: the few pixels it is worked out on are means. */
const SHARE = 0.99,
  MARGIN = 1.06,
  BLUE = 0.58;
const linear = (v: number) => (v <= 0.04045 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4),
  LIGHTS = Float64Array.from({ length: 4096 }, (_, i) => linear(i / 4095));
const light = (v: number) => LIGHTS[Math.round(Math.min(1, Math.max(0, v)) * 4095)];
export const luminance = ([r, g, b]: Rgb) => 0.2126 * light(r) + 0.7152 * light(g) + 0.0722 * light(b);
/** White on that. */
export const contrast = (l: number) => 1.05 / (l + 0.05);
export const times = (a: Rgb, b: Rgb) => a.map((v, i) => v * b[i]) as Rgb;
export const hsv = (h: number, s: number, v: number) =>
  [5, 3, 1].map((n) => ((k) => v - v * s * Math.max(0, Math.min(k, 4 - k, 1)))((n + h * 6) % 6)) as Rgb;
export const css = (c: Rgb) => `rgb(${c.map((v) => Math.round(v * 255)).join(' ')})`;
export const ofHex = (hex: string) => [1, 3, 5].map((i) => parseInt(hex.slice(i, i + 2), 16) / 255) as Rgb;
/** 1 for the blue of a clear sky, near nothing from green round to violet. */
export const blueness = (h: number) => Math.max(0, Math.cos((h - BLUE) * 2 * Math.PI)) ** 5;
/** The mean of the hues, each by how much colour it has; without any, the blue of a shadow. (A grey sky often leans to violet: nobody sees that in the photo.) */
export function hueOf(pixels: Rgb[]): number {
  let x = 0,
    y = 0,
    sum = 0;
  for (const [r, g, b] of pixels) {
    const most = Math.max(r, g, b),
      c = most - Math.min(r, g, b);
    if (c <= 0.02) continue;
    const a = ((most === r ? (g - b) / c : most === g ? 2 + (b - r) / c : 4 + (r - g) / c) / 6) * 2 * Math.PI;
    [x, y, sum] = [x + Math.cos(a) * c, y + Math.sin(a) * c, sum + c];
  }
  if (sum <= 0.02 * Math.max(1, pixels.length) || Math.hypot(x, y) <= 0.1 * sum) return BLUE;
  const h = (Math.atan2(y, x) / (2 * Math.PI) + 1) % 1;
  return h >= 0.585 && h <= 0.86 ? BLUE : h;
}
/** From none over a clear colour to a dark one of this hue, `t` 0…1. */
export const step = (t: number, hue: number) => hsv(hue, Math.min(0.14 + 0.62 * blueness(hue), t * 1.7), 1 - 0.86 * t);
/** The least that gives white its contrast on all of these; null: they are dark enough. */
export function shadeFor(pixels: Rgb[], asked = WORDS, hue = hueOf(pixels)): Rgb | null {
  const n = pixels.length,
    most = 1.05 / (asked * MARGIN) - 0.05,
    specks = n - 1 - Math.min(n - 1, Math.floor(n * SHARE));
  const holds = (s: Rgb) => {
    let over = 0;
    for (const p of pixels)
      if (
        0.2126 * light(p[0] * s[0]) + 0.7152 * light(p[1] * s[1]) + 0.0722 * light(p[2] * s[2]) > most &&
        ++over > specks
      )
        return false;
    return true;
  };
  if (!n || holds([1, 1, 1])) return null;
  let low = 0,
    high = 1;
  for (let i = 0; i < 9; i++)
    ((mid) => {
      if (holds(step(mid, hue))) high = mid;
      else low = mid;
    })((low + high) / 2);
  return step(high, hue);
}
/** The colour a photo goes over into white in. */
export const hazeOf = (hue: number) => hsv(hue, 0.16 + 0.34 * blueness(hue), 0.93);

/** Where the whole photo lies in its place, filling it with its focus in the middle, or `height` of the way down, as far as the photo allows. explore.css does the same. */
export function crop(
  ratio: number,
  focus: [number, number],
  place: { width: number; height: number },
  height = 0.5,
): Box {
  const w = Math.max(place.width, place.height * ratio),
    h = w / ratio,
    at = (whole: number, part: number, f: number, to: number) =>
      Math.min(0, Math.max(part - whole, part * to - whole * f));
  return { x: at(w, place.width, focus[0], 0.5), y: at(h, place.height, focus[1], height), width: w, height: h };
}
/** A photo in few pixels. */
export interface Ground {
  width: number;
  height: number;
  pixels: Rgb[];
}
/** Those under `area` of the place. */
export function pixelsIn(g: Ground, lies: Box, area: Box): Rgb[] {
  const cut = (from: number, to: number, n: number) =>
    ((a) => [a, Math.max(a + 1, Math.min(n, Math.ceil(to * n)))])(Math.max(0, Math.min(n - 1, Math.floor(from * n))));
  const [x0, x1] = cut((area.x - lies.x) / lies.width, (area.x + area.width - lies.x) / lies.width, g.width),
    [y0, y1] = cut((area.y - lies.y) / lies.height, (area.y + area.height - lies.y) / lies.height, g.height);
  return Array.from({ length: y1 - y0 }, (_, i) =>
    g.pixels.slice((y0 + i) * g.width + x0, (y0 + i) * g.width + x1),
  ).flat();
}
