// The store (src/store.ts): keys read, written, removed and watched, here and from another tab, and storage that is
// missing or throws; and the settings as two tabs share them (src/settings-store.ts): a change made in one tab is
// taken over by the other setting by setting, so neither writes its old copy over the other's. Offline; exit code 1
// on any failure.
//
//   node tools/test_store.mts
import { changedElsewhere, defineKey, flagKey, jsonKey, resetKeys, storedList, textKey, useBackend, type Backend } from '../src/store.ts';
import { DEFAULTS, SETTINGS_KEY, settingsCopy } from '../src/settings-store.ts';

let passed = 0, failed = 0;
const check = (ok: unknown, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

class MemoryStorage implements Backend {
  data = new Map<string, string>();
  getItem(k: string) { return this.data.has(k) ? this.data.get(k)! : null; }
  setItem(k: string, v: string) { this.data.set(k, String(v)); }
  removeItem(k: string) { this.data.delete(k); }
}
const throwing: Backend = { getItem() { throw new Error('blocked'); }, setItem() { throw new Error('blocked'); }, removeItem() { throw new Error('blocked'); } };

console.log('keys');
{
  const s = new MemoryStorage();
  useBackend(s);
  const flag = flagKey('t-flag');
  check(flag.get() === false && flag.set(true) && s.getItem('t-flag') === '1' && flag.get() === true, 'a switch is kept as "1"');
  check(flag.set(false) && s.getItem('t-flag') === null, 'and off removes it');
  const text = textKey('t-text');
  check(text.get() === null && text.set('abc') && text.get() === 'abc' && text.remove() && text.get() === null, 'text, kept as it is');
  const json = jsonKey<{ n: number } | null>('t-json', { clean: (v) => (v && typeof (v as { n?: unknown }).n === 'number' ? v as { n: number } : undefined), default: () => null, empty: (v) => !v });
  s.setItem('t-json', '{not json');
  check(json.get() === null, 'not JSON: the default');
  s.setItem('t-json', '{"n":"x"}');
  check(json.get() === null, 'not valid: the default');
  check(json.set({ n: 2 }) && s.getItem('t-json') === '{"n":2}' && json.get()!.n === 2, 'JSON, written as it was before');
  check(json.set(null) && s.getItem('t-json') === null, 'an empty value is not kept');
  // Node 26 has a sessionStorage of its own: take it away, as older Node and a browser that blocks it have none
  const nodeSession = Object.getOwnPropertyDescriptor(globalThis, 'sessionStorage');
  delete (globalThis as { sessionStorage?: Storage }).sessionStorage;
  const session = textKey('t-session', { area: 'session' });
  check(!session.set('x') && session.get() === null, 'no sessionStorage: false, the default');
  if (nodeSession) Object.defineProperty(globalThis, 'sessionStorage', nodeSession);
  const list = storedList<number>('t-list', (v) => (typeof v === 'number' ? v : null));
  s.setItem('t-list', JSON.stringify({ v: 1, items: [1, 'two', 3] }));
  check(list.get().join() === '1,3', 'a list: what is wrong in it is left out');
  check(list.set([4]) && s.getItem('t-list') === '{"v":1,"items":[4]}' && list.set([]) && s.getItem('t-list') === null, 'kept as { v: 1, items }, and not at all when empty');
  const reset = textKey('t-reset', { resets: true });
  reset.set('dark'); text.set('stays');
  resetKeys();
  check(reset.get() === null && text.get() === 'stays', 'Reset all settings removes only the keys that reset');
}

console.log('watching');
{
  useBackend(new MemoryStorage());
  const key = textKey('t-watch'), other = textKey('t-other');
  const heard: string[] = [];
  const stop = key.onChange((elsewhere) => heard.push(elsewhere ? 'there' : 'here'));
  key.set('a');
  other.set('b');
  changedElsewhere('t-watch');
  changedElsewhere('t-other');
  changedElsewhere(null); // another tab cleared the storage
  check(heard.join() === 'here,there,there', `a change here, one from another tab, and a clear: ${heard.join()}`);
  stop();
  key.set('c');
  check(heard.length === 3, 'stopped: not told any more');
  const broken = key.onChange(() => { throw new Error('a listener that throws'); });
  let after = false;
  const fine = key.onChange(() => { after = true; });
  const error = console.error;
  console.error = () => {};
  key.set('d');
  console.error = error;
  check(after, 'a listener that throws does not stop the others');
  broken(); fine();
}

console.log('storage missing or throwing');
for (const [what, b] of [['none', null], ['throwing', throwing]] as const) {
  useBackend(b);
  const key = defineKey<number>('t-n', { parse: Number, serialize: String, default: () => 7 });
  let heard = 0;
  key.onChange(() => heard++);
  check(key.get() === 7 && !key.set(1) && !key.remove() && heard === 0, `${what}: the default, false, nothing thrown, nobody told`);
}
useBackend(undefined);
Object.defineProperty(globalThis, 'localStorage', { configurable: true, get() { throw new Error('SecurityError'); } });
check(textKey('t-x').get() === null && !textKey('t-x').set('y'), 'a localStorage getter that throws (sandboxed frame)');
delete (globalThis as { localStorage?: unknown }).localStorage;

console.log('settings in two tabs');
{
  const s = new MemoryStorage();
  useBackend(s);
  const one = settingsCopy(), two = settingsCopy(); // two tabs, opened on the defaults
  one.pull(); one.set({ walkKmh: 5.5 }); // tab one: Brisk
  two.pull(); two.set({ wheelchair: true }); // tab two, before it heard of that: wheelchair
  const saved = SETTINGS_KEY.get();
  check(saved.walkKmh === 5.5 && saved.wheelchair, 'both changes are kept: tab two did not write its old speed back');
  const got = one.pull(); // the 'storage' event of tab two's save
  check(got !== null && Object.keys(got.patch).join() === 'wheelchair' && got.before.wheelchair === false && one.get().wheelchair,
    'tab one takes over only the setting tab two changed');
  check(two.get().walkKmh === 5.5, 'and tab two has tab one\'s speed');
  check(one.pull() === null, 'nothing more to take over');
  one.set({ modes: ['train', 'bus'], mapHidden: [] });
  const back = two.pull();
  check(back !== null && JSON.stringify(two.get().modes) === '["train","bus"]' && two.get().mapHidden.length === 0, 'lists (transport types, map groups) too');
  check(JSON.parse(s.getItem('app-settings')!).walkChanges === true, 'saved as before, with walkChanges');

  // a setting this tab changed but could not save stays as it is here, while the others are taken over
  useBackend(throwing);
  two.set({ autoSpeed: true });
  useBackend(s);
  one.set({ maxWalkMin: 30 });
  const mixed = two.pull();
  check(mixed !== null && two.get().maxWalkMin === 30 && two.get().autoSpeed === true, 'an unsaved change here stays; the other tab\'s is taken');
}

console.log('settings kept by an older version');
{
  const s = new MemoryStorage();
  useBackend(s);
  s.setItem('event-preferences', JSON.stringify(['women', 'free-food']));
  const old = settingsCopy().get();
  check(old.women && old.freeFood && !old.newcomer, 'the old event preferences are carried over');
  s.setItem('app-settings', JSON.stringify({ extraChangeMin: 2, walkKmh: 5 }));
  const before = settingsCopy().get();
  check(before.extraChangeMin === 0 && before.walkKmh === 4.7 && !before.women, 'the old two minutes at a change go, a speed snaps to a stop');
  check(before.alternativeSettings === false, 'updating keeps the original map menu');
  settingsCopy().set({ alternativeSettings: true });
  const after = settingsCopy().get();
  check(after.alternativeSettings && after.walkKmh === before.walkKmh, 'the bottom bar persists alongside existing settings');
  s.setItem('app-settings', '{not json');
  check(JSON.stringify(settingsCopy().get()) === JSON.stringify(DEFAULTS), 'unreadable: the defaults');
}

console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
