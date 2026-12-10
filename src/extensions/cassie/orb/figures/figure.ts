/**
 * Figures: the things the orb can turn into.
 *
 * `buildFigure` takes a cue (see spec.ts) and lays it out: where the orb's
 * blobs go, how much of the solid shape each one stands for, which parts are
 * pointed out, in which order they appear, and where the few texts sit.
 *
 * Figures are kept plain on purpose: one pictogram, one number, a few bars,
 * one line, one ring. All positions are in body radii with the orb's centre
 * at 0, 0; a figure may use the box from -1.6 to 1.6 in both directions.
 */

import { SIGN_HEIGHT, textLines } from './glyphs.ts';
import { ICON_SHAPES } from './icons.data.ts';
import {
  type FigureDot,
  type FigureForm,
  Ink,
  type Tone,
  boxOutline,
  drawDots,
  ringOutlines,
} from './ink.ts';
import { type Polygon, pathOutlines } from './path.ts';
import type {
  AmountSpec,
  BarsSpec,
  ChecklistSpec,
  FigureMark,
  LayersSpec,
  TimelineSpec,
  UnitsSpec,
  DonutSpec,
  Emphasis,
  IconName,
  IconSpec,
  LineSpec,
  MeterSpec,
  OrbFigureSpec,
  RowSpec,
  SplitSpec,
} from './spec.ts';

export interface FigureLabel {
  x: number;
  y: number;
  text: string;
  /** Optional width of the label's slot, in body radii. */
  width?: number;
  align: 'left' | 'center' | 'right';
  /** Which edge of the text sits on `y`. */
  edge: 'top' | 'middle' | 'bottom';
  look: 'normal' | 'strong' | 'faint' | 'large';
}

export interface OrbFigure {
  readonly kind: OrbFigureSpec['kind'];
  /** Where the orb's blobs go. */
  readonly dots: readonly FigureDot[];
  /** The exact shapes the dots stand for. A dot that names none is shaped by the blobs alone. */
  readonly forms?: readonly FigureForm[];
  readonly labels: readonly FigureLabel[];
  /** One short line shown under the figure, or ''. */
  readonly caption: string;
  /** The figure in words, for people who cannot see it. */
  readonly alt: string;
}

/** How far a figure reaches from the orb's centre, in body radii. */
export const FIGURE_REACH = 1.7;
/** Dots a figure may use at most. The orb has a few more blobs, which then go along unseen. */
export const FIGURE_BUDGET = 560;
/**
 * The caption with no line break inside an amount: "CHF 1’000" and "10 %" stay on one
 * line, as in print, and French punctuation never starts a line. Normal spaces after "CHF",
 * before "%", inside « » and before : ; ? ! become non-breaking ones.
 */
export function keepTogether(text: string): string {
  return (
    text
      .replace(/\b(CHF|Fr\.) (?=[\d’'.,–−-])/g, '$1\u00a0')
      .replace(/(\d) %/g, '$1\u00a0%')
      // A number stays with its word: "30. November", "1er janvier", "3 Monate".
      .replace(/(?<![\d’'.,\u00a0])(\d{1,3}(?:\.|er|re|e|°|ª)?) (?=\p{L})/gu, '$1\u00a0')
      // An amount stays with its currency: "2’500 Franken", "300 francs", "500 Fr.".
      .replace(/(\d[\d’'.,]*) (?=(?:CHF|Fr\.|francs?|Franken|franchi)(?![\p{L}]))/gu, '$1\u00a0')
      // French spacing: no line break inside « … » or before : ; ? !
      .replace(/« /g, '«\u202f')
      .replace(/ ([»:;?!])/g, '\u202f$1')
  );
}

const TAU = Math.PI * 2;
/** Half the width figures are laid out in. */
const HALF = 1.5;

type Labels = FigureLabel[];

function label(
  labels: Labels,
  text: string | undefined,
  x: number,
  y: number,
  options: Partial<Pick<FigureLabel, 'align' | 'edge' | 'look' | 'width'>> = {},
): void {
  if (!text) return;
  labels.push({
    x,
    y,
    text,
    width: options.width,
    align: options.align ?? 'center',
    edge: options.edge ?? 'top',
    look: options.look ?? 'normal',
  });
}

/** The emphasis of entry `index`: its own, or what the figure's highlight makes of it. */
function emphasisOf(own: Emphasis | undefined, index: number, highlight: number | undefined) {
  if (own) return own;
  if (highlight === undefined) return 'normal';
  return index === highlight ? 'accent' : 'faint';
}

const toneOf = (emphasis: Emphasis): Tone =>
  emphasis === 'accent' ? 1 : emphasis === 'faint' ? 2 : 0;

const lookOf = (emphasis: Emphasis): FigureLabel['look'] =>
  emphasis === 'accent' ? 'strong' : emphasis === 'faint' ? 'faint' : 'normal';

// Pictograms and numbers

const outlineCache = new Map<IconName, Polygon[][]>();

/** The outlines of a pictogram in its own 512 x 512 box, one list per filled shape. */
function iconOutlines(name: IconName): Polygon[][] {
  let shapes = outlineCache.get(name);
  if (!shapes) {
    shapes = ICON_SHAPES[name].map((d) => pathOutlines(d, 5));
    outlineCache.set(name, shapes);
  }
  return shapes;
}

/** Draws a pictogram `size` wide and high around a centre. */
function drawIcon(ink: Ink, name: IconName, centreX: number, centreY: number, size: number) {
  const scale = size / 512;
  for (const shape of iconOutlines(name))
    ink.shape(
      shape.map((polygon) =>
        polygon.map((value, i) => (i % 2 ? centreY : centreX) + (value - 256) * scale),
      ),
    );
}

/**
 * Writes a text around a centre, `height` high unless it must shrink to fit
 * `width`. It appears from left to right, starting at `start` and taking `length`.
 */
function drawText(
  ink: Ink,
  text: string,
  centreX: number,
  centreY: number,
  width: number,
  height: number,
  start: number,
  length: number,
  spacing = 0.45,
) {
  const written = textLines(text);
  if (!written.lines.length) return;
  const scale = Math.min(height / SIGN_HEIGHT, width / Math.max(written.width, 1));
  const left = centreX - (written.width * scale) / 2,
    top = centreY - (SIGN_HEIGHT * scale) / 2;
  const span = Math.max(written.width * scale, 0.001);
  const sweep = ink.sweep;
  ink.sweep = (x) => start + (length * (x - left)) / span;
  for (const line of written.lines)
    ink.stroke(
      line.map((value, i) => (i % 2 ? top : left) + value * scale),
      // Strokes of an eighth of the height: sturdy enough to read at phone size.
      scale * 0.9,
      spacing,
    );
  ink.sweep = sweep;
}

/** A pale round drop behind a dark sign. Both are filled by the same fluid as the figure. */
function drawMark(ink: Ink, mark: FigureMark, x: number, y: number, size: number, beat: number) {
  ink.sweep = undefined;
  ink.tone = 2;
  ink.beat(beat, 0.08).stroke([x, y], size * 0.68);
  ink.tone = 1;
  ink.beat(beat + 0.08, 0.12);
  const r = size * 0.22;
  const weight = size * 0.11;
  switch (mark) {
    case 'yes':
      ink.stroke([x - r, y, x - r * 0.28, y + r * 0.72, x + r, y - r * 0.8], weight);
      break;
    case 'no':
      ink.stroke([x - r * 0.8, y - r * 0.8, x + r * 0.8, y + r * 0.8], weight);
      ink.stroke([x - r * 0.8, y + r * 0.8, x + r * 0.8, y - r * 0.8], weight);
      break;
    case 'partly': {
      // A half-filled disc, not a minus: a minus reads as "no" or "less".
      const half: number[] = [];
      for (let i = 0; i <= 16; i++) {
        const angle = Math.PI / 2 + (Math.PI * i) / 16;
        half.push(x + Math.cos(angle) * r * 1.6, y + Math.sin(angle) * r * 1.6);
      }
      ink.shape([half]);
      break;
    }
    case 'question':
      drawText(ink, '?', x, y, size * 0.55, size * 0.59, beat + 0.08, 0.12);
      break;
  }
}

function pictogram(spec: IconSpec | AmountSpec) {
  const name = spec.kind === 'icon' ? spec.name : spec.icon;
  const amount = spec.kind === 'icon' ? spec.amount : spec.text;
  return {
    step: 0.07,
    draw(ink: Ink) {
      const mark = spec.kind === 'icon' ? spec.mark : undefined;
      if (name && mark) {
        const y = amount ? -0.52 : -0.12;
        const size = amount ? 1.62 : 2.04;
        ink.sweep = (x, py) => Math.hypot(x + 0.28, py - y) / size;
        drawIcon(ink, name, -0.28, y, size);
        drawMark(ink, mark, size / 2 + 0.07, y - size * 0.29, 0.64, 0.8);
        if (amount) drawText(ink, amount, 0, 1, 2 * HALF, 0.6, 1.1, 0.8);
      } else if (name && amount) {
        // The pictogram forms from its middle, then the amount is written below it.
        ink.sweep = (x, y) => Math.hypot(x, y + 0.5) / 1.3;
        drawIcon(ink, name, 0, -0.5, 1.7);
        ink.sweep = undefined;
        ink.tone = 1;
        drawText(ink, amount, 0, 1.0, 2 * HALF, 0.6, 0.8, 0.9);
      } else if (name) {
        ink.sweep = (x, y) => Math.hypot(x, y + 0.1);
        drawIcon(ink, name, 0, -0.1, 2.5);
      } else if (amount) {
        ink.tone = 1;
        drawText(ink, amount, 0, -0.05, 2 * HALF, 0.95, 0, 1);
      }
    },
  };
}

function row(spec: RowSpec, labels: Labels) {
  const count = spec.items.length;
  const arrows = spec.arrows === true && count > 1;
  const slot = (2 * HALF + 0.2) / count;
  const size = Math.min(1.9, slot * (arrows ? 0.68 : 0.84));
  const hasAmounts = spec.items.some((item) => item.amount);
  const hasMarks = spec.items.some((item) => item.mark);
  const centreY = hasAmounts ? -0.44 : -0.15;
  const badgeAbove = hasMarks && count >= 3;
  const sideBadge = hasMarks && !badgeAbove;
  const iconSize = sideBadge ? size * 0.78 : size;
  const badgeSize = badgeAbove ? 0.44 : Math.min(0.67, size * 0.48);
  const badgeY = badgeAbove ? centreY - size / 2 - badgeSize / 2 - 0.05 : centreY - size * 0.36;
  const arrowLabelY = badgeAbove ? badgeY - badgeSize / 2 - 0.04 : centreY - size / 2 - 0.1;
  const amountY = centreY + size / 2 + 0.22;
  const xOf = (i: number) => -HALF - 0.1 + slot * (i + 0.5);
  spec.items.forEach((item, i) => {
    label(labels, item.label, xOf(i), hasAmounts ? amountY + 0.26 : centreY + size / 2 + 0.16, {
      width: slot - 0.05,
      look: lookOf(emphasisOf(item.emphasis, i, spec.highlight)),
    });
    if (arrows && i < count - 1)
      label(labels, spec.arrowLabels?.[i], xOf(i) + slot / 2, arrowLabelY, {
        edge: 'bottom',
        width: slot - 0.04,
      });
  });
  return {
    // Small pictograms need fine dots to stay readable.
    step: count > 2 ? 0.042 : count > 1 ? 0.052 : 0.07,
    draw(ink: Ink) {
      spec.items.forEach((item, i) => {
        const x = xOf(i);
        ink.tone = toneOf(emphasisOf(item.emphasis, i, spec.highlight));
        // One pictogram after the other, each from its middle.
        ink.sweep = (px, py) => i + (0.8 * Math.hypot(px - x, py - centreY)) / size;
        drawIcon(ink, item.icon, x - (sideBadge ? size * 0.11 : 0), centreY, iconSize);
        if (item.mark)
          drawMark(ink, item.mark, x + (sideBadge ? size * 0.35 : 0), badgeY, badgeSize, i + 0.5);
        if (item.amount) {
          ink.tone = toneOf(
            item.emphasis ??
              (spec.highlight === undefined ? 'accent' : emphasisOf(undefined, i, spec.highlight)),
          );
          // Compact amounts share the budget with several filled silhouettes.
          drawText(ink, item.amount, x, amountY, slot * 0.84, 0.32, i + 0.55, 0.18, 0.85);
        }
        ink.sweep = undefined;
        if (arrows && i < count - 1) {
          // A short arrow in the space before the next pictogram.
          const middle = x + slot / 2;
          const half = Math.min(0.2, (slot - size) / 2 - 0.05);
          if (half < 0.06) return;
          const head = half * 0.7;
          ink.tone = 0;
          ink.beat(i + 0.75, 0.2);
          ink.stroke([middle - half, centreY, middle + half, centreY], 0.055);
          ink.stroke(
            [
              middle + half - head,
              centreY - head,
              middle + half,
              centreY,
              middle + half - head,
              centreY + head,
            ],
            0.055,
          );
        }
      });
    },
  };
}

function timeline(spec: TimelineSpec, labels: Labels) {
  const last = spec.points.length - 1;
  const x = (i: number) => -1.25 + (2.5 * i) / last;
  const from = spec.highlight ?? spec.span?.[0];
  const to = spec.highlight ?? spec.span?.[1];
  const emphasis = (i: number): Emphasis =>
    from === undefined || to === undefined ? 'normal' : i >= from && i <= to ? 'accent' : 'faint';
  const width = Math.min(1.38, 4 / last);
  spec.points.forEach((point, i) => {
    // Stagger neighbours so six dates still have space on a phone.
    const above = i % 2 === 1;
    label(labels, point, x(i), above ? -0.28 : 0.28, {
      edge: above ? 'bottom' : 'top',
      width: Math.min(width, 2 * (1.6 - Math.abs(x(i)))),
      look: lookOf(emphasis(i)),
    });
  });
  return {
    step: 0.045,
    draw(ink: Ink) {
      for (let i = 0; i <= last; i++) {
        if (i < last) {
          ink.tone =
            from === undefined ? 0 : spec.span && i >= spec.span[0] && i < spec.span[1] ? 1 : 2;
          ink.beat(2 * i + 1).stroke([x(i) + 0.09, 0, x(i + 1) - 0.09, 0], 0.06);
        }
        ink.tone = toneOf(emphasis(i));
        ink.beat(2 * i, 0.6).stroke([x(i), 0], 0.18);
      }
    },
  };
}

function checklist(spec: ChecklistSpec, labels: Labels) {
  const y = (i: number) => (i - (spec.items.length - 1) / 2) * 0.72;
  spec.items.forEach((item, i) =>
    label(labels, item.label, -0.78, y(i), { align: 'left', edge: 'middle', width: 2.25 }),
  );
  return {
    step: 0.04,
    draw(ink: Ink) {
      spec.items.forEach((item, i) => drawMark(ink, item.mark, -1.18, y(i), 0.53, i));
    },
  };
}

function layers(spec: LayersSpec, labels: Labels) {
  const y = (i: number) => ((spec.layers.length - 1) / 2 - i) * 0.61;
  spec.layers.forEach((name, i) =>
    label(labels, name, -0.12, y(i), {
      align: 'left',
      edge: 'middle',
      width: 1.67,
      look: lookOf(emphasisOf(undefined, i, spec.highlight)),
    }),
  );
  return {
    step: 0.058,
    draw(ink: Ink) {
      spec.layers.forEach((_, i) => {
        const width = 1.23 - i * 0.16;
        ink.tone = toneOf(emphasisOf(undefined, i, spec.highlight));
        ink.beat(i).rect(-0.87 - width / 2, y(i) - 0.22, width, 0.44);
      });
    },
  };
}

function units(spec: UnitsSpec) {
  const columns = Math.ceil(spec.total / (spec.total > 5 ? 2 : 1));
  const rows = Math.ceil(spec.total / columns);
  const slot = Math.min(1.36, 3.1 / columns);
  return {
    step: 0.048,
    draw(ink: Ink) {
      for (let i = 0; i < spec.total; i++) {
        const row = Math.floor(i / columns);
        const inRow = Math.min(columns, spec.total - row * columns);
        const x = ((i % columns) - (inRow - 1) / 2) * slot;
        const y = (row - (rows - 1) / 2) * slot;
        ink.tone = i < spec.active ? 1 : 2;
        ink.sweep = (px, py) => i + Math.hypot(px - x, py - y) / slot;
        drawIcon(ink, spec.icon, x, y, slot * 0.85);
      }
    },
  };
}

// Charts

function bars(spec: BarsSpec, labels: Labels) {
  const count = spec.bars.length;
  const largest = Math.max(...spec.bars.map((bar) => bar.value));
  const slot = (2 * HALF) / count;
  const width = Math.min(0.7, slot * 0.62);
  const base = 1.05,
    tallest = 2.2;
  // Even an empty bar leaves a low stub, so that its place can be seen.
  const heights = spec.bars.map((bar) => Math.max(0.09, (bar.value / largest) * tallest));
  spec.bars.forEach((bar, i) => {
    const x = -HALF + slot * (i + 0.5);
    const look = lookOf(emphasisOf(bar.emphasis, i, spec.highlight));
    label(labels, bar.label, x, base + 0.16, { look });
    label(labels, bar.valueLabel, x, base - heights[i] - 0.12, { edge: 'bottom', look });
  });
  return {
    step: 0.08,
    draw(ink: Ink) {
      spec.bars.forEach((bar, i) => {
        ink.tone = toneOf(emphasisOf(bar.emphasis, i, spec.highlight));
        // The bars grow one after the other, each starting before the last has finished.
        ink.beat(i * 0.45, 1);
        ink.rect(-HALF + slot * (i + 0.5) - width / 2, base - heights[i], width, heights[i]);
      });
    },
  };
}

function line(spec: LineSpec, labels: Labels) {
  const { values } = spec;
  const count = values.length;
  const lowest = Math.min(...values),
    highest = Math.max(...values);
  const span = highest - lowest;
  const top = -0.95,
    base = 0.95;
  const xOf = (i: number) => -HALF + 0.08 + ((2 * HALF - 0.16) * i) / (count - 1);
  // A flat line sits in the middle.
  const yOf = (value: number) =>
    span > 0 ? base - ((value - lowest) / span) * (base - top) : (top + base) / 2;
  const points: number[] = [];
  values.forEach((value, i) => points.push(xOf(i), yOf(value)));

  const texts = spec.labels ?? [];
  if (texts.length === count && count <= 6) {
    texts.forEach((text, i) =>
      label(labels, text, xOf(i), base + 0.3, {
        align: i === 0 ? 'left' : i === count - 1 ? 'right' : 'center',
      }),
    );
  } else if (texts.length) {
    label(labels, texts[0], -HALF, base + 0.3, { align: 'left' });
    if (texts.length > 1)
      label(labels, texts[texts.length - 1], HALF, base + 0.3, { align: 'right' });
  }
  const endY = yOf(values[count - 1]);
  // The text at the end goes where the line leaves room: above it if the line
  // comes up from below, and below it if the line comes down from above.
  const falling = values[count - 1] < values[count - 2];
  label(labels, spec.endLabel, HALF, falling ? endY + 0.28 : endY - 0.28, {
    align: 'right',
    edge: falling ? 'top' : 'bottom',
    look: 'strong',
  });
  return {
    step: 0.075,
    draw(ink: Ink) {
      // Drawn from left to right, ending in a dot that marks the latest value.
      ink.sweep = (x) => x;
      ink.stroke(points, 0.11);
      ink.tone = 1;
      const endX = points[count * 2 - 2],
        endY = points[count * 2 - 1];
      ink.part(ink.form({ kind: 'line', points: [endX, endY], thickness: 0.32 }));
      ink.dot(endX, endY, Math.PI * 0.16 * 0.16, 1, 0.21);
    },
  };
}

function donut(spec: DonutSpec, labels: Labels) {
  const total = spec.parts.reduce((sum, part) => sum + part.value, 0);
  const centreY = -0.08,
    inner = 0.72,
    outer = 1.22;
  let from = 0;
  const angles = spec.parts.map((part) => {
    const to = from + (part.value / total) * TAU;
    const pair = [from, to] as const;
    from = to;
    return pair;
  });
  spec.parts.forEach((part, i) => {
    const middle = (angles[i][0] + angles[i][1]) / 2;
    const side = Math.sin(middle),
      up = Math.cos(middle);
    label(labels, part.label, 1.42 * side, centreY - 1.42 * up, {
      align: side > 0.35 ? 'left' : side < -0.35 ? 'right' : 'center',
      edge: up > 0.6 ? 'bottom' : up < -0.6 ? 'top' : 'middle',
      look: lookOf(emphasisOf(part.emphasis, i, spec.highlight)),
    });
  });
  label(labels, spec.centre, 0, centreY, { edge: 'middle', look: 'large' });
  return {
    step: 0.08,
    draw(ink: Ink) {
      spec.parts.forEach((part, i) => {
        ink.tone = toneOf(emphasisOf(part.emphasis, i, spec.highlight));
        // One sweep round the ring, starting at the top.
        ink.beat(angles[i][0], angles[i][1] - angles[i][0]);
        ink.ringPart(
          0,
          centreY,
          inner,
          outer,
          angles[i][0],
          angles[i][1],
          spec.parts.length > 1 ? 0.045 : 0,
        );
      });
    },
  };
}

/** Shares `total` whole columns among the values: at least one each, the rest by size. */
function shareColumns(values: readonly number[], total: number): number[] {
  const sum = values.reduce((a, b) => a + b, 0);
  const spare = total - values.length;
  const exact = values.map((value) => (value / sum) * spare);
  const columns = exact.map((value) => 1 + Math.floor(value));
  let left = total - columns.reduce((a, b) => a + b, 0);
  // Hand the remaining columns to the parts that were rounded down the most.
  const byRemainder = exact
    .map((value, i) => [value - Math.floor(value), i] as const)
    .sort((a, b) => b[0] - a[0] || a[1] - b[1]);
  for (let n = 0; left > 0; n++, left--) columns[byRemainder[n % values.length][1]]++;
  return columns;
}

function split(spec: SplitSpec, labels: Labels) {
  const count = spec.parts.length;
  const half = 0.36;
  // The texts are placed by the true shares, so they do not depend on the dot spacing chosen later.
  const total = spec.parts.reduce((sum, part) => sum + part.value, 0);
  let from = -HALF;
  spec.parts.forEach((part, i) => {
    const to = from + (part.value / total) * 2 * HALF;
    const middle = (from + to) / 2;
    const above = i % 2 === 0;
    label(
      labels,
      part.label,
      middle < -1 ? Math.max(-HALF, from) : middle > 1 ? Math.min(HALF, to) : middle,
      above ? -half - 0.16 : half + 0.16,
      {
        align: middle < -1 ? 'left' : middle > 1 ? 'right' : 'center',
        edge: above ? 'bottom' : 'top',
        look: lookOf(emphasisOf(part.emphasis, i, spec.highlight)),
      },
    );
    from = to;
  });
  return {
    step: 0.07,
    draw(ink: Ink) {
      // One even grid for the whole bar. Each part takes whole columns, and one
      // column stays empty between two parts. Because the grid does not depend on
      // what is pointed out, nothing moves when only the emphasis changes.
      const columns = Math.max(2 * count - 1, Math.round((2 * HALF) / ink.step));
      const rows = Math.max(1, Math.round((2 * half) / ink.step));
      const dx = (2 * HALF) / columns,
        dy = (2 * half) / rows;
      const taken = shareColumns(
        spec.parts.map((part) => part.value),
        columns - (count - 1),
      );
      let column = 0;
      spec.parts.forEach((part, i) => {
        ink.tone = toneOf(emphasisOf(part.emphasis, i, spec.highlight));
        const left = -HALF + column * dx,
          right = left + taken[i] * dx;
        ink.part(
          ink.form({ kind: 'area', polygons: [boxOutline(left, -half, right - left, 2 * half)] }),
        );
        for (let n = 0; n < taken[i]; n++, column++)
          for (let r = 0; r < rows; r++)
            ink.dot(-HALF + (column + 0.5) * dx, -half + (r + 0.5) * dy, dx * dy, column / columns);
        column++; // the empty column
      });
    },
  };
}

function meter(spec: MeterSpec, labels: Labels) {
  const share = spec.value / spec.max;
  const centreY = -0.08;
  label(labels, spec.centre, 0, centreY, { edge: 'middle', look: 'large' });
  return {
    step: 0.08,
    draw(ink: Ink) {
      // A full ring on a fixed grid: up to the value it is pointed out, the rest is
      // held back. A new value only changes which part is which.
      const inner = 0.98,
        outer = 1.3;
      const rows = Math.max(1, Math.round((outer - inner) / ink.step));
      const thickness = (outer - inner) / rows;
      // As exact shapes: the part up to the value, and under its round ends the part held
      // back, which reaches a little below it on both sides.
      const reached = Math.min(1, Math.max(0, share)) * TAU;
      const under = 0.07 / inner;
      const partOf = (tone: Tone, from: number, to: number) => {
        ink.tone = tone;
        return ink.form({
          kind: 'area',
          polygons: ringOutlines(0, centreY, inner, outer, from, Math.min(to, from + TAU)),
        });
      };
      const heldBack =
          reached >= TAU ? -1 : partOf(2, reached > 2 * under ? reached - under : 0, TAU + under),
        pointedOut = reached > 0 ? partOf(1, 0, reached) : -1;
      for (let r = 0; r < rows; r++) {
        const radius = inner + (r + 0.5) * thickness;
        const n = Math.max(8, Math.round((TAU * radius) / ink.step));
        for (let i = 0; i < n; i++) {
          const along = (i + 0.5) / n;
          ink.tone = along <= share ? 1 : 2;
          ink.part(along <= share ? pointedOut : heldBack);
          ink.dot(
            radius * Math.sin(along * TAU),
            centreY - radius * Math.cos(along * TAU),
            ((TAU * radius) / n) * thickness,
            along,
          );
        }
      }
    },
  };
}

/** Marks in a description: signs a screen reader reads in the listener's own language. */
const MARK_WORDS: Record<FigureMark, string> = { yes: '✓', no: '✗', partly: '½', question: '?' };

/** The texts of a cue in reading order, as a description for people who cannot see the figure. */
function describe(spec: OrbFigureSpec): string {
  const texts: (string | undefined)[] = [spec.caption];
  switch (spec.kind) {
    case 'icon':
      // With no words at all, the pictogram's name says at least what it is.
      if (spec.mark)
        texts.push(spec.caption ? undefined : spec.name, MARK_WORDS[spec.mark], spec.amount);
      else texts.push(spec.amount ?? (spec.caption ? undefined : spec.name));
      break;
    case 'amount':
      texts.push(spec.text);
      break;
    case 'row':
      spec.items.forEach((item, i) =>
        texts.push(
          // The pointed-out item is marked, as it is in the picture.
          (emphasisOf(item.emphasis, i, spec.highlight) === 'accent' ? '→ ' : '') +
            (item.label ?? item.icon),
          item.amount,
          item.mark && MARK_WORDS[item.mark],
          spec.arrowLabels?.[i],
        ),
      );
      break;
    case 'timeline':
      texts.push(...spec.points);
      if (spec.highlight !== undefined) texts.push('→ ' + spec.points[spec.highlight]);
      else if (spec.span) texts.push('→ ' + spec.span.map((i) => spec.points[i]).join(' – '));
      break;
    case 'checklist':
      texts.push(...spec.items.map((item) => item.label + ' ' + MARK_WORDS[item.mark]));
      break;
    case 'layers':
      texts.push(...spec.layers);
      if (spec.highlight !== undefined) texts.push('→ ' + spec.layers[spec.highlight]);
      break;
    case 'units':
      texts.push(spec.caption ? undefined : spec.icon, spec.active + ' / ' + spec.total);
      break;
    case 'bars':
      texts.push(...spec.bars.map((bar) => [bar.label, bar.valueLabel].filter(Boolean).join(' ')));
      break;
    case 'line':
      texts.push(...(spec.labels ?? []), spec.endLabel);
      break;
    case 'donut':
      texts.push(spec.centre, ...spec.parts.map((part) => part.label));
      break;
    case 'split':
      texts.push(...spec.parts.map((part) => part.label));
      break;
    case 'meter':
      texts.push(spec.centre ?? `${spec.value} / ${spec.max}`);
      break;
  }
  return texts
    .filter((text): text is string => !!text)
    .map((text) => text.replace(/\s+/g, ' '))
    .join(', ');
}

function figurePlan(spec: OrbFigureSpec, labels: Labels) {
  switch (spec.kind) {
    case 'icon':
    case 'amount':
      return pictogram(spec);
    case 'row':
      return row(spec, labels);
    case 'bars':
      return bars(spec, labels);
    case 'line':
      return line(spec, labels);
    case 'donut':
      return donut(spec, labels);
    case 'split':
      return split(spec, labels);
    case 'meter':
      return meter(spec, labels);
    case 'timeline':
      return timeline(spec, labels);
    case 'checklist':
      return checklist(spec, labels);
    case 'layers':
      return layers(spec, labels);
    case 'units':
      return units(spec);
  }
}

/**
 * Lays out a cue as a figure. `budget` is the number of dots it may use; the
 * drawing gets coarser until it fits.
 */
export function buildFigure(spec: OrbFigureSpec, budget = FIGURE_BUDGET): OrbFigure {
  const labels: Labels = [];
  const plan = figurePlan(spec, labels);
  const { dots, forms } = drawDots(plan.draw, Math.max(1, Math.floor(budget)), plan.step);
  return {
    kind: spec.kind,
    dots,
    forms,
    labels,
    caption: keepTogether(spec.caption ?? ''),
    alt: spec.alt ?? describe(spec),
  };
}
