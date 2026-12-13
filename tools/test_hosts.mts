// Every web host the app's own code names, sorted into what the phone contacts and what is only a link or a name.
// A host that is on neither list fails: a new outside service is a decision (docs/external-services.md), not
// something that creeps in with a feature. Removing a service: delete its row here too.
//
//   node tools/test_hosts.mts
//
// Read: src/**/*.ts (but src/gen/, generated from the engine's proto, whose comments cite specs) and the pages
// (*.html at the root). Not seen here, so listed by hand in docs/external-services.md: hosts named by data the app
// loads, the map style (wmts.geo.admin.ch for the satellite view) and Scan's stop photos (stop-images/).
// Every host the phone contacts is also named to the user, in Settings → Privacy (index.html, #privacyPage).
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = path.dirname(path.dirname(fileURLToPath(import.meta.url)));

/** Hosts the phone sends requests to, and why. */
const CONTACTED: Record<string, string> = {
  'kante.omniroute.app': 'the Kante engine (ours)',
  'vectortiles.geo.admin.ch': 'swisstopo base map: style, tiles, fonts, icons',
  'tiles.mapterhorn.com': 'terrain for the tilted map',
  '3d.geo.admin.ch': 'swisstopo swissBUILDINGS3D: the buildings in 3D on the tilted map',
  'translate.googleapis.com': 'page translation',
  'upload.wikimedia.org': 'Commons photos (places, Scan)',
  'commons.wikimedia.org': "a place's Commons photo by its file name (Special:FilePath, which forwards to upload.wikimedia.org)",
  'unpkg.com': 'in the pages only as addresses the build rewrites to the site (scripts/build.mts checkNoCdn)',
  // fallbacks while the live engine does not list the feature (docs/external-services.md, "Order of work")
  'routing.openstreetmap.de': 'OSRM foot, until the engine lists walks-abroad',
  'photon.komoot.io': 'place search and pin labels, until the engine lists search-tags / reverse-poi',
  'api.openstreetmap.org': "a place's details, until the engine lists search-tags",
  'www.wikidata.org': "a place's picture, until the engine lists search-pictures",
  'api3.geo.admin.ch': 'swisstopo search, until the engine lists search-names / search-register; the hiking add-on\'s routes and height profiles',
  'wmts.geo.admin.ch': 'the hiking add-on: the map of signed hiking routes (also the satellite view, through the map style)',
  'transport.opendata.ch': 'fares, and formations the engine has none of',
  'liftradar.eu': 'ski lifts open or closed (infosnow), with the ski add-on\'s Lift busyness switch on',
};

/** Hosts named only as links the user may open, credits, licences or XML namespaces: never fetched by the app. */
const NAMED = new Set([
  'www.w3.org', 'www.openstreetmap.org', 'www.swisstopo.admin.ch', 'mapterhorn.com',
  'creativecommons.org', 'api.panoramax.xyz', 'www.mapillary.com', 'github.com',
  // operators and agencies the station and accessibility notes cite
  'www.sbb.ch', 'www.stadt-zuerich.ch', 'www.stadlerrail.com', 'www.bvb.ch', 'www.bernmobil.ch', 'sbv-fsa.ch',
  'www.vd.ch', 'www.tpg.ch', 'www.t-l.ch', 'www.speakout-zueri.ch', 'www.sob.ch', 'www.blt.ch', 'gz-zh.ch', 'aoz.ch',
]);

function files(dir: string, out: string[] = []): string[] {
  for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
    const p = path.join(dir, e.name);
    if (e.isDirectory()) { if (p !== path.join(ROOT, 'src', 'gen')) files(p, out); }
    else if (/\.(ts|mts)$/.test(e.name)) out.push(p);
  }
  return out;
}
const sources = [...files(path.join(ROOT, 'src')), ...fs.readdirSync(ROOT).filter((f) => f.endsWith('.html')).map((f) => path.join(ROOT, f))];

const found = new Map<string, string>(); // host → first file naming it
for (const f of sources) {
  for (const m of fs.readFileSync(f, 'utf8').matchAll(/https?:\/\/([a-z0-9.-]+\.[a-z]{2,})/gi)) {
    const host = m[1].toLowerCase();
    if (!found.has(host)) found.set(host, path.relative(ROOT, f));
  }
}

let failed = 0;
for (const [host, file] of [...found].sort()) {
  if (host in CONTACTED || NAMED.has(host)) continue;
  failed++;
  console.log(`  FAIL  ${host} (${file}) is on neither list: a new outside service? See docs/external-services.md`);
}
for (const host of [...Object.keys(CONTACTED), ...NAMED]) {
  if (found.has(host)) continue;
  failed++;
  console.log(`  FAIL  ${host} is listed but no longer named: take it off the list (and docs/external-services.md)`);
}
// Settings → Privacy tells the user of every host contacted (and of the satellite pictures' host, which only the map
// style names); unpkg.com is not one: the build rewrites it to the site
const privacy = (fs.readFileSync(path.join(ROOT, 'index.html'), 'utf8').match(/<div class="lang-page" id="privacyPage"[\s\S]*?(?=<div class="lang-page"|<\/section>)/) || [''])[0]
  .replace(/<!--[\s\S]*?-->/g, ''); // (to the next page; a comment tells the user nothing)
for (const host of [...Object.keys(CONTACTED).filter((h) => h !== 'unpkg.com'), 'wmts.geo.admin.ch']) {
  if (privacy.includes(host)) continue;
  failed++;
  console.log(`  FAIL  ${host} is contacted but Settings → Privacy does not name it (index.html, #privacyPage)`);
}
console.log(`${found.size} hosts named, ${Object.keys(CONTACTED).length} contacted; ${failed ? `${failed} failed` : 'all listed, and named in Settings → Privacy'}`);
if (failed) process.exit(1);
