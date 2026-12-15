// ---- Line colours: a line is shown in the colour it is known by (Bern's tram 9 yellow, Zürich's tram 10 pink),
//      on its badge, its ride on the map and its vehicle. The colours are the operators' own or OpenStreetMap's,
//      by operator and line number (line-color-data.ts, built by tools/build-line-colors.mts;
//      docs/line-colours.md). A line without one is shown as its kind is in Switzerland: long-distance trains in
//      the red of the departure boards, everything else in a plain grey that claims no colour. ----
import { LINE_COLOR_DATA } from './line-color-data.ts';
import type { VehicleKind } from './vehicle-kind.ts';

/** The mode a timetable category stands for (modeOf, src/engine-journey.ts); any other category is a bus
 *  (Bus, on-demand ALT/AST/RUF, rail replacement SEV/EV). Germany and Austria add ECE/ECM, FLX (FlixTrain),
 *  WB (WESTbahn), MEX, RS, CJX, REX and D among trains; U (U-Bahn: the page draws a metro as a tram) and STR among
 *  trams; Fähre and SCH among boats (docs/line-colours.md, "Germany and Austria"). */
export function categoryMode(category: string | null | undefined): VehicleKind {
  const c = (category || '').toUpperCase(); // some rides come without a category
  if (/^(IC|ICE|ICN|IR|IRE|EC|ECE|ECM|EN|EXT|NJ|RE|R|RB|RS|REX|CJX|MEX|S|SN|PE|TGV|RJ|RJX|GEX|BEX|VAE|TER|FLX|WB|D)$/.test(c)) return 'train';
  if (/^(T|TRAM|STR|M|U)$/.test(c)) return 'tram';
  if (/^(BAT|FAE|BAV|FÄHRE|FAEHRE|SCH)$/.test(c)) return 'boat';
  if (/^(FUN|PB|GB|SL|LB|ASC)$/.test(c)) return 'cable';
  return 'bus';
}

/** A line's colours. Its badge is the same on the light and the dark theme; what is drawn in its colour straight
 *  onto the page or the map (a ride's line, a bar) is moved off the background where the two would run together. */
export interface LineColor {
  /** The badge: background and text. */
  bg: string;
  fg: string;
  /** A line or bar in the colour, on the light and on the dark theme: Zürich's white bus lines are drawn dark on the light one. */
  line: string;
  dline: string;
  /** An outline for the badge where its background is the page's (light / dark theme); '' where it needs none. */
  edge: string;
  dedge: string;
}
/** What a line without a colour of its own is shown as: 'sbb' long-distance trains, 'plain' anything else. */
type LineKind = 'sbb' | 'plain';

const WHITE = '#FFFFFF', INK = '#14161A';
const NIGHT = '#16191E'; // the dark theme's surfaces, and about its map
const SBB_RED = '#EB0000', PLAIN = '#5B6370';

const channels = (hex: string) => [1, 3, 5].map((i) => parseInt(hex.slice(i, i + 2), 16));
function luminance(hex: string) {
  const [r, g, b] = channels(hex).map((v) => (v / 255 <= 0.03928 ? v / 255 / 12.92 : ((v / 255 + 0.055) / 1.055) ** 2.4));
  return 0.2126 * r + 0.7152 * g + 0.0722 * b;
}
/** How far apart two colours are in lightness, as WCAG counts it: 1 (the same) to 21 (black on white). */
export function contrast(a: string, b: string) {
  const la = luminance(a), lb = luminance(b);
  return (Math.max(la, lb) + 0.05) / (Math.min(la, lb) + 0.05);
}
/** `a` with a share `t` of `b` mixed in. */
function mix(a: string, b: string, t: number) {
  const ca = channels(a), cb = channels(b);
  return '#' + ca.map((v, i) => Math.round(v + (cb[i] - v) * t).toString(16).padStart(2, '0')).join('').toUpperCase();
}
const grey = (hex: string) => { const c = channels(hex); return Math.max(...c) - Math.min(...c) < 30; };
/** `colour` as it can be drawn on `ground`: itself where it stands out, else moved towards `to` (a grey: the text's colour). */
function onGround(colour: string, fg: string, ground: string, to: string, enough: number, target: number) {
  if (contrast(colour, ground) >= enough) return colour;
  if (grey(colour)) return contrast(fg, ground) >= 3 ? fg : to;
  for (let t = 0.1; t < 1; t += 0.1) { const c = mix(colour, to, t); if (contrast(c, ground) >= target) return c; }
  return to;
}

/** The colours of a badge with this background (and, where the line's own is known, this text). */
export function colorsOf(bg: string, text?: string | null): LineColor {
  const fg = text && contrast(bg, text) >= 3 ? text : contrast(bg, WHITE) >= 3 ? WHITE : INK;
  return {
    bg, fg,
    line: onGround(bg, fg, WHITE, INK, 1.25, 1.45),
    dline: onGround(bg, fg, NIGHT, '#F2F3F5', 2, 2.6),
    edge: contrast(bg, WHITE) < 1.25 ? mix(bg, fg, 0.45) : '',
    dedge: contrast(bg, NIGHT) < 1.6 ? mix(bg, fg, 0.45) : '',
  };
}
const FALLBACK: Record<LineKind, LineColor> = { sbb: colorsOf(SBB_RED), plain: colorsOf(PLAIN) };
// A long-distance or fast regional train of a railway of Germany or Austria without a colour of its own is shown in
// its railway's red, not SBB's; FlixTrain and WESTbahn, one brand for every line, in theirs. The operator as the
// timetables name it (DELFI agency.txt: "DB Fernverkehr AG", "DB Regio AG …", "Österreichische Bundesbahnen",
// "WESTbahn", "FlixTrain-de"). Colours: bahn.de's and oebb.at's pages (#EC0016, #E2002A), westbahn.at's
// theme-color (#008FC8), FlixTrain's route_color in DELFI (73D700); seen 14 Dec 2026.
const OPERATOR_COLOR: [RegExp, LineColor, boolean][] = [
  [/^db\b|deutsche bahn/i, colorsOf('#EC0016'), false],
  [/österreichische bundesbahnen|^öbb\b|^oebb\b/i, colorsOf('#E2002A'), false],
  [/westbahn/i, colorsOf('#008FC8'), true],
  [/^flix ?train/i, colorsOf('#73D700'), true],
];
function fallbackOf(operator: string, kind: LineKind) {
  for (const [re, c, every] of OPERATOR_COLOR) if ((every || kind === 'sbb') && re.test(operator)) return c;
  return FALLBACK[kind];
}

/** A line's number as the colour table writes it: "S 7" → "S7", "007" → "7". */
const refOf = (s: string) => s.replace(/\s+/g, '').toUpperCase().replace(/^0+(?=\d)/, '');
const known = new Map<string, LineColor>();
/** Which of an operator's lines of one number a ride is of ("COLOUR@place;place|COLOUR@…": SBB's S3 of Zürich,
 *  of Basel and of Luzern): the one that goes where the ride goes. '' when none does, or the ride does not say. */
function lineTo(entry: string, to: string | null | undefined) {
  const ends = (to || '').split(' | '); // a train that divides goes to both
  for (const line of entry.split('|')) {
    const [colour, places] = line.split('@');
    if (places.split(';').some((p) => ends.includes(p))) return colour;
  }
  return '';
}
/** The colour of a line of `operator` (as the timetable names it) that goes by one of `refs` (the first that the
 *  table has counts: "S7" before "7"); `kind` says what it is shown as when the table does not have it. `to`, where
 *  the ride goes (its headsign), tells apart lines the operator runs under one number. */
export function lineColorOf(operator: string | null | undefined, refs: string[], kind: LineKind, to?: string | null): LineColor {
  const of = LINE_COLOR_DATA[(operator || '').trim().toLowerCase()];
  let entry = of && refs.map((r) => of[refOf(r)]).find(Boolean);
  if (entry && entry.includes('@')) entry = lineTo(entry, to);
  entry = entry || (of && of['*']);
  if (!entry) return fallbackOf(operator || '', kind);
  let c = known.get(entry);
  if (!c) {
    const [bg, text] = entry.split(' ');
    known.set(entry, c = colorsOf('#' + bg, text ? '#' + text : null));
  }
  return c;
}
