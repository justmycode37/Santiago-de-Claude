#!/usr/bin/env node
// Converts the web app's event datasets (data/events/bern-events.js, data/events/community-programmes.js, data/events/swiss-workshops.js and the
// hand-written listings of apps/web/src/extensions/events/index.ts) into one JSON array the iOS app bundles:
//   apps/ios/Santiago/Resources/Data/Events/community-events.json
// Every row is one event on one date (series are flattened as the web app does). Run from anywhere:
//   node apps/ios/scripts/build-events-json.mjs
import { readFileSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import vm from 'node:vm';

const root = join(dirname(fileURLToPath(import.meta.url)), '..', '..', '..');
const read = (p) => readFileSync(join(root, p), 'utf8');

// The data files are plain scripts that put their arrays on `window`.
const window = {};
const ctx = vm.createContext({ window });
for (const f of ['data/events/swiss-workshops.js', 'data/events/bern-events.js', 'data/events/community-programmes.js'])
  vm.runInContext(read(f), ctx, { filename: f });

// The listings written by hand at the top of the add-on: `const listings: EventListing[] = [ … ];`
const src = read('apps/web/src/extensions/events/index.ts');
const start = src.indexOf('const listings: EventListing[] = [');
const open = src.indexOf('[', start + 'const listings: EventListing[] ='.length - 1);
const end = src.indexOf('\n];', open);
if (start < 0 || end < 0)
  throw new Error('the listings are no longer where they were in apps/web/src/extensions/events/index.ts');
// (each is written `ev(id, cat, title, coordinates, …)`)
const ev = (id, cat, title, coordinates, city, venue, when, cost, attendance, about, audience, tags, url, through) => ({
  id,
  cat,
  title,
  coordinates,
  city,
  venue,
  when,
  cost,
  attendance,
  about,
  audience,
  tags,
  url,
  through,
});
const listings = vm.runInNewContext(src.slice(open, end + 2), { ev });

const series = (window.SWISS_EVENT_SERIES || []).flatMap(({ sessions, ...s }) => sessions.map((x) => ({ ...s, ...x })));
const all = [
  ...listings,
  ...(window.SWISS_WORKSHOPS || []),
  ...(window.COMMUNITY_PROGRAMMES || []),
  ...(window.BERN_EVENTS || []),
  ...series,
];

// The organisers whose pictures the app may show: the host of `imageSource` ("www." left out). An event of any other has none.
// To add one, get the organiser's written permission and write the line `'example.ch', // who allowed it, when, what credit they ask for`.
const PERMITTED_PICTURES = new Set([]);
const mayShow = (e) =>
  !!e.image && !!e.imageSource && PERMITTED_PICTURES.has(new URL(e.imageSource).hostname.replace(/^www\./, ''));

const seen = new Set();
const rows = [];
for (const e of all) {
  if (seen.has(e.id)) continue;
  seen.add(e.id);
  const [lon, lat] = e.coordinates;
  rows.push({
    id: e.id,
    cat: e.cat,
    title: e.title,
    lat,
    lon,
    city: e.city,
    venue: e.venue,
    when: e.when,
    ...(e.through ? { through: e.through } : {}),
    cost: e.cost || 'Check fees with the organizer',
    attendance: e.attendance || 'Contact the organizer for registration details',
    about: e.about,
    audience: e.audience,
    tags: e.tags || [],
    url: e.url,
    ...(mayShow(e) ? { image: e.image } : {}),
    ...(e.areaOnly ? { areaOnly: true } : {}),
  });
}
const out = join(root, 'apps/ios/Santiago/Resources/Data/Events/community-events.json');
writeFileSync(out, JSON.stringify(rows));
console.log(`${rows.length} events, ${rows.filter((r) => r.image).length} with a picture → ${out}`);
