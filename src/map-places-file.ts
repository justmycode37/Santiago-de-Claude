// ---------- A tile of map-places/, in columns ----------
// tools/build-map-places.mts writes each tile's rows (MapPlaceRow) as columns, which zip about a fifth smaller than the
// rows themselves: the positions as whole millionths of a degree, each the step from the row before; the categories
// as runs (the rows are sorted by category); the names; and each detail field (address, opening hours, …) as the rows
// that have it, each as the step from the one before, and its values. rowsOfTile() gives back the rows as they were,
// but for the order of a row's detail keys: they come back in the order the tile first has them, which may differ
// from the row's own (nothing reads them in order).
// The file is map-places/<key>.c.json (MapPlaceTileFile); a page of the builds before (<key>.json, rows) finds no
// file of its format, and the reverse.

/** The file name of a tile's key ('4-123-750' → '4-123-750.c.json'). */
export const tileFileName = (key: string) => `${key}.c.json`;

/** A tile's rows as its file has them. Throws on a row it could not give back as it is: a position with more than six
 *  decimals, a name that is neither text nor 0, details that are empty or have a value undefined. */
export function tileFile(v: string, rows: MapPlaceRow[]): MapPlaceTileFile {
  const x: number[] = [], y: number[] = [], c: number[] = [], n: (string | 0)[] = [], d: MapPlaceTileFile['d'] = {};
  const lastRow = new Map<string, number>();
  let lastX = 0, lastY = 0;
  rows.forEach(([lon, lat, cat, name, details], i) => {
    const mx = Math.round(lon * 1e6), my = Math.round(lat * 1e6);
    if (mx / 1e6 !== lon || my / 1e6 !== lat) throw new Error(`map-places: ${lon},${lat} has more than six decimals`);
    if (typeof name !== 'string' && name !== 0) throw new Error(`map-places: the name of ${lon},${lat} is ${name}`);
    if (details && (!Object.keys(details).length || Object.values(details).some((v) => v === undefined))) {
      throw new Error(`map-places: the details of ${lon},${lat} are empty or have a value undefined`);
    }
    x.push(mx - lastX); y.push(my - lastY);
    lastX = mx; lastY = my;
    if (c.length && c[c.length - 2] === cat) c[c.length - 1]++;
    else c.push(cat, 1);
    n.push(name);
    for (const [k, value] of Object.entries(details || {})) {
      const field = d[k as keyof MapPlaceDetails] ||= [[], []];
      field[0].push(i - (lastRow.get(k) ?? 0));
      field[1].push(value);
      lastRow.set(k, i);
    }
  });
  return { v, x, y, c, n, d };
}

/** The rows of a tile's file, in its order; null when the file is not of this format or does not add up. */
export function rowsOfTile(file: MapPlaceTileFile): MapPlaceRow[] | null {
  if (!file || !Array.isArray(file.x) || !Array.isArray(file.c) || !file.d || typeof file.d !== 'object') return null;
  const count = file.x.length;
  if (!Array.isArray(file.y) || !Array.isArray(file.n) || file.y.length !== count || file.n.length !== count || file.c.length % 2) return null;
  const rows: MapPlaceRow[] = new Array(count);
  let x = 0, y = 0, at = 0;
  for (let r = 0; r < file.c.length; r += 2) {
    const end = at + file.c[r + 1];
    if (!(end > at && end <= count)) return null;
    for (; at < end; at++) {
      x += file.x[at]; y += file.y[at];
      rows[at] = [x / 1e6, y / 1e6, file.c[r], file.n[at]];
    }
  }
  if (at !== count) return null; // the category runs do not cover every row
  for (const [k, field] of Object.entries(file.d)) {
    const [steps, values] = field || [];
    if (!Array.isArray(steps) || !Array.isArray(values) || steps.length !== values.length) return null;
    let i = 0;
    for (let j = 0; j < steps.length; j++) {
      i += steps[j];
      if (!(i >= 0 && i < count) || (j && !steps[j])) return null; // a row outside the tile, or the same row twice
      ((rows[i][4] ||= {}) as Record<string, unknown>)[k] = values[j];
    }
  }
  return rows;
}
