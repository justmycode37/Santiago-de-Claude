// The shape of the menu's blur, after the iPhone app's MenuVeil: strong along the whole left side, as far as the words reach where words
// stand and much less far elsewhere, with a contour so calm that no single line is to be seen in it, and one long fade.
export interface Word {
  right: number;
  top: number;
  bottom: number;
}
/** `start` and `fade`: where it is all there and how far it takes from there to nothing, from the words' ends. `least`: its reach where no words are. */
export interface Veil {
  start: number;
  fade: number;
  least: number;
}
/** Over a page that is all softly blurred, and as the desktop's sidebar, beside which the page must be sharp. */
export const OVER: Veil = { start: -75, fade: 250, least: 39 },
  BESIDE: Veil = { start: -30, fade: 125, least: 60 };
/** Narrow, under the icons alone; and opened over a column, whose own words must not be read through it. */
export const ICONS: Veil = { start: -14, fade: 40, least: 50 },
  COLUMN: Veil = { start: 0, fade: 170, least: 200 };
export const STEP = 6;
const NEAR = 35,
  CALM = 110,
  SLACK = 22;
export function share(x: number, reach: number, veil: Veil) {
  const t = Math.min(1, Math.max(0, (x - reach - veil.start) / veil.fade));
  return 1 - t * t * t * (t * (6 * t - 15) + 10);
}
/** Of that, how much of each of the two blurs that lie one over the other. */
export const parts = (s: number) => [1 - (1 - s) * (1 - s), s * s];
/** How far it reaches in each row of STEP px from the top. */
export function reaches(rows: number, words: Word[], veil: Veil) {
  const far = Math.ceil((3 * CALM) / STEP),
    raw = Array.from({ length: rows + 2 * far }, (_, i) => {
      const y = (i - far + 0.5) * STEP;
      return words.reduce(
        (most, w) => (y > w.top - NEAR && y < w.bottom + NEAR ? Math.max(most, w.right) : most),
        veil.least,
      );
    });
  const weights = Array.from({ length: 2 * far + 1 }, (_, i) => Math.exp(-((((i - far) * STEP) / CALM) ** 2) / 2)),
    sum = weights.reduce((a, b) => a + b, 0);
  const calmed = Array.from(
    { length: rows },
    (_, row) => weights.reduce((all, w, i) => all + w * raw[row + i], 0) / sum,
  );
  const lift = words.reduce(
    (most, w) =>
      ((at) => (at === undefined ? most : Math.max(most, w.right - SLACK - at)))(
        calmed[Math.floor((w.top + w.bottom) / 2 / STEP)],
      ),
    0,
  );
  return calmed.map((r) => r + lift);
}
/** The two blurs' masks as pictures, one pixel for STEP px. */
export function masks(width: number, height: number, words: Word[], veil: Veil): string[] {
  const w = Math.ceil(width / STEP),
    h = Math.ceil(height / STEP),
    rows = reaches(h, words, veil);
  return [0, 1].map((k) => {
    const canvas = Object.assign(document.createElement('canvas'), { width: w, height: h }),
      g = canvas.getContext('2d')!,
      img = g.createImageData(w, h);
    for (let y = 0; y < h; y++)
      for (let x = 0; x < w; x++)
        img.data[(y * w + x) * 4 + 3] = Math.round(parts(share((x + 0.5) * STEP, rows[y], veil))[k] * 255);
    g.putImageData(img, 0, 0);
    return `url(${canvas.toDataURL()})`;
  });
}
