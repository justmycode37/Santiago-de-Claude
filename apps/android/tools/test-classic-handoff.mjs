// Checks that the fragments the native app hands to the classic map (compat/ClassicHandoff.kt, the cases its JUnit
// test checks too) are read by the web app as meant. The place pin goes through the web's own parser
// (apps/web/src/shared-journey.ts, loaded with Node's type stripping); the add-on and board readers sit inside
// modules that start the map, so their address patterns are checked in the source (a change there fails here) and
// applied to the fragments. Run: node apps/android/tools/test-classic-handoff.mjs
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '../../..');
const src = (p) => readFileSync(resolve(root, p), 'utf8');
const { cases } = JSON.parse(
  src('apps/android/app/src/test/kotlin/app/omniroute/santiago/compat/classic-handoff-cases.json'),
);
const { sharedIn, sharedPlace } = await import(pathToFileURL(resolve(root, 'apps/web/src/shared-journey.ts')).href);

/** The source has this text: the reader the test applies below is still the web's. */
function has(file, text) {
  assert.ok(src(file).includes(text), `${file} no longer has ${text}: update ClassicHandoff.kt and this test`);
}
has('apps/web/src/extensions/hiking/index.ts', "if (url.hash === '#hikes') return");
has('apps/web/src/extensions/hiking/index.ts', "hashId(url, '#hike/')");
has('apps/web/src/extensions/runtime.ts', "links: ['#hikes', '#hike/']");
has('apps/web/src/extensions/events/index.ts', "hashId(url, '#event/')");
has('apps/web/src/extensions/runtime.ts', "links: ['#event/']");
has('apps/web/src/app/platforms.ts', '/^#go=board&id=(\\d{7})$/.exec(hash)');
has('apps/web/src/settings.ts', "url.hash === '#settings' || url.hash.startsWith('#settings/')");
has('apps/web/src/settings.ts', "'#settings/addons': 'addons'");
has('apps/web/src/app-boot.ts', 'sharedIn(h, url.search)');
// the start path is the local page's address (WebActivity.appLink): the fragment as it is, after the site's '#'
has(
  'apps/android/app/src/main/java/app/omniroute/santiago/WebActivity.java',
  'return frag == null || frag.isEmpty() ? LOCAL : LOCAL + "#" + frag;',
);

// What the browser gives the page for https://localhost/<fragment>
const hashOf = (fragment) => new URL('https://localhost/' + fragment).hash;
const SAFE = /^#[A-Za-z0-9\-_.~%=&/]*$/; // (no quote, space, '<' or second '#': inert as a start path and as data)

let n = 0;
for (const c of cases) {
  const hash = hashOf(c.fragment);
  assert.equal(hash, c.fragment, `${c.fragment} is not kept as it is`);
  assert.match(c.fragment, SAFE, `${c.fragment} has characters that should be encoded`);
  switch (c.kind) {
    case 'hikes':
      assert.equal(hash, '#hikes');
      break;
    case 'hike': {
      const m = hash.match(/^#hike\/(.+)$/);
      assert.ok(m, hash);
      assert.equal(decodeURIComponent(m[1]), c.id);
      break;
    }
    case 'event': {
      const m = hash.match(/^#event\/(.+)$/);
      assert.ok(m, hash);
      assert.equal(decodeURIComponent(m[1]), c.id);
      break;
    }
    case 'board':
      assert.equal(/^#go=board&id=(\d{7})$/.exec(hash)?.[1], c.uic);
      break;
    case 'settings':
      assert.equal(hash, '#settings');
      break;
    case 'addons':
      assert.equal(hash, '#settings/addons');
      break;
    case 'destination': {
      const shared = sharedIn(hash, '');
      assert.ok(shared, hash);
      assert.equal(shared.title, c.expectName ?? null, 'the label is decoded as it was given');
      assert.equal(shared.url, null);
      const place = sharedPlace(shared);
      assert.ok(place && place.at, `${hash}: no point`);
      assert.ok(Math.abs(place.at[0] - c.lon) < 1e-6 && Math.abs(place.at[1] - c.lat) < 1e-6, `${hash}: ${place.at}`);
      if (c.pinName) assert.equal(place.name, c.pinName);
      break;
    }
    default:
      assert.fail('unknown kind ' + c.kind);
  }
  n++;
}
console.log(`classic handoff: ${n} fragments read by the web as meant`);
