// What the phone feels (src/motion.ts): told of in pieces, by the clock of the fixes, only while somebody asks, and never with a question for a permission.
//   node --experimental-test-module-mocks apps/web/tests/test_motion.mts
import { SRC_URL, eq, finish, group, loadMod, near, test } from './test-util.mts';

const page = new EventTarget(),
  g = globalThis as Record<string, unknown>;
let on = 0,
  asked = 0;
Object.assign(g, {
  document: { hidden: false },
  DeviceMotionEvent: { requestPermission: async () => (asked++, 'granted') },
  addEventListener: (type: string, fn: (e: Event) => void) => (on++, page.addEventListener(type, fn)),
  removeEventListener: (type: string, fn: (e: Event) => void) => (on--, page.removeEventListener(type, fn)),
});
const { onMotion } = await loadMod('motion.ts', SRC_URL);
type Felt = { t: number; x: number; y: number; z: number };
let now = 5000;
performance.now = () => now;
Date.now = () => 1_767_000_000_000 + now;
/** So many events, 20 ms from one to the next, each told of 30 ms late. */
function shake(n: number, g: object | null = { x: 1, y: 2, z: 9 }) {
  for (let k = 0; k < n; k++) {
    now += 20;
    const e = new Event('devicemotion');
    Object.defineProperties(e, { timeStamp: { value: now - 30 }, accelerationIncludingGravity: { value: g } });
    page.dispatchEvent(e);
  }
}

group('What the phone feels');
test('it comes in pieces, with the time at which it was felt', () => {
  const told: Felt[][] = [],
    stop = onMotion((felt: Felt[]) => told.push(felt));
  shake(50);
  eq([told.length, on, asked], [2, 1, 0]);
  near(told[0][0].t, 1_767_000_004.99, 1e-3);
  near(told[1].at(-1)!.t - told[0][0].t, (told.flat().length - 1) * 0.02, 1e-3, 'none is missing');
  eq({ ...told[0][0], t: 0 }, { t: 0, x: 1, y: 2, z: 9 });
  stop();
  stop();
  shake(50);
  eq([told.length, on], [2, 0], 'nobody listens any more');
});
test('one listener is enough for all, until the last one goes', () => {
  const told = [0, 0],
    stops = told.map((_, k) => onMotion(() => told[k]++));
  eq(on, 1);
  shake(25);
  stops[0]();
  eq(on, 1);
  shake(25);
  eq([told[0], told[1] > told[0]], [1, true]);
  stops[1]();
  eq(on, 0);
});
test('a page out of sight, and a browser that says nothing, tell of nothing', () => {
  let told = 0;
  const stop = onMotion(() => told++);
  (g.document as { hidden: boolean }).hidden = true;
  shake(50);
  (g.document as { hidden: boolean }).hidden = false;
  shake(50, null);
  shake(50, { x: null, y: null, z: null });
  eq([told, asked], [0, 0]);
  stop();
});
finish('motion');
