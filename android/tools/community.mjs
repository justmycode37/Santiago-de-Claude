// Turn the web app's community-event data (plain browser scripts and one TypeScript array) into the one JSON
// file the native Android community screens read: <assets>/community/events.json.
//
//   import { bundleCommunity } from './community.mjs';
//   bundleCommunity('/abs/path/to/repo', '/abs/path/to/android/app/build/santiagoAssets');
//
// Reads (all under `root`): swiss-workshops.js, bern-events.js, community-programmes.js and the `listings` array of
// src/extensions/events/index.ts, the same lists src/extensions/events/index.ts builds its cards from. Writes the file
// above, and copies into <assets>/public/ any event picture (event-images/…) and the map-places/ tiles that the
// release copy of dist/ did not bring. Throws, and writes nothing, when the data is not what the app expects.
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';

const CATEGORIES = ['language', 'food', 'legal', 'jobs', 'workshop', 'community', 'sport', 'kids', 'health'];
const SWITZERLAND = { west: 5.9, south: 45.7, east: 10.6, north: 47.9 };

function runScript(file, globals) {
  const context = vm.createContext({ window: {} });
  vm.runInContext(fs.readFileSync(file, 'utf8'), context, { filename: file, timeout: 10_000 });
  return Object.fromEntries(globals.map(name => [name, context.window[name] || []]));
}

/** The array literal `const listings: EventListing[] = [ … ];` of the events add-on: plain JavaScript inside. */
function inlineListings(file) {
  const source = fs.readFileSync(file, 'utf8');
  const start = source.indexOf('const listings: EventListing[] = [');
  if (start < 0) throw new Error('community: the listings of ' + file + ' were not found');
  const open = source.indexOf('[', source.indexOf('=', start));
  const end = source.indexOf('\n];', open);
  if (end < 0) throw new Error('community: the listings of ' + file + ' do not end');
  return vm.runInNewContext('(' + source.slice(open, end + 2) + ')', {}, { timeout: 10_000 });
}

const text = (value, field, event) => {
  if (value === undefined || value === null || value === '') return undefined;
  if (typeof value !== 'string') throw new Error(`community: ${event}: ${field} is not text`);
  return value;
};

function normalise(event) {
  const id = text(event.id, 'id', '?');
  if (!id) throw new Error('community: an event has no id: ' + JSON.stringify(event).slice(0, 120));
  if (!CATEGORIES.includes(event.cat)) throw new Error(`community: ${id}: unknown category ${event.cat}`);
  const c = event.coordinates;
  if (!Array.isArray(c) || c.length !== 2 || !(c[0] > SWITZERLAND.west && c[0] < SWITZERLAND.east
    && c[1] > SWITZERLAND.south && c[1] < SWITZERLAND.north)) {
    throw new Error(`community: ${id}: coordinates ${JSON.stringify(c)} are not in Switzerland`);
  }
  for (const field of ['title', 'venue', 'when', 'about', 'audience', 'url', 'city']) {
    if (!text(event[field], field, id)) throw new Error(`community: ${id}: ${field} is missing`);
  }
  if (!Array.isArray(event.tags)) throw new Error(`community: ${id}: tags is not a list`);
  const out = {
    id, cat: event.cat, title: event.title, lon: c[0], lat: c[1], city: event.city, venue: event.venue,
    when: event.when, about: event.about, audience: event.audience, tags: event.tags, url: event.url,
  };
  for (const field of ['through', 'cost', 'attendance', 'image', 'imageSource']) {
    const value = text(event[field], field, id);
    if (value !== undefined) out[field] = value;
  }
  if (out.through && Number.isNaN(Date.parse(out.through))) throw new Error(`community: ${id}: through is not a date`);
  if (event.areaOnly) out.areaOnly = true;
  return out;
}

function copyIfMissing(from, to) {
  if (fs.existsSync(to) || !fs.existsSync(from)) return false;
  fs.mkdirSync(path.dirname(to), { recursive: true });
  fs.cpSync(from, to, { recursive: true });
  return true;
}

/**
 * @param {string} root absolute path of the repository (web sources and data)
 * @param {string} assets absolute path of the generated Android asset root (the folder that holds public/)
 * @returns {{ events: number, withImage: number, copiedImages: number, missingImages: string[], file: string, bytes: number }}
 */
export function bundleCommunity(root, assets) {
  if (!path.isAbsolute(root) || !path.isAbsolute(assets)) throw new Error('community: root and assets must be absolute paths');
  const data = {
    ...runScript(path.join(root, 'swiss-workshops.js'), ['SWISS_WORKSHOPS', 'SWISS_EVENT_SERIES']),
    ...runScript(path.join(root, 'bern-events.js'), ['BERN_EVENTS']),
    ...runScript(path.join(root, 'community-programmes.js'), ['COMMUNITY_PROGRAMMES']),
  };
  // an event that takes place several times: each session with the rest of the series is one event
  const sessions = data.SWISS_EVENT_SERIES.flatMap(({ sessions: list, ...series }) => list.map(session => ({ ...series, ...session })));
  const all = [
    ...inlineListings(path.join(root, 'src/extensions/events/index.ts')),
    ...data.SWISS_WORKSHOPS, ...sessions, ...data.COMMUNITY_PROGRAMMES, ...data.BERN_EVENTS,
  ];
  const seen = new Set();
  const events = [];
  for (const raw of all) {
    const event = normalise(raw);
    if (seen.has(event.id)) continue; // the first listing of an id is the one the page shows first, too
    seen.add(event.id);
    events.push(event);
  }
  if (events.length < 100) throw new Error(`community: only ${events.length} events: a data file is missing or empty`);

  const pub = path.join(assets, 'public');
  let copied = 0;
  const missing = [];
  for (const event of events) {
    if (!event.image) continue;
    if (/^[a-z][a-z0-9+.-]*:/i.test(event.image)) { delete event.image; continue; } // an address: never loaded on the device
    if (copyIfMissing(path.join(root, event.image), path.join(pub, event.image))) copied++;
    if (!fs.existsSync(path.join(pub, event.image))) { missing.push(event.image); delete event.image; }
  }
  // the tiles the place layers read (normally already there with the rest of dist/)
  copyIfMissing(path.join(root, 'map-places'), path.join(pub, 'map-places'));

  const file = path.join(assets, 'community', 'events.json');
  fs.mkdirSync(path.dirname(file), { recursive: true });
  const json = JSON.stringify({ version: 1, events });
  fs.writeFileSync(file, json);
  return {
    events: events.length, withImage: events.filter(e => e.image).length, copiedImages: copied,
    missingImages: missing, file, bytes: Buffer.byteLength(json),
  };
}

// node community.mjs <root> <assets>
if (process.argv[1]?.endsWith('community.mjs') && process.argv.length === 4) {
  console.log(bundleCommunity(path.resolve(process.argv[2]), path.resolve(process.argv[3])));
}
