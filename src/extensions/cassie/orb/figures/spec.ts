/**
 * The cue format: how the answer pipeline tells the orb what to show.
 *
 * A cue is plain JSON, so any backend can write it. It only says what to draw;
 * every amount and every text in it comes from the pipeline, already worked
 * out and in the customer's language. The orb does no insurance maths.
 *
 *   { "kind": "amount", "text": "CHF 300", "icon": "health" }
 *   { "kind": "split", "parts": [{ "value": 300, "label": "Franchise" }, ...], "highlight": 0 }
 *
 * `readFigureSpec` checks a cue that arrives from outside and returns a clean
 * copy, or `null` if it cannot be shown. Sizes are limited, so a faulty or
 * oversized cue can never make the screen slow or unreadable.
 */

import { canWrite } from './glyphs.ts';
import { ICON_SHAPES } from './icons.data.ts';

export type IconName = keyof typeof ICON_SHAPES;
/** All pictogram names, for pickers and checks. */
export const ICON_NAMES = Object.keys(ICON_SHAPES) as IconName[];

/** How a part is shown: pointed out in near-black, plain grey, or held back in a pale grey. */
export type Emphasis = 'accent' | 'normal' | 'faint';

interface Common {
  /** One short line under the figure. */
  caption?: string;
  /** The figure in words, for people who cannot see it. Made from the texts if left out. */
  alt?: string;
}

export interface FigurePart {
  /** Size of the part. Only the proportions matter. */
  value: number;
  label?: string;
  emphasis?: Emphasis;
}

export interface FigureBar extends FigurePart {
  /** Text above the bar, usually the amount. */
  valueLabel?: string;
}

export type FigureMark = 'yes' | 'no' | 'partly' | 'question';

export interface FigureItem {
  mark?: FigureMark;
  amount?: string;
  icon: IconName;
  label?: string;
  emphasis?: Emphasis;
}

/** A pictogram, optionally with an amount written below it. */
export interface IconSpec extends Common {
  kind: 'icon';
  name: IconName;
  mark?: FigureMark;
  amount?: string;
}
/** A number or short word written by the orb ("CHF 300"), optionally under a pictogram. */
export interface AmountSpec extends Common {
  kind: 'amount';
  text: string;
  icon?: IconName;
}
/** Up to four pictograms side by side, for choices ("which model?") or, with arrows, for a sequence. */
export interface RowSpec extends Common {
  kind: 'row';
  items: FigureItem[];
  arrows?: boolean;
  /** Text above each arrow; an empty string leaves that arrow unlabelled. */
  arrowLabels?: string[];
  /** Index of the one item to point out; the others are held back. */
  highlight?: number;
}
/** Bars that grow from a common base line, to compare amounts. */
export interface BarsSpec extends Common {
  kind: 'bars';
  bars: FigureBar[];
  highlight?: number;
}
/** A line over time, for a development such as premiums over the years. */
export interface LineSpec extends Common {
  kind: 'line';
  values: number[];
  /** Texts under the line: one per value, or just the first and the last. */
  labels?: string[];
  /** Text at the end of the line. */
  endLabel?: string;
}
/** A ring cut into parts, for shares of a whole. */
export interface DonutSpec extends Common {
  kind: 'donut';
  parts: FigurePart[];
  centre?: string;
  highlight?: number;
}
/** One bar cut into parts, for "who pays what" of a bill. */
export interface SplitSpec extends Common {
  kind: 'split';
  parts: FigurePart[];
  highlight?: number;
}
/** A ring that fills up, for progress towards a limit ("CHF 180 of 300"). */
export interface MeterSpec extends Common {
  kind: 'meter';
  value: number;
  max: number;
  centre?: string;
}
export interface TimelineSpec extends Common {
  kind: 'timeline';
  points: string[];
  highlight?: number;
  /** Inclusive range. Use either span or highlight. */
  span?: [number, number];
}
export interface ChecklistSpec extends Common {
  kind: 'checklist';
  items: { mark: FigureMark; label: string }[];
}
export interface LayersSpec extends Common {
  kind: 'layers';
  /** Labels in bottom-to-top order. */
  layers: string[];
  highlight?: number;
}
export interface UnitsSpec extends Common {
  kind: 'units';
  icon: IconName;
  total: number;
  active: number;
}
export type OrbFigureSpec =
  | TimelineSpec
  | ChecklistSpec
  | LayersSpec
  | UnitsSpec
  | IconSpec
  | AmountSpec
  | RowSpec
  | BarsSpec
  | LineSpec
  | DonutSpec
  | SplitSpec
  | MeterSpec;

export type FigureKind = OrbFigureSpec['kind'];

/** Limits that keep every figure readable at phone size. */
export const LIMITS = {
  /** Characters in one line of a label, and the lines a label may have. */
  label: 28,
  labelLines: 2,
  caption: 90,
  alt: 400,
  amount: 12,
  items: 4,
  /** Written signs per row amount, for one, two, three or four columns. */
  rowAmount: [12, 8, 5, 4],
  arrowLabel: 10,
  timelinePoints: 6,
  pointLabel: 12,
  layers: 4,
  units: 10,
  bars: 8,
  parts: 6,
  splitParts: 4,
  linePoints: 48,
} as const;

type Json = Record<string, unknown>;

const isObject = (value: unknown): value is Json =>
  typeof value === 'object' && value !== null && !Array.isArray(value);

/** A text of limited length without control characters, or undefined. Line breaks stay. */
function text(value: unknown, limit: number): string | undefined {
  if (typeof value !== 'string' && typeof value !== 'number') return undefined;
  // Far more than the limit is never looked at, however long the text that was sent.
  const clean = String(value)
    .slice(0, 8 * limit + 64)
    // eslint-disable-next-line no-control-regex
    .replace(
      /[\u0000-\u0009\u000b-\u001f\u007f-\u009f\u200b-\u200f\u2028-\u202e\u2066-\u2069]/g,
      '',
    )
    .trim();
  if (!clean) return undefined;
  // Cut by whole characters, so that a letter with an accent or an emoji is never cut in half.
  const chars = Array.from(clean);
  // A text that had to be cut says so, so that a cut number is not taken for the whole one.
  return chars.length > limit
    ? chars
        .slice(0, limit - 1)
        .join('')
        .trim() + '…'
    : clean;
}

/**
 * A text on a figure: one or two lines, each of limited length, or undefined. The limit
 * is per line, because it is the width of a line that has to fit.
 */
function label(value: unknown): string | undefined {
  if (typeof value !== 'string' && typeof value !== 'number') return undefined;
  const lines = String(value)
    .slice(0, 8 * LIMITS.labelLines * LIMITS.label + 64)
    .split('\n')
    .map((line) => text(line, LIMITS.label))
    .filter((line): line is string => line !== undefined)
    .slice(0, LIMITS.labelLines);
  return lines.length ? lines.join('\n') : undefined;
}

/** A text that must stay on one line (a checklist entry, a layer, a point in time), or undefined. */
function line(value: unknown, limit: number): string | undefined {
  return text(typeof value === 'string' ? value.replace(/\s*\n\s*/g, ' ') : value, limit);
}

/**
 * A number or short text for the orb to write, or undefined. An amount is shown as it is
 * or not at all: one that is too long, or has a sign the orb's alphabet lacks, is refused,
 * because a part of an amount is a different amount.
 */
function written(value: unknown): string | undefined {
  if (typeof value === 'number' ? !Number.isFinite(value) : typeof value !== 'string')
    return undefined;
  const raw = String(value);
  // Far too long to be an amount: refused as a whole, never cut to a shorter amount.
  if (raw.length > 8 * LIMITS.amount + 64) return undefined;
  const whole = raw.trim();
  const clean = text(whole, LIMITS.amount);
  return clean && clean === whole && canWrite(clean) ? clean : undefined;
}

/**
 * Where the pointed-out entry of a list is once faulty entries have been left out.
 * `kept` holds, for every entry that stayed, its place in the list as it was sent.
 */
function pointed(value: unknown, kept: readonly number[]): number | undefined {
  const at = typeof value === 'number' && Number.isInteger(value) ? kept.indexOf(value) : -1;
  return at < 0 ? undefined : at;
}

/** A finite number that is not negative, or undefined. */
function amount(value: unknown): number | undefined {
  return typeof value === 'number' && Number.isFinite(value) && value >= 0 && value < 1e12
    ? value
    : undefined;
}

function emphasis(value: unknown): Emphasis | undefined {
  return value === 'accent' || value === 'normal' || value === 'faint' ? value : undefined;
}

function mark(value: unknown): FigureMark | undefined {
  return value === 'yes' || value === 'no' || value === 'partly' || value === 'question'
    ? value
    : undefined;
}

function icon(value: unknown): IconName | undefined {
  return typeof value === 'string' && Object.hasOwn(ICON_SHAPES, value)
    ? (value as IconName)
    : undefined;
}

function list(value: unknown, limit: number): unknown[] {
  return Array.isArray(value) ? value.slice(0, limit) : [];
}

/** Leaves out the entries that are undefined, so the clean copy holds only what was given. */
function tidy<const T extends object>(value: T): T {
  for (const key of Object.keys(value) as (keyof T)[])
    if (value[key] === undefined) delete value[key];
  return value;
}

/** The parts with a size above nothing, and where each was in the list as sent. */
function parts(value: unknown, limit: number): { shown: FigurePart[]; kept: number[] } {
  const result: FigurePart[] = [];
  const kept: number[] = [];
  for (const [at, entry] of list(value, limit).entries()) {
    if (!isObject(entry)) continue;
    const size = amount(entry['value']);
    if (size === undefined || !(size > 0)) continue;
    kept.push(at);
    result.push(
      tidy({
        value: size,
        label: label(entry['label']),
        emphasis: emphasis(entry['emphasis']),
      }),
    );
  }
  return { shown: result, kept };
}

/**
 * Checks a cue and returns a clean copy. Accepts the cue as an object or as
 * JSON text (an HTML attribute). Returns `null` for anything that cannot be
 * shown; unknown fields are ignored.
 */
export function readFigureSpec(input: unknown): OrbFigureSpec | null {
  let cue = input;
  if (typeof cue === 'string') {
    const trimmed = cue.trim();
    if (!trimmed || trimmed.length > 20000) return null;
    try {
      cue = JSON.parse(trimmed);
    } catch {
      return null;
    }
  }
  if (!isObject(cue)) return null;
  const common: Common = tidy({
    caption: text(cue['caption'], LIMITS.caption),
    alt: text(cue['alt'], LIMITS.alt),
  });

  switch (cue['kind']) {
    case 'icon': {
      const name = icon(cue['name']);
      if (!name) return null;
      const sum = cue['amount'];
      const shown = written(sum);
      // An amount that cannot be written is no reason to show the pictogram without it.
      if (sum !== undefined && sum !== null && sum !== '' && !shown) return null;
      return tidy({ kind: 'icon', name, mark: mark(cue['mark']), amount: shown, ...common });
    }
    case 'amount': {
      const shown = written(cue['text']);
      if (!shown) return null;
      return tidy({ kind: 'amount', text: shown, icon: icon(cue['icon']), ...common });
    }
    case 'row': {
      const items: FigureItem[] = [];
      const kept: number[] = [];
      for (const [at, entry] of list(cue['items'], LIMITS.items).entries()) {
        if (!isObject(entry)) continue;
        const name = icon(entry['icon']);
        if (!name) continue;
        const raw = entry['amount'];
        const sum = written(raw);
        if (raw != null && raw !== '' && !sum) return null;
        kept.push(at);
        items.push(
          tidy({
            icon: name,
            amount: sum,
            mark: mark(entry['mark']),
            label: label(entry['label']),
            emphasis: emphasis(entry['emphasis']),
          }),
        );
      }
      if (!items.length) return null;
      const amountLimit = LIMITS.rowAmount[items.length - 1];
      if (items.some((item) => item.amount && Array.from(item.amount).length > amountLimit))
        return null;
      const arrows = cue['arrows'] === true;
      const rawLabels = list(cue['arrowLabels'], LIMITS.items - 1);
      // An arrow across a removed item must not inherit a different transaction's label.
      const arrowLabels = kept
        .slice(0, -1)
        .filter((at) => at < rawLabels.length)
        .map((at, i) =>
          kept[i + 1] === at + 1 ? (text(rawLabels[at], LIMITS.arrowLabel) ?? '') : '',
        );
      return tidy({
        kind: 'row',
        items,
        arrows: arrows || undefined,
        arrowLabels: arrows && arrowLabels.some(Boolean) ? arrowLabels : undefined,
        highlight: pointed(cue['highlight'], kept),
        ...common,
      });
    }
    case 'timeline':
    case 'layers': {
      const timeline = cue['kind'] === 'timeline';
      const entries: string[] = [];
      const kept: number[] = [];
      const raw = list(
        timeline ? cue['points'] : cue['layers'],
        timeline ? LIMITS.timelinePoints : LIMITS.layers,
      );
      for (const [at, entry] of raw.entries()) {
        const label = line(entry, timeline ? LIMITS.pointLabel : LIMITS.label);
        if (label) {
          entries.push(label);
          kept.push(at);
        }
      }
      if (entries.length < (timeline ? 2 : 1)) return null;
      const highlight = pointed(cue['highlight'], kept);
      if (!timeline) return tidy({ kind: 'layers', layers: entries, highlight, ...common });
      const rawSpan = cue['span'];
      let span: [number, number] | undefined;
      if (highlight === undefined && Array.isArray(rawSpan) && rawSpan.length === 2) {
        const from = pointed(rawSpan[0], kept);
        const to = pointed(rawSpan[1], kept);
        if (from !== undefined && to !== undefined && from <= to) span = [from, to];
      }
      return tidy({ kind: 'timeline', points: entries, highlight, span, ...common });
    }
    case 'checklist': {
      const items: ChecklistSpec['items'] = [];
      for (const entry of list(cue['items'], LIMITS.items)) {
        if (!isObject(entry)) continue;
        const status = mark(entry['mark']);
        const label = line(entry['label'], LIMITS.label);
        if (status && label) items.push({ mark: status, label });
      }
      return items.length ? { kind: 'checklist', items, ...common } : null;
    }
    case 'units': {
      const name = icon(cue['icon']);
      const total = amount(cue['total']);
      const active = amount(cue['active']);
      if (
        !name ||
        !total ||
        !Number.isInteger(total) ||
        total > LIMITS.units ||
        active === undefined ||
        !Number.isInteger(active) ||
        active > total
      )
        return null;
      return { kind: 'units', icon: name, total, active, ...common };
    }
    case 'bars': {
      const bars: FigureBar[] = [];
      const kept: number[] = [];
      for (const [at, entry] of list(cue['bars'], LIMITS.bars).entries()) {
        if (!isObject(entry)) continue;
        const size = amount(entry['value']);
        if (size === undefined) continue;
        kept.push(at);
        bars.push(
          tidy({
            value: size,
            label: label(entry['label']),
            valueLabel: label(entry['valueLabel']),
            emphasis: emphasis(entry['emphasis']),
          }),
        );
      }
      if (!bars.length || !bars.some((bar) => bar.value > 0)) return null;
      return tidy({
        kind: 'bars',
        bars,
        highlight: pointed(cue['highlight'], kept),
        ...common,
      });
    }
    case 'line': {
      const values = list(cue['values'], LIMITS.linePoints).filter(
        (value): value is number =>
          typeof value === 'number' && Number.isFinite(value) && Math.abs(value) < 1e12,
      );
      if (values.length < 2) return null;
      const labels = list(cue['labels'], values.length)
        .map((entry) => label(entry) ?? '')
        .slice(0, values.length);
      return tidy({
        kind: 'line',
        values,
        labels: labels.some(Boolean) ? labels : undefined,
        endLabel: label(cue['endLabel']),
        ...common,
      });
    }
    case 'donut':
    case 'split': {
      const kind = cue['kind'];
      const { shown, kept } = parts(
        cue['parts'],
        kind === 'donut' ? LIMITS.parts : LIMITS.splitParts,
      );
      if (!shown.length) return null;
      const highlight = pointed(cue['highlight'], kept);
      return kind === 'donut'
        ? tidy({
            kind,
            parts: shown,
            centre: label(cue['centre']),
            highlight,
            ...common,
          })
        : tidy({ kind, parts: shown, highlight, ...common });
    }
    case 'meter': {
      const max = amount(cue['max']);
      const value = amount(cue['value']);
      if (value === undefined || !max) return null;
      return tidy({
        kind: 'meter',
        value: Math.min(value, max),
        max,
        centre: label(cue['centre']),
        ...common,
      });
    }
    default:
      return null;
  }
}
