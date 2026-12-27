// Cell coordinates and row layout are shared with the native spatial exporter.
// Read one file at a time so a zoomed-out map never holds every decoded cell.
let catalog, size = 0;
const files = new Map();
async function read(key) {
  const r = await fetch(new URL('./near/' + key, import.meta.url));
  if (!r.ok) throw new Error('Place data ' + key + ' HTTP ' + r.status);
  return r;
}
async function rows(key) {
  const data = files.get(key) ?? await (await read(key + '.bin')).arrayBuffer();
  if (!files.delete(key)) size += data.byteLength;
  files.set(key, data);
  while (size > 4 * 1024 * 1024) {
    const oldest = files.keys().next().value;
    size -= files.get(oldest).byteLength;
    files.delete(oldest);
  }
  return new Response(new Response(data).body.pipeThrough(new DecompressionStream('gzip'))).json();
}
export async function nearby({ near, tags = [], within, radiusM = 1500, limit = 40, named = 0, reverse, q = '' }) {
  if (!Number.isFinite(near?.lat) || !Number.isFinite(near?.lon)) throw new Error('Invalid near point');
  catalog ??= await (await read('index.json')).json();
  const radius = reverse ? 500 : Math.min(25000, radiusM);
  const scale = Math.cos(near.lat * Math.PI / 180) * 111132;
  const cells = [];
  for (const key of catalog) {
    if (!reverse && key.startsWith('a')) continue;
    const [i, j] = key.slice(1).split('_').map(Number);
    const dy = Math.max(0, Math.abs(near.lat - (i + .5) * .1) - .05) * 111132;
    const dx = Math.max(0, Math.abs(near.lon - (j + .5) * .15) - .075) * scale;
    const distance = Math.hypot(dx, dy);
    if (within ? i * .1 <= within.northEast.lat && (i + 1) * .1 >= within.southWest.lat &&
      j * .15 <= within.northEast.lon && (j + 1) * .15 >= within.southWest.lon : distance <= radius) {
      cells.push({ key, distance });
    }
  }
  const matches = [], seen = new Set(), words = q.toLowerCase().split(/\s+/);
  const count = reverse ? 1 : Math.min(limit, 100), want = reverse ? 0 : Math.min(named, 100);
  for (const { key, distance } of cells.sort((a, b) => a.distance - b.distance)) {
    if (matches.length >= count && matches.at(-1).distM < distance && matches.filter(h => !h.unnamed).length >= want) break;
    for (const [latE7, lonE7, id, name, detail, tag, category, icon, prominence, info] of await rows(key)) {
      if (seen.has(id) || (!reverse && (!tags.includes(tag) || !words.every(w => name.toLowerCase().includes(w))))) continue;
      const lat = latE7 / 1e7, lon = lonE7 / 1e7;
      const distM = Math.hypot((lat - near.lat) * 111132, (lon - near.lon) * scale);
      if (within ? lat < within.southWest.lat || lat > within.northEast.lat ||
          lon < within.southWest.lon || lon > within.northEast.lon : distM > radius) continue;
      const house = key.startsWith('a');
      if (reverse && house && distM > 60) continue;
      seen.add(id);
      matches.push({ id, name, detail, tag, category, icon, prominence, info, pos: { latE7, lonE7 },
        kind: house ? 'Address' : 'Poi', modes: 0, distM: Math.round(distM), target: { lat, lon },
        unnamed: category && (name === category || name.startsWith(category + ' (')) });
    }
    matches.sort((a, b) => a.distM - b.distM);
    let names = 0;
    const kept = matches.filter((h, i) => (!h.unnamed && ++names <= want) || i < count);
    matches.length = 0;
    matches.push(...kept);
  }
  return { results: matches };
}
