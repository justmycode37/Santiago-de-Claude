// What the pages of Classic find in APP_CONFIG: the app's scripts run in the order index.html loads them. After
// `npm run assets` in apps/android/; with an engine's address also "Santiago Test"'s, after :app:ownEngineConfig.
// Run: node apps/android/tools/test-classic-config.mjs [https://host:port]
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const built = (p) => readFileSync(new URL('../app/build/' + p, import.meta.url), 'utf8');
function config(file) {
  const page = {
    navigator: { share() {}, wakeLock: {} },
    document: { addEventListener() {}, documentElement: {}, querySelectorAll: () => [] },
    addEventListener() {},
  };
  page.window = page;
  try {
    vm.runInNewContext(built('santiagoAssets/public/android-bridge.js'), page);
  } catch {
    /* only what it does to APP_CONFIG counts */
  }
  vm.runInNewContext(built(file), page);
  return { ...page.APP_CONFIG };
}
const app = { appUrl: 'https://justmycode37.github.io/Santiago-de-Claude/', kanteInBrowser: false };
assert.deepEqual(config('santiagoAssets/public/config.js'), app);
const engine = process.argv[2];
if (engine) assert.deepEqual(config('santiagoOwnAssets/public/config.js'), { ...app, kanteUrl: engine });
console.log('classic config: ' + (engine ? 'the app and Santiago Test' : 'the app'));
