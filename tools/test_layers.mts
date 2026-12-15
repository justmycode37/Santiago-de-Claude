// Tests for Back (src/layer-rule.ts): the history entries the layers over the map get, that a close button leaves
// the history as Back does, Forward, reloads and links, and the addresses of the entries. The browser's history is
// played by a list of entries. And src/layers.ts's stack, not started (no history). Offline; exit code 1 on any
// failure.
//
//   node tools/test_layers.mts
import { addressOf, arrive, isMark, planHistory, sharedDepth } from '../src/layer-rule.ts';
import type { HistoryMark, LayerEntry } from '../src/layer-rule.ts';
import { LAYERS } from '../src/layers.ts';

let passed = 0, failed = 0;
const check = (ok: unknown, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

// ---------------------------------------------------------------- a page with a history, as src/layers.ts runs it

/** The browser: our entries (one tab), the one it is on, and what an entry pushed after going back left behind. */
class Page {
  entries: HistoryMark[] = [{ pos: 0, floor: 0, layers: [] }];
  i = 0;
  stack: LayerEntry[] = [];
  /** Kinds that open again from their entry (Forward, reload); the others cannot (a search, a popup). */
  reopenable = new Set(['home', 'plan', 'trip', 'settings', 'event', 'follow']);
  backs = 0;
  pushesAfterBack = 0;
  private wentBack = false;
  private n = 0;
  get at() { return this.entries[this.i]; }
  /** What src/layers.ts sync() does: the planned steps, all of them (the 'popstate' of a back arrives at once). */
  sync() {
    for (const op of planHistory(this.at, this.stack)) {
      if (op.op === 'back') { this.i -= op.n; this.backs++; this.wentBack = true; }
      else if (op.op === 'replace') this.entries[this.i] = op.mark;
      else {
        if (this.wentBack) this.pushesAfterBack++;
        this.entries.splice(this.i + 1);
        this.entries.push(op.mark);
        this.i++;
      }
    }
    this.wentBack = false;
  }
  open(k: string, d?: unknown) {
    const j = this.stack.findIndex((e) => e.k === k);
    if (j >= 0) this.stack[j] = { ...this.stack[j], d };
    else this.stack.push({ k, id: `${k}${++this.n}`, ...(d !== undefined ? { d } : {}) });
  }
  /** A close button (or the app closing it): it and what is above it. */
  close(k: string) { const j = this.stack.findIndex((e) => e.k === k); if (j >= 0) this.stack.splice(j); }
  /** Back (the button, the gesture): the browser goes to the entry before, the page follows (onPop()). */
  back(n = 1) { if (this.i - n < 0) return false; this.go(-n); return true; }
  forward(n = 1) { if (this.i + n >= this.entries.length) return false; this.go(n); return true; }
  private go(d: number) {
    const was = this.at;
    this.i += d;
    const a = arrive(this.stack, was, this.at);
    if (a.kind === 'stale') { this.i -= a.n; return; }
    if (a.kind === 'close') this.stack.splice(this.stack.length - a.close);
    if (a.kind === 'reopen') {
      for (const e of a.open) { if (!this.reopenable.has(e.k)) break; this.stack.push(e); }
    }
    this.sync();
  }
  /** A reload: the entry stays, the layers that can open again do. */
  reload() {
    const s = this.at.layers, kept: LayerEntry[] = [];
    for (const e of s) { if (!this.reopenable.has(e.k)) break; kept.push(e); }
    this.stack = kept;
    this.sync();
  }
  kinds() { return this.stack.map((e) => e.k).join(' '); }
  /** The history agrees with the screen, and every entry below is the one before it with a layer less. */
  consistent() {
    const ok = sharedDepth(this.at.layers, this.stack) === this.stack.length && this.at.layers.length === this.stack.length;
    let chain = true;
    for (let j = 1; j <= this.i; j++) {
      const a = this.entries[j - 1], b = this.entries[j];
      if (b.layers.length > b.floor && (b.layers.length !== a.layers.length + 1 || sharedDepth(a.layers, b.layers) !== a.layers.length)) chain = false;
    }
    return ok && chain;
  }
  history() { return this.entries.slice(0, this.i + 1).map((m) => m.layers.map((e) => e.k).join('+') || 'map').join(' | '); }
}
const run = (steps: (p: Page) => void) => { const p = new Page(); steps(p); return p; };
// every step followed by the sync src/layers.ts schedules after the task
const act = (p: Page, f: () => void) => { f(); p.sync(); };

console.log('one entry per layer, Back takes them off one at a time');
{
  const p = new Page();
  act(p, () => p.open('search'));
  check(p.history() === 'map | search', `the search has its entry: ${p.history()}`);
  act(p, () => { p.close('search'); p.open('plan'); });
  check(p.history() === 'map | plan', `picking a result: the search's entry becomes the journey's, no entry is added after going back: ${p.history()}`);
  check(p.backs === 0, 'without going back in the history');
  act(p, () => p.open('trip'));
  act(p, () => p.open('step', 2));
  act(p, () => p.open('step', 3));
  check(p.history() === 'map | plan | plan+trip | plan+trip+step', `another step: the same entry, rewritten: ${p.history()}`);
  check(p.at.layers[2].d === 3, 'it holds the step now shown');
  const order: string[] = [];
  while (p.stack.length) { p.back(); order.push(p.kinds() || 'map'); }
  check(order.join(' / ') === 'plan trip / plan / map', `Back: ${order.join(' / ')}`);
  check(p.i === 0 && !p.back(), 'with nothing open, Back leaves the page (no entry of ours before the first)');
}

console.log('phone sheets');
{
  const p = new Page();
  act(p, () => p.open('home', 'mid'));
  act(p, () => p.open('home', 'full'));
  act(p, () => p.open('menu'));
  act(p, () => p.open('views'));
  p.back();
  check(p.kinds() === 'home menu', 'Back closes the map chooser before its menu');
  p.back();
  check(p.kinds() === 'home' && p.stack[0].d === 'full', 'the home sheet keeps its height under the menu');
  p.back();
  check(p.i === 0 && !p.back(), 'one Back lowers home from either height, the next leaves');
  p.forward();
  check(p.kinds() === 'home' && p.stack[0].d === 'full', 'Forward restores the raised sheet');
  act(p, () => p.open('plan'));
  act(p, () => p.open('plan', 'Bern'));
  act(p, () => p.open('journey-sheet'));
  act(p, () => { p.close('journey-sheet'); p.open('trip'); });
  act(p, () => p.open('follow'));
  act(p, () => p.open('journey-sheet'));
  const order: string[] = [];
  while (p.back()) order.push(p.kinds() || 'map');
  check(order.join('/') === 'home plan trip follow/home plan trip/home plan/home/map',
    'lowering the sheet preserves guidance and leaves no old expansion or empty planner to dismiss');
}

console.log('a close button leaves the history as Back does');
{
  const opened = (p: Page) => { act(p, () => p.open('plan')); act(p, () => p.open('trip')); act(p, () => p.open('time')); };
  const a = run((p) => { opened(p); p.back(); });
  const b = run((p) => { opened(p); act(p, () => p.close('time')); });
  check(a.history() === b.history() && a.kinds() === b.kinds(), `the time picker: ${a.history()} = ${b.history()}`);
  const c = run((p) => { opened(p); p.back(3); });
  const d = run((p) => { opened(p); act(p, () => p.close('plan')); });
  check(c.history() === d.history() && d.kinds() === '', `the journey's ✕ with the time picker open over it: ${d.history()}`);
  check(d.pushesAfterBack === 0 && d.consistent(), 'nothing added, nothing left behind');
  // mixing: Back, then the ✕, then Back again
  const e = run((p) => { opened(p); p.back(); act(p, () => p.close('trip')); });
  check(e.kinds() === 'plan' && e.history() === 'map | plan' && e.consistent(), `Back then ✕: ${e.history()}`);
  check(e.back() && e.kinds() === '' && !e.back(), 'then Back closes the journey, and the next leaves');
}

console.log('a layer closed from inside closes the layers above it');
{
  const p = run((q) => { act(q, () => q.open('plan')); act(q, () => q.open('trip')); act(q, () => q.open('step', 1)); });
  act(p, () => p.close('trip'));
  check(p.kinds() === 'plan' && p.history() === 'map | plan', `the list again: ${p.history()}`);
  check(p.forward() === true && p.kinds() === 'plan trip', 'Forward opens the journey again…');
  check(p.forward() === false || p.kinds() === 'plan trip', '…but not the step on the map (it cannot be opened from its entry)');
  check(p.consistent(), 'and the history agrees');
}

console.log('Forward');
{
  const p = run((q) => { act(q, () => q.open('plan')); act(q, () => q.open('trip')); act(q, () => q.open('settings')); });
  p.back(); p.back();
  check(p.kinds() === 'plan', 'two Backs: the list');
  p.forward();
  check(p.kinds() === 'plan trip', 'Forward: the journey');
  p.forward();
  check(p.kinds() === 'plan trip settings', 'Forward: Settings');
  // Forward to an entry that cannot be opened again: the history goes back to where it was
  const s = run((q) => { act(q, () => q.open('plan')); act(q, () => q.open('search')); });
  s.back();
  s.forward();
  check(s.kinds() === 'plan' && s.i === 1 && s.consistent(), `Forward to a search: nothing reopens and the history stays on the journey (${s.history()})`);
  // Forward past an entry whose layers were replaced since: stale
  const t = run((q) => { act(q, () => q.open('plan', 'A')); act(q, () => q.open('settings')); });
  t.back(); t.back();
  act(t, () => t.open('event'));
  check(t.history() === 'map | event', `a new layer drops the entries Forward could go to: ${t.history()}`);
  const u = run((q) => { act(q, () => q.open('search')); act(q, () => { q.close('search'); q.open('popup'); }); });
  check(u.history() === 'map | popup', `swapped in place: ${u.history()}`);
}

console.log('reloads and links');
{
  const p = run((q) => { act(q, () => q.open('plan')); act(q, () => q.open('trip')); act(q, () => q.open('follow')); act(q, () => q.open('popup')); });
  p.reload();
  check(p.kinds() === 'plan trip follow' && p.history() === 'map | plan | plan+trip | plan+trip+follow', `a reload keeps the journey being followed; the popup's entry is gone back past: ${p.history()}`);
  check(p.back() && p.kinds() === 'plan trip', 'and Back still steps down from there');
  // a link: the map, then an entry for each layer it names
  const l = new Page();
  l.stack = [{ k: 'plan', id: 'p' }, { k: 'trip', id: 't' }];
  l.sync();
  check(l.history() === 'map | plan | plan+trip', `a shared journey: ${l.history()}`);
  check(l.back() && l.kinds() === 'plan' && l.back() && l.kinds() === '' && !l.back(), 'Back: the list, the map, then out');
  // an entry the page did not write (#settings typed in): its layers have no entries of their own
  const f = new Page();
  f.entries = [{ pos: 0, floor: 1, layers: [{ k: 'settings', id: 's' }] }];
  f.stack = f.entries[0].layers.slice();
  act(f, () => f.open('language'));
  act(f, () => f.close('language'));
  check(f.history() === 'settings', `a layer on it comes and goes: ${f.history()}`);
  act(f, () => f.close('settings'));
  check(f.history() === 'map' && f.i === 0, 'closing the one it opened with rewrites the entry (nothing to go back to)');
}

console.log('mixed sequences keep the history right');
{
  // a fixed mix of opens, ✕s, Backs and Forwards, many times over (a seeded shuffle)
  let seed = 7;
  const rnd = (n: number) => { seed = (seed * 1103515245 + 12345) % 2147483648; return seed % n; };
  const KINDS = ['search', 'plan', 'trip', 'step', 'popup', 'time', 'settings', 'event', 'follow'];
  let bad = 0, steps = 0;
  for (let r = 0; r < 200; r++) {
    const p = new Page();
    for (let s = 0; s < 25; s++) {
      steps++;
      const roll = rnd(10);
      if (roll < 4) act(p, () => p.open(KINDS[rnd(KINDS.length)], rnd(3)));
      else if (roll < 6 && p.stack.length) act(p, () => p.close(p.stack[rnd(p.stack.length)].k));
      else if (roll < 7 && p.stack.length > 1) act(p, () => { const k = p.stack[p.stack.length - 1].k; p.close(k); p.open(KINDS[rnd(KINDS.length)]); });
      else if (roll < 9) p.back();
      else if (roll < 10 && rnd(2)) p.forward();
      else p.reload();
      if (!p.consistent()) { bad++; break; }
    }
  }
  check(bad === 0, `the screen and the history agree after every step (${steps} steps, ${bad} runs went wrong)`);
}

console.log('the stack (src/layers.ts, not started: no history)');
{
  const shut: string[] = [];
  const L = (k: string) => LAYERS.kind(k, { close: () => { shut.push(k); } });
  const ski = L('t-ski'), mtb = L('t-mtb'), settings = L('t-settings');
  const order = () => ['t-ski', 't-mtb', 't-settings'].filter((k) => LAYERS.of(k).isOpen()).join(' ') + ' top ' + LAYERS.top();
  // a route gone under another (it gave way) asked for again: on top, so the other gives way in turn
  ski.open(); mtb.open();
  ski.out(); ski.open();
  check(LAYERS.top() === 't-ski' && mtb.isOpen() && shut.length === 0, `out() then open(): on top, the one over it still open (${order()})`);
  mtb.out(); ski.close();
  // an add-on switched off under Settings: only its own layer goes
  mtb.open(); settings.open();
  LAYERS.drop('t-mtb');
  check(!mtb.isOpen() && LAYERS.top() === 't-settings' && shut.join() === 't-ski,t-mtb', `drop(): Settings above it stays open (${order()}; closed: ${shut})`);
  settings.close();
  const p = run((q) => { act(q, () => q.open('mtb')); act(q, () => q.open('settings')); });
  act(p, () => p.stack.splice(0, 1));
  check(p.history() === 'map | settings' && p.consistent() && p.pushesAfterBack === 0, `and the history: ${p.history()}`);
}

console.log('marks and addresses');
{
  check(isMark({ pos: 3, floor: 0, layers: [{ k: 'plan', id: 'a' }] }) && !isMark({ pos: 0, floor: 2, layers: [] }) && !isMark(null) && !isMark({ onboardingDemo: true }),
    'an entry of ours is told from others');
  const ours = ['from', 'to', 't', 'arr', 'o', 'j', 'go'];
  const plan: LayerEntry = { k: 'plan', id: 'a', q: { to: 'Bern~46.94897,7.43913~st:8507000', t: '2026-11-29T14:30' } };
  check(addressOf('/Santiago-de-Claude/', '?dev&kante=http%3A%2F%2Flocalhost%3A8080&to=old', [plan, { k: 'settings', id: 'b', h: 'settings' }], ours)
    === '/Santiago-de-Claude/?dev&kante=http%3A%2F%2Flocalhost%3A8080&to=Bern~46.94897,7.43913~st:8507000&t=2026-11-29T14:30#settings',
  'the page\'s own parameters stay (?dev as a flag), ours are the layers\', the top hash wins');
  check(addressOf('/x/', '?to=a&j=b', [], ours) === '/x/', 'no layers: the plain page');
}

console.log(`\n${passed} passed, ${failed} failed`);
if (failed) process.exit(1);
