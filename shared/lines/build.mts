// Native apps and the server need no colour calculations or parser for the timetable's compact notation.
// Use the original colour pair as the key so that thousands of routes share a small palette.
import { LINE_COLOR_DATA } from './operators.mts';
import { colorsOf, contrast, FALLBACK, trams, type LineColor } from './palette.mts';

const rgb = (hex: string) => hex ? parseInt(hex.slice(1), 16) : undefined;
const ios = ({ bg, fg, line, dline, edge, dedge }: LineColor) => ({
  bg: rgb(bg), fg: rgb(fg), line: rgb(line), darkLine: rgb(dline), edge: rgb(edge), darkEdge: rgb(dedge),
});

// Journey cards use a darker background and lighten the route in steps towards 95% white.
function card({ bg, fg }: LineColor) {
  const channels = [1, 3, 5].map(i => parseInt(bg.slice(i, i + 2), 16) / 255);
  let line = bg;
  for (let i = 1; i <= 10 && contrast(line, '#16191E') < 2.6; i++) {
    line = '#' + channels.map(v => Math.round((v + (0.95 - v) * i / 10) * 255).toString(16).padStart(2, '0')).join('').toUpperCase();
  }
  return { bg: bg.slice(1), fg: fg.slice(1), line: line.slice(1), edge: contrast(bg, '#151719') < 1.6 };
}

export function catalogue(target: 'android' | 'ios' | 'card') {
  const palette = new Map<string, object>();
  function add(key: string) {
    if (palette.has(key)) return;
    if (!/^[0-9A-F]{6}( [0-9A-F]{6})?$/.test(key)) throw new Error(`Invalid line colour ${key}`);
    const [bg, text] = key.split(' '), c = colorsOf('#' + bg, text && '#' + text, target === 'android');
    palette.set(key, target === 'ios' ? ios(c) : target === 'card' ? card(c) : c);
  }
  const operators = Object.fromEntries(Object.entries(LINE_COLOR_DATA).map(([name, lines]) => [
    name, Object.fromEntries(Object.entries(lines).map(([ref, entry]) => [
      ref, entry.split('|').map(row => {
        const [color, ends] = row.split('@');
        add(color);
        return { color, ends: ends?.split(';') };
      }),
    ])),
  ]));
  // Android has always used the operator's own entry, even for trams in Zürich.
  if (target !== 'android') for (const lines of Object.values(trams)) Object.values(lines).forEach(add);
  if (target === 'card') add(FALLBACK.calm.bg.slice(1));
  return { operators, trams: target === 'android' ? undefined : trams, palette: Object.fromEntries(palette) };
}
