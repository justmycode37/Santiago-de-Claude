/**
 * Reads SVG path data (the `d` attribute) and returns its outlines as closed
 * polygons. Used to turn pictogram drawings into shapes the orb's dots can fill.
 *
 * All path commands are understood (M L H V C S Q T A Z, absolute and relative).
 * Curves are cut into short straight pieces.
 */

/** A closed outline as a flat list: x0, y0, x1, y1, ... */
export type Polygon = number[];

const TAU = Math.PI * 2;
/** Upper limit on the points one drawing may produce, so that bad input cannot exhaust memory. */
const MAX_POINTS = 6000;

/**
 * The closed outlines of a filled drawing.
 * @param detail Longest straight piece a curve is cut into, in the path's own units.
 */
export function pathOutlines(d: string, detail = 6): Polygon[] {
  // A lone point or a line has no inside.
  return flatten(d, detail, false).filter((polygon) => polygon.length >= 6);
}

/**
 * The lines of a drawing that is meant to be stroked: every sub-path as a
 * list of points, open unless the path closes it with Z.
 */
export function pathLines(d: string, detail = 6): Polygon[] {
  return flatten(d, detail, true);
}

function flatten(d: string, detail: number, closeLines: boolean): Polygon[] {
  const polygons: Polygon[] = [];
  let current: Polygon | undefined;
  let points = 0;
  let at = 0;
  const end = d.length;

  const skip = () => {
    while (at < end) {
      const code = d.charCodeAt(at);
      // space, tab, line breaks, comma
      if (code === 32 || code === 9 || code === 10 || code === 13 || code === 44) at++;
      else break;
    }
  };
  const isNumberStart = () => {
    skip();
    if (at >= end) return false;
    const code = d.charCodeAt(at);
    return (code >= 48 && code <= 57) || code === 45 || code === 43 || code === 46;
  };
  const number = (): number => {
    skip();
    const from = at;
    if (d[at] === '-' || d[at] === '+') at++;
    while (at < end && d.charCodeAt(at) >= 48 && d.charCodeAt(at) <= 57) at++;
    if (d[at] === '.') {
      at++;
      while (at < end && d.charCodeAt(at) >= 48 && d.charCodeAt(at) <= 57) at++;
    }
    if ((d[at] === 'e' || d[at] === 'E') && at > from) {
      const mark = at;
      at++;
      if (d[at] === '-' || d[at] === '+') at++;
      const digits = at;
      while (at < end && d.charCodeAt(at) >= 48 && d.charCodeAt(at) <= 57) at++;
      if (at === digits) at = mark; // not an exponent after all
    }
    const value = Number(d.slice(from, at));
    if (at === from || !Number.isFinite(value)) throw new Error('Bad number in path data');
    return value;
  };
  /** Arc flags are single digits and may be written without a separator ("0 01.5"). */
  const flag = (): boolean => {
    skip();
    const char = d[at];
    if (char !== '0' && char !== '1') throw new Error('Bad flag in path data');
    at++;
    return char === '1';
  };

  // Pen position, start of the sub-path, and the last control point (for S and T).
  let x = 0,
    y = 0,
    startX = 0,
    startY = 0,
    controlX = 0,
    controlY = 0;
  let previous = '';

  const add = (px: number, py: number) => {
    if (!current) {
      current = [startX, startY];
      polygons.push(current);
      points++;
    }
    if (++points > MAX_POINTS) throw new Error('Path data is too long');
    current.push(px, py);
    x = px;
    y = py;
  };
  const pieces = (length: number) => Math.max(2, Math.min(40, Math.ceil(length / detail)));
  const cubic = (x1: number, y1: number, x2: number, y2: number, x3: number, y3: number) => {
    const x0 = x,
      y0 = y;
    const n = pieces(
      Math.hypot(x1 - x0, y1 - y0) + Math.hypot(x2 - x1, y2 - y1) + Math.hypot(x3 - x2, y3 - y2),
    );
    for (let i = 1; i <= n; i++) {
      const t = i / n,
        u = 1 - t;
      add(
        u * u * u * x0 + 3 * u * u * t * x1 + 3 * u * t * t * x2 + t * t * t * x3,
        u * u * u * y0 + 3 * u * u * t * y1 + 3 * u * t * t * y2 + t * t * t * y3,
      );
    }
  };
  const arc = (
    rx: number,
    ry: number,
    turnDegrees: number,
    large: boolean,
    sweep: boolean,
    x1: number,
    y1: number,
  ) => {
    const x0 = x,
      y0 = y;
    rx = Math.abs(rx);
    ry = Math.abs(ry);
    if (rx === 0 || ry === 0 || (x0 === x1 && y0 === y1)) {
      add(x1, y1);
      return;
    }
    // From the two end points to the centre and the angles (SVG implementation notes, F.6.5).
    const turn = (turnDegrees * Math.PI) / 180;
    const cos = Math.cos(turn),
      sin = Math.sin(turn);
    const dx = (x0 - x1) / 2,
      dy = (y0 - y1) / 2;
    const px = cos * dx + sin * dy,
      py = -sin * dx + cos * dy;
    const fit = (px * px) / (rx * rx) + (py * py) / (ry * ry);
    if (fit > 1) {
      rx *= Math.sqrt(fit);
      ry *= Math.sqrt(fit);
    }
    const over = rx * rx * py * py + ry * ry * px * px;
    const root = Math.sqrt(Math.max(0, (rx * rx * ry * ry - over) / over));
    const side = large === sweep ? -root : root;
    const cxp = (side * rx * py) / ry,
      cyp = (-side * ry * px) / rx;
    const cx = cos * cxp - sin * cyp + (x0 + x1) / 2,
      cy = sin * cxp + cos * cyp + (y0 + y1) / 2;
    const from = Math.atan2((py - cyp) / ry, (px - cxp) / rx);
    let span = Math.atan2((-py - cyp) / ry, (-px - cxp) / rx) - from;
    if (sweep && span < 0) span += TAU;
    if (!sweep && span > 0) span -= TAU;
    const n = pieces(Math.abs(span) * Math.max(rx, ry));
    for (let i = 1; i < n; i++) {
      const angle = from + (span * i) / n;
      const ex = rx * Math.cos(angle),
        ey = ry * Math.sin(angle);
      add(cx + cos * ex - sin * ey, cy + sin * ex + cos * ey);
    }
    add(x1, y1);
  };

  let command = '';
  for (;;) {
    skip();
    if (at >= end) break;
    const char = d[at];
    if (/[a-zA-Z]/.test(char)) {
      command = char;
      at++;
    } else if (!command || command === 'Z' || command === 'z') {
      throw new Error('Path data must start with a command');
    } else if (command === 'M') {
      command = 'L'; // further pairs after a move are lines
    } else if (command === 'm') {
      command = 'l';
    }
    const relative = command >= 'a';
    const baseX = relative ? x : 0,
      baseY = relative ? y : 0;
    switch (command.toUpperCase()) {
      case 'M':
        startX = x = baseX + number();
        startY = y = baseY + number();
        current = undefined;
        break;
      case 'L': {
        const px = baseX + number();
        add(px, baseY + number());
        break;
      }
      case 'H':
        add(baseX + number(), y);
        break;
      case 'V':
        add(x, baseY + number());
        break;
      case 'C': {
        const x1 = baseX + number(),
          y1 = baseY + number();
        controlX = baseX + number();
        controlY = baseY + number();
        const x3 = baseX + number();
        cubic(x1, y1, controlX, controlY, x3, baseY + number());
        break;
      }
      case 'S': {
        const smooth = 'CcSs'.includes(previous);
        const x1 = smooth ? 2 * x - controlX : x,
          y1 = smooth ? 2 * y - controlY : y;
        controlX = baseX + number();
        controlY = baseY + number();
        const x3 = baseX + number();
        cubic(x1, y1, controlX, controlY, x3, baseY + number());
        break;
      }
      case 'Q':
      case 'T': {
        if (command.toUpperCase() === 'Q') {
          controlX = baseX + number();
          controlY = baseY + number();
        } else {
          const smooth = 'QqTt'.includes(previous);
          controlX = smooth ? 2 * x - controlX : x;
          controlY = smooth ? 2 * y - controlY : y;
        }
        const x0 = x,
          y0 = y;
        const x2 = baseX + number(),
          y2 = baseY + number();
        // The same curve written as a cubic.
        cubic(
          x0 + (2 / 3) * (controlX - x0),
          y0 + (2 / 3) * (controlY - y0),
          x2 + (2 / 3) * (controlX - x2),
          y2 + (2 / 3) * (controlY - y2),
          x2,
          y2,
        );
        break;
      }
      case 'A': {
        const rx = number(),
          ry = number(),
          turn = number();
        const large = flag(),
          sweep = flag();
        const x1 = baseX + number();
        arc(rx, ry, turn, large, sweep, x1, baseY + number());
        break;
      }
      case 'Z':
        if (closeLines && current) current.push(startX, startY);
        x = startX;
        y = startY;
        current = undefined;
        break;
      default:
        throw new Error(`Unknown path command "${command}"`);
    }
    previous = command;
    // A command letter may be followed by several sets of numbers; Z takes none.
    if (command !== 'Z' && command !== 'z' && !isNumberStart()) command = '';
  }
  return polygons;
}

/** True when the point is inside the outlines (non-zero rule, as SVG fills by default). */
export function insidePolygons(polygons: readonly Polygon[], x: number, y: number): boolean {
  let winding = 0;
  for (const polygon of polygons) {
    const n = polygon.length;
    let ax = polygon[n - 2],
      ay = polygon[n - 1];
    for (let i = 0; i < n; i += 2) {
      const bx = polygon[i],
        by = polygon[i + 1];
      if (ay <= y) {
        if (by > y && (bx - ax) * (y - ay) - (x - ax) * (by - ay) > 0) winding++;
      } else if (by <= y && (bx - ax) * (y - ay) - (x - ax) * (by - ay) < 0) {
        winding--;
      }
      ax = bx;
      ay = by;
    }
  }
  return winding !== 0;
}
