import { nearby } from './near.mjs';
import init, { Transit, Walking, Neighborhood, Geocoder } from './kante_client.js';

async function load() {
  const url = new URL('./transit.bin', import.meta.url);
  const [wasm, response] = await Promise.all([init(), fetch(url)]);
  if (!response.ok) throw new Error(`Transit snapshot: HTTP ${response.status}`);
  const start = performance.now();
  const snapshot = new Uint8Array(await response.arrayBuffer());
  const planner = new Transit(snapshot);
  return { planner, memory: wasm.memory, bytes: snapshot.byteLength, loadMs: performance.now() - start };
}

// Cache the decoded neighbourhoods in use and a bounded set of compressed
// tiles. A station-only search never opens the walking index.
const areas = new Map(), tiles = new Map();
let index, station, cachedBytes = 0;

function endpoint(value) {
  if (typeof value === 'string' && value.startsWith('st:')) return value;
  if (!Number.isFinite(value?.lat) || !Number.isFinite(value?.lon)) {
    throw new Error('Expected a station ID or {lat, lon}');
  }
  return value.lat + ',' + value.lon;
}

async function neighborhoods(points, stats, options) {
  async function download(key) {
    const response = await fetch(new URL('./walk/' + key + '.bin', import.meta.url));
    if (!response.ok) throw new Error('Walking data ' + key + ' HTTP ' + response.status);
    const data = new Uint8Array(await response.arrayBuffer());
    stats.walkBytes += data.byteLength;
    return data;
  }
  index ??= new Walking(await download('index'));
  station ??= new Neighborhood();
  const groups = points.map(p => p.startsWith('st:') ? [] : index.keys(p, options));
  const ids = groups.map(keys => keys.join('/'));
  for (const [id, area] of areas) {
    if (!ids.includes(id)) {
      areas.delete(id);
      area.free();
    }
  }
  const needed = new Set(groups.flatMap((keys, i) => areas.has(ids[i]) ? [] : keys));
  const pending = new Map();
  await Promise.all([...needed].map(async key => {
    pending.set(key, tiles.get(key) ?? await download(key));
  }));
  for (const [i, keys] of groups.entries()) {
    if (!keys.length || areas.has(ids[i])) continue;
    const area = new Neighborhood();
    try {
      for (const key of keys) area.add(index, key, pending.get(key));
      area.build();
      areas.set(ids[i], area);
    } catch (err) {
      area.free();
      throw err;
    }
  }
  for (const [key, data] of pending) {
    if (!tiles.delete(key)) cachedBytes += data.byteLength;
    tiles.set(key, data);
  }
  while (cachedBytes > 4 * 1024 * 1024) {
    const key = tiles.keys().next().value;
    cachedBytes -= tiles.get(key).byteLength;
    tiles.delete(key);
  }
  stats.walkTiles = new Set(groups.flat()).size;
  return ids.map(id => areas.get(id) ?? station);
}

// Text search can run before the timetable has been requested. Keep only the
// last assembled index in WASM and reuse compressed files across keystrokes.
const files = new Map();
let geocoder, fileBytes = 0;
async function search({ q, near, within, limit = 10 }) {
  if (typeof q !== 'string' || q.length > 256) throw new Error('Invalid search query');
  if (!Number.isInteger(limit) || limit < 1 || limit > 30) throw new Error('Invalid search limit');
  function coordinate(p) {
    if (p == null) return '';
    if (!Number.isFinite(p.lat) || !Number.isFinite(p.lon)) throw new Error('Invalid search point');
    return p.lat + ',' + p.lon;
  }
  const stats = { searchBytes: 0, searchFiles: 0 };
  const start = performance.now();
  async function download(key) {
    const response = await fetch(new URL('./search/' + key + '.bin', import.meta.url));
    if (!response.ok) throw new Error('Search data ' + key + ' HTTP ' + response.status);
    const data = new Uint8Array(await response.arrayBuffer());
    stats.searchBytes += data.byteLength;
    stats.searchFiles++;
    return data;
  }
  const wasm = await init();
  geocoder ??= new Geocoder(await download('index'));
  const keys = Array.from(geocoder.select(q));
  const parts = await Promise.all(keys.map(key => files.get(key) ?? download(key)));
  for (const [i, key] of keys.entries()) {
    geocoder.add(key, parts[i]);
    if (!files.delete(key)) fileBytes += parts[i].byteLength;
    files.set(key, parts[i]);
  }
  while (fileBytes > 4 * 1024 * 1024) {
    const key = files.keys().next().value;
    fileBytes -= files.get(key).byteLength;
    files.delete(key);
  }
  const result = JSON.parse(geocoder.query(q, coordinate(near), coordinate(within?.southWest), coordinate(within?.northEast), limit));
  stats.searchMs = performance.now() - start;
  stats.wasmBytes = wasm.memory.buffer.byteLength;
  return { result, stats };
}

let ready, alternate;
async function handle(data) {
  const { id, from, to, at } = data;
  try {
    if (data.tags?.length || data.reverse) return self.postMessage({ id, result: await nearby(data) });
    if ('q' in data) return self.postMessage({ id, ...await search(data) });
    const board = 'board' in data, trip = 'trip' in data;
    if (board && (!Number.isInteger(data.limit ?? 20) || (data.limit ?? 20) < 1 || (data.limit ?? 20) > 200)) {
      throw new Error('Invalid departure limit');
    }
    if (trip && ((data.tripIndex != null && (!Number.isInteger(data.tripIndex) || data.tripIndex < 0 || data.tripIndex > 0xffffffff)) ||
        typeof data.trip !== 'string' || typeof data.serviceDate !== 'string')) throw new Error('Invalid trip reference');
    const [a, b] = board || trip ? [] : [endpoint(from), endpoint(to)];
    const via = (data.options?.via ?? []).map(([place, stay]) => [endpoint(place), stay]);
    const options = JSON.stringify({ ...data.options, via });
    if (data.walk) {
      await init();
      const stats = { walkBytes: 0 };
      const [area] = await neighborhoods([a], stats, options);
      return self.postMessage({ id, result: JSON.parse(area.walk(a, b, at, options)), stats });
    }
    const { planner, memory, bytes, loadMs } = await (ready ??= load().catch(error => {
      ready = undefined;
      throw error;
    }));
    const stats = { bytes, loadMs, walkBytes: 0, walkTiles: 0 };
    const free = data.options?.wheelchair || data.options?.stairs === 3;
    const file = free ? 'step-free.bin' : (data.options?.stairs === 2 || data.options?.escalators === false) ? 'few.bin' : null;
    if (file && alternate !== file) {
      const response = await fetch(new URL('./' + file, import.meta.url));
      if (!response.ok) throw new Error('Transfer paths HTTP ' + response.status);
      planner.transfers(free, new Uint8Array(await response.arrayBuffer()));
      alternate = file;
    }
    const start = performance.now();
    const points = [a, b, ...via.map(v => v[0])];
    const local = !board && !trip && points.some(p => !p.startsWith('st:'));
    const ends = local ? await neighborhoods(points, stats, options) : null;
    if (ends) while (ends.length < 5) ends.push(station);
    stats.walkLoadMs = performance.now() - start;
    const plan = performance.now();
    const result = JSON.parse(board ? planner.departures(data.board, at, data.limit ?? 20)
      : trip ? planner.trip(data.tripIndex, data.trip, data.serviceDate)
      : ends ? planner.local(a, b, at, ...ends, options) : planner.plan(a, b, at, options));
    stats.planMs = performance.now() - plan;
    stats.wasmBytes = memory.buffer.byteLength;
    self.postMessage({ id, result, stats });
  } catch (error) {
    self.postMessage({ id, error: String(error) });
  }
}

// Only one request may own the WASM areas at a time. Spatial lookups have
// their own cache and can fetch place tiles while the timetable loads.
let queue = Promise.resolve(), spatial = Promise.resolve();
self.onmessage = ({ data }) => {
  if (data.tags?.length || data.reverse) spatial = spatial.then(() => handle(data));
  else queue = queue.then(() => handle(data));
};
