// The trackpad on the new look's map (apps/web/src/app/map13-turn.ts): sideways turns, up and down zooms, and one movement does one of the two.
//   node --experimental-test-module-mocks apps/web/tests/test_look_turn.mts
import { TURN, start, swipes } from '../src/app/map13-turn.ts';
import { assert, deepEq, eq, finish, group, test } from './test-util.mts';

let now = 1000;
const wheel = (deltaX: number, deltaY: number, more: object = {}) => ({
  deltaX,
  deltaY,
  deltaMode: 0,
  ctrlKey: false,
  metaKey: false,
  timeStamp: (now += 16),
  ...more,
});
const rest = () => {
  now += 400;
};

group('What a movement of the fingers is for');
test('sideways turns: the near side of the map goes with the fingers', () => {
  const of = swipes();
  deepEq([of(wheel(20, 1)), of(wheel(-8, 0))], [-20 * TURN, 8 * TURN]);
});
test("up and down is left to the zoom, a mouse's wheel and two fingers apart as well", () => {
  const of = swipes();
  eq(of(wheel(1, 20)), null);
  rest();
  eq(of(wheel(0, 3, { deltaMode: 1 })), null, 'lines, not pixels');
  eq(of(wheel(30, 2, { ctrlKey: true })), null, 'apart');
});
test('one movement does one of the two, however crooked the hand', () => {
  const of = swipes();
  of(wheel(20, 2));
  assert(of(wheel(6, 9)) !== null, 'still turns');
  rest();
  of(wheel(2, 20));
  eq(of(wheel(9, 6)), null, 'still zooms');
  rest();
  assert(of(wheel(9, 6)) !== null, 'after a rest it is a new one');
});
test('a clear change of direction counts at once, while the movement before runs out', () => {
  const of = swipes();
  of(wheel(1, 30));
  assert(of(wheel(30, 2)) !== null);
  eq(of(wheel(2, 30)), null);
});

group('On the map');
test('it turns by what the fingers did, also when the next bit comes before the last is done; nothing else gets the movement', () => {
  const asked: { bearing: number; duration: number }[] = [],
    seen: string[] = [];
  let hear: (e: object) => void = () => {},
    how: object = {};
  start(
    {
      getCanvasContainer: () =>
        ({
          addEventListener: (_: string, fn: typeof hear, o: object) => {
            [hear, how] = [fn, o];
          },
        }) as never,
      getBearing: () => 10,
      easeTo: (o) => asked.push(o as never),
    },
    () => false,
  );
  const e = (x: number, y: number) => ({
    ...wheel(x, y),
    preventDefault: () => seen.push('prevent'),
    stopPropagation: () => seen.push('stop'),
  });
  deepEq(how, { capture: true, passive: false });
  hear(e(20, 0));
  hear(e(20, 0));
  deepEq(
    asked.map((a) => a.bearing),
    [10 - 20 * TURN, 10 - 40 * TURN],
  );
  deepEq(seen, ['prevent', 'stop', 'prevent', 'stop']);
  rest();
  hear(e(0, 20));
  eq(asked.length, 2);
  eq(seen.length, 4, 'the zoom hears of its own');
});
finish('look_turn');
