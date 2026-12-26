// The journey on the map in the new look, as the iPhone app draws it: rides smooth and round in their colour, without a dark outline; walks as quiet
// dots; signs on small plates. Only with ?look=13 (journey-map.ts, overlays.ts); the ids of the layers stay, so that the rest of the app finds them.
import type * as maplibregl from 'maplibre-gl';
type Layers = { below: maplibregl.LayerSpecification[]; above: maplibregl.LayerSpecification[] };
type Ctx = CanvasRenderingContext2D;
type Drawer = (p: string[], dark: boolean) => { img: HTMLCanvasElement; ratio: number } | null;
type Shadow = [number, number, string?];
interface Tools {
  makeSprite(w: number, h: number, draw: (c: Ctx) => void): { img: HTMLCanvasElement; ratio: number };
  pill(c: Ctx, x: number, y: number, w: number, h: number, r: number, col: string, lw?: number, sh?: Shadow): void;
  disc(c: Ctx, x: number, y: number, r: number, col: string, lw?: number, sh?: Shadow): void;
  stroke(c: Ctx, path: string, col: string, w: number): void;
  drawText(c: Ctx, t: string, x: number, y: number, font: string, col: string): void;
  textW(t: string, font: string): number;
  FONT: string;
}
const INK = '#151515', CLOUD = '#E5E5E5', PAPER = '#FFFFFF', COAL = '#212121';
export const walkInk = (dark: boolean) => (dark ? CLOUD : '#444444'), byZoom = (...stops: number[]) => ['interpolate', ['linear'], ['zoom'], ...stops] as unknown as maplibregl.ExpressionSpecification;
const NONE = ['==', ['get', 'kind'], '-'] as unknown as maplibregl.FilterSpecification;
/** Replaced by the lines and dots of this look, or not drawn in it. */
const GONE = /^route-(depth-\d|walk-casing|walk-casing-under|walk-arrows-under|ride-casing-under)$/;
/** Below the ground these lie flat only on a flat map; tilted, xray.ts draws them at their depth. */
export const CALM_WIDTHS: [string, number, number][] = [['route-walk-tunnel', 3.5, 6], ['route-ride-tunnel', 6, 8]];
export function calmRoute({ below, above }: Layers, dark: boolean): Layers {
  const ground = dark ? INK : PAPER, dots = { 'line-width': byZoom(10, 3.5, 17, 6), 'line-dasharray': [0.01, 1.75] }, round = { 'line-cap': 'round', 'line-join': 'round' };
  const faint = (share: number) => `rgba(${dark ? '229,229,229' : '68,68,68'},${share})`;
  const change: Record<string, { paint?: object; layout?: object; minzoom?: number }> = {
    'route-ride-casing': { paint: { 'line-color': ground, 'line-width': byZoom(10, 9, 17, 11) } },
    'route-ride': { paint: { 'line-width': byZoom(10, 6, 17, 8) } },
    'route-ride-tunnel': { paint: { 'line-width': byZoom(10, 6, 17, 8), 'line-dasharray': [0.01, 1.6] }, layout: round },
    'route-walk': { paint: { 'line-color': walkInk(dark), ...dots }, layout: round },
    'route-walk-tunnel': { paint: { 'line-color': faint(0.5), ...dots }, layout: round },
    'route-walk-approx': { paint: { 'line-color': faint(0.6), ...dots }, layout: round },
    'route-walk-covered': { paint: { 'line-color': faint(0.6), 'line-width': byZoom(15, 1, 17, 1.5), 'line-dasharray': [1, 0] } },
    'route-walk-arrows': { layout: { 'symbol-spacing': 70, 'icon-size': 1 }, minzoom: 15.5 },
    'route-stops': { paint: { 'circle-color': PAPER } },
    'route-door': { paint: { 'circle-radius': 5, 'circle-color': dark ? '#65B5CE' : '#176B87', 'circle-stroke-color': PAPER, 'circle-stroke-width': 1.5 } },
    'route-interchange': { layout: { visibility: 'none' } },
  };
  const calm = (l: maplibregl.LayerSpecification) => {
    const c = change[l.id], hidden = GONE.test(l.id) ? { filter: NONE } : null;
    return !c && !hidden ? l : { ...l, ...hidden, ...(c?.minzoom && { minzoom: c.minzoom }), ...(c?.paint && { paint: { ...l.paint, ...c.paint } }),
      ...(c?.layout && { layout: { ...l.layout, ...c.layout } }) } as maplibregl.LayerSpecification;
  };
  return { below: below.map(calm), above: above.map(calm) };
}
const WAY: Record<string, string> = {
  stairs: 'M0 4h3v-3h3v-3h3v-3', ramp: 'M0 4h2l7-7h2', escalator: 'M0 4h2l7-7h2', lift: 'M1-4.5h8a1 1 0 0 1 1 1v7a1 1 0 0 1-1 1h-8a1 1 0 0 1-1-1v-7a1 1 0 0 1 1-1ZM3.4-.8 5-2.4 6.6-.8M3.4 1 5 2.6 6.6 1',
};
export function calmSigns(draw: Record<string, Drawer>, { makeSprite, pill, disc, stroke, drawText, textW, FONT }: Tools) {
  /** Up or down to another level: a small plate with how, which way and where to. */
  draw.lv = (p, dark) => {
    const up = p[1] === 'u', label = p[2] || '', way = WAY[p.length > 4 ? p[3] : ''], font = `600 12px ${FONT}`, ink = dark ? '#F6F6F6' : INK;
    const h = 20, m = 5, g = way ? 15 : 0, w = textW(label, font) + g + 25, cy = m + h / 2;
    return makeSprite(w + m * 2, h + m * 2, (c) => {
      pill(c, m, m, w, h, 6, dark ? COAL : PAPER, 0, [3, 0.5, 'rgba(0,0,0,.2)']);
      c.save();
      c.translate(m + 7, cy);
      if (way) stroke(c, way, ink, 1.4);
      c.translate(g + 3, 0);
      stroke(c, up ? 'M0 4V-4M-3-1L0-4 3-1' : 'M0-4V4M-3 1L0 4 3 1', ink, 1.5);
      c.restore();
      drawText(c, label, m + g + 18, cy + 0.5, font, ink);
    });
  };
  /** Where a ride is boarded: "Platform 7" on a small dark plate, as at the station. */
  draw.sg = (p, dark) => {
    const label = p[2] || '', noun = p.length > 4 ? p[3] : '', big = `700 17px ${FONT}`, small = `600 12px ${FONT}`, h = 28, m = 6, edge = dark ? CLOUD : PAPER;
    if (!label) return makeSprite(26, 26, (c) => (disc(c, 13, 13, 7, edge, 0, [3, 1, 'rgba(0,0,0,.25)']), disc(c, 13, 13, 5.5, INK)));
    const lw = textW(label, big), nw = noun ? textW(noun, small) + 6 : 0, w = Math.max(h, lw + nw + 18), x = m + (w - lw - nw) / 2;
    return makeSprite(w + m * 2, h + m * 2, (c) => {
      pill(c, m, m, w, h, 7, edge, 0, [4, 1, 'rgba(0,0,0,.25)']);
      pill(c, m + 1, m + 1, w - 2, h - 2, 6, INK);
      if (noun) drawText(c, noun, x, m + h / 2 + 1.5, small, PAPER);
      drawText(c, label, x + nw, m + h / 2 + 0.5, big, PAPER);
    });
  };
  /** Which way a walk goes, between its dots. */
  draw.arr = (_, dark) => makeSprite(14, 14, (c) => (disc(c, 7, 7, 6.5, dark ? INK : PAPER), stroke(c, 'M5.4 3.7 8.8 7 5.4 10.3', dark ? '#F6F6F6' : INK, 1.8)));
}
