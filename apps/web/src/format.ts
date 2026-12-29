// Swiss transit time, duration, distance, platform, mode, and operator line-color formatting.
import { Mode, QuayNoun, type Line, type Quay } from './gen/kante/v1/engine_pb.js';
import { LINE_COLOR_DATA } from './line-color-data.ts';

export const SWISS_TIMEZONE = 'Europe/Zurich';

const TIME_FMT = new Intl.DateTimeFormat('en-GB', {
  timeZone: SWISS_TIMEZONE,
  hour: '2-digit',
  minute: '2-digit',
  hour12: false,
});

const DATE_PARTS_FMT = new Intl.DateTimeFormat('en-GB', {
  timeZone: SWISS_TIMEZONE,
  year: 'numeric',
  month: '2-digit',
  day: '2-digit',
  hour: '2-digit',
  minute: '2-digit',
  hour12: false,
});

const SHORT_DATE_FMT = new Intl.DateTimeFormat('en-GB', {
  timeZone: SWISS_TIMEZONE,
  weekday: 'short',
  day: 'numeric',
  month: 'short',
});

export interface LineColor {
  bg: string;
  fg: string;
  border?: string;
}

export interface SwissParts {
  year: number;
  month: number;
  day: number;
  hour: number;
  minute: number;
}

export function swissParts(epochSec: number): SwissParts {
  const parts = DATE_PARTS_FMT.formatToParts(new Date(epochSec * 1000));
  const get = (type: Intl.DateTimeFormatPartTypes) => Number(parts.find((p) => p.type === type)?.value ?? 0);
  const hour = get('hour');
  return {
    year: get('year'),
    month: get('month'),
    day: get('day'),
    hour: hour === 24 ? 0 : hour,
    minute: get('minute'),
  };
}

export function formatTime(epochSec: number | undefined | null): string {
  if (epochSec == null || !Number.isFinite(epochSec)) return '--:--';
  const formatted = TIME_FMT.format(new Date(epochSec * 1000));
  return formatted.startsWith('24:') ? `00:${formatted.slice(3)}` : formatted;
}

export function formatShortDate(epochSec: number): string {
  return SHORT_DATE_FMT.format(new Date(epochSec * 1000));
}

export function isSameSwissDay(aSec: number, bSec: number): boolean {
  const a = swissParts(aSec);
  const b = swissParts(bSec);
  return a.year === b.year && a.month === b.month && a.day === b.day;
}

export function formatInputDateTime(epochSec: number): string {
  const p = swissParts(epochSec);
  const pad = (n: number) => String(n).padStart(2, '0');
  return `${p.year}-${pad(p.month)}-${pad(p.day)}T${pad(p.hour)}:${pad(p.minute)}`;
}

/** Parse a `YYYY-MM-DDTHH:MM` wall-clock time in Europe/Zurich into Unix epoch seconds. */
export function parseSwissDateTime(value: string): number | null {
  const m = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})$/.exec(value.trim());
  if (!m) return null;
  const year = Number(m[1]);
  const month = Number(m[2]);
  const day = Number(m[3]);
  const hour = Number(m[4]);
  const minute = Number(m[5]);

  // Start with a UTC guess and iteratively adjust by the Europe/Zurich offset (handles CET/CEST).
  let guessMs = Date.UTC(year, month - 1, day, hour, minute, 0);
  for (let i = 0; i < 3; i++) {
    const shown = swissParts(Math.floor(guessMs / 1000));
    const shownAsUtc = Date.UTC(shown.year, shown.month - 1, shown.day, shown.hour, shown.minute, 0);
    const targetAsUtc = Date.UTC(year, month - 1, day, hour, minute, 0);
    const diff = targetAsUtc - shownAsUtc;
    if (diff === 0) break;
    guessMs += diff;
  }
  return Math.floor(guessMs / 1000);
}

export function formatDuration(seconds: number): string {
  const clamped = Math.max(0, Math.round(seconds));
  if (clamped < 60) return `${clamped} s`;
  const totalMin = Math.round(clamped / 60);
  if (totalMin < 60) return `${totalMin} min`;
  const hours = Math.floor(totalMin / 60);
  const mins = totalMin % 60;
  return mins === 0 ? `${hours} h` : `${hours} h ${mins} min`;
}

export function formatDistance(meters: number): string {
  const clamped = Math.max(0, Math.round(meters));
  if (clamped < 1000) return `${clamped} m`;
  const km = clamped / 1000;
  return `${km >= 10 ? km.toFixed(0) : km.toFixed(1)} km`;
}

export function delayMinutes(liveSec: number | undefined, aimedSec: number | undefined): number {
  if (liveSec == null || aimedSec == null) return 0;
  return Math.round((liveSec - aimedSec) / 60);
}

export function formatDelay(liveSec: number | undefined, aimedSec: number | undefined): string {
  const min = delayMinutes(liveSec, aimedSec);
  if (min === 0) return '';
  return min > 0 ? `+${min}'` : `${min}'`;
}

export function formatCountdown(depSec: number, nowSec: number): string {
  const diffMin = Math.floor((depSec - nowSec) / 60);
  if (diffMin <= 0) return 'now';
  if (diffMin < 60) return `${diffMin}'`;
  return formatTime(depSec);
}

export function formatPlatform(quay: Quay | undefined, plannedLabel?: string): { text: string; changed: boolean } {
  if (!quay || !quay.label) return { text: '', changed: false };
  const sectors = quay.sectors ? ` ${quay.sectors}` : '';
  const base = `${quay.label}${sectors}`.trim();
  const changed = Boolean(plannedLabel && plannedLabel !== quay.label);
  return { text: base, changed };
}

const QUAY_PREFIX: Partial<Record<QuayNoun, string>> = {
  [QuayNoun.TRACK]: 'Pl.',
  [QuayNoun.PIER]: 'Pier',
  [QuayNoun.BAY]: 'Bay',
  [QuayNoun.EDGE]: 'Edge',
};

export function platformPrefix(noun: QuayNoun): string {
  return QUAY_PREFIX[noun] ?? 'Pl.';
}

const MODE_LABELS: Partial<Record<Mode, string>> = {
  [Mode.RAIL]: 'Train',
  [Mode.TRAM]: 'Tram',
  [Mode.BUS]: 'Bus',
  [Mode.ON_DEMAND]: 'Bus',
  [Mode.METRO]: 'Metro',
  [Mode.BOAT]: 'Boat',
  [Mode.FUNICULAR]: 'Funicular',
  [Mode.CABLEWAY]: 'Cable car',
  [Mode.LIFT]: 'Cable car',
  [Mode.RACK]: 'Rack railway',
};

export function modeLabelKey(mode: Mode): string {
  return MODE_LABELS[mode] ?? 'Train';
}

const MODE_COLORS: Partial<Record<Mode, string>> = {
  [Mode.RAIL]: '#EB0000',
  [Mode.RACK]: '#EB0000',
  [Mode.TRAM]: '#0068B3',
  [Mode.BUS]: '#008752',
  [Mode.ON_DEMAND]: '#008752',
  [Mode.METRO]: '#7E287F',
  [Mode.BOAT]: '#0077BE',
  [Mode.FUNICULAR]: '#D96B00',
  [Mode.CABLEWAY]: '#D96B00',
  [Mode.LIFT]: '#D96B00',
};

export function modeFallbackColor(mode: Mode): LineColor {
  return { bg: MODE_COLORS[mode] ?? '#334155', fg: '#FFFFFF' };
}

export function contrastText(hex: string): string {
  const clean = hex.replace(/^#/, '');
  if (!/^[0-9a-fA-F]{6}$/.test(clean)) return '#FFFFFF';
  const r = parseInt(clean.slice(0, 2), 16) / 255;
  const g = parseInt(clean.slice(2, 4), 16) / 255;
  const b = parseInt(clean.slice(4, 6), 16) / 255;
  const toLinear = (c: number) => (c <= 0.03928 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4);
  const lum = 0.2126 * toLinear(r) + 0.7152 * toLinear(g) + 0.0722 * toLinear(b);
  return lum > 0.45 ? '#111827' : '#FFFFFF';
}

function parseColorSpec(spec: string): LineColor {
  const parts = spec.trim().split(/\s+/);
  const bg = `#${parts[0].replace(/^#/, '').toUpperCase()}`;
  const fg = parts[1] ? `#${parts[1].replace(/^#/, '').toUpperCase()}` : contrastText(bg);
  const border = bg === '#FFFFFF' ? '#CBD5E1' : undefined;
  return { bg, fg, border };
}

function normalizePlace(value: string): string {
  return value
    .normalize('NFD')
    .replace(/\p{M}/gu, '')
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, ' ')
    .trim();
}

export function resolveLineColor(
  line: Pick<Line, 'name' | 'category' | 'mode' | 'operator'> | undefined,
  headsign?: string,
): LineColor {
  if (!line) return modeFallbackColor(Mode.UNSPECIFIED);

  const operatorKey = (line.operator || '').trim().toLowerCase();
  const operatorMap = operatorKey ? LINE_COLOR_DATA[operatorKey] : undefined;
  if (operatorMap) {
    const candidates = [line.name, line.category, `${line.category}${line.name}`]
      .map((s) => (s || '').trim())
      .filter(Boolean);

    let entry: string | undefined;
    for (const candidate of candidates) {
      if (operatorMap[candidate]) {
        entry = operatorMap[candidate];
        break;
      }
      const upper = candidate.toUpperCase();
      if (operatorMap[upper]) {
        entry = operatorMap[upper];
        break;
      }
    }
    if (!entry && operatorMap['*']) {
      entry = operatorMap['*'];
    }

    if (entry) {
      if (!entry.includes('@')) {
        return parseColorSpec(entry);
      }
      const variants = entry.split('|');
      const normHeadsign = headsign ? normalizePlace(headsign) : '';
      if (normHeadsign) {
        for (const variant of variants) {
          const atIdx = variant.indexOf('@');
          if (atIdx < 0) continue;
          const colorPart = variant.slice(0, atIdx);
          const places = variant.slice(atIdx + 1).split(';');
          for (const place of places) {
            const normPlace = normalizePlace(place);
            if (!normPlace) continue;
            if (normHeadsign === normPlace || normHeadsign.includes(normPlace) || normPlace.includes(normHeadsign)) {
              return parseColorSpec(colorPart);
            }
          }
        }
      }
      const firstAt = variants[0].indexOf('@');
      return parseColorSpec(firstAt >= 0 ? variants[0].slice(0, firstAt) : variants[0]);
    }
  }

  return modeFallbackColor(line.mode);
}

export function lineDisplayName(line: Pick<Line, 'name' | 'category'> | undefined): string {
  if (!line) return '';
  return (line.name || line.category || '').trim();
}
