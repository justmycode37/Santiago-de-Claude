// What may fail in the new look's 3D without taking the map with it: a chunk that is gone.
//   node --experimental-test-module-mocks apps/web/tests/test_look_layers.mts
import { LoadError, orWithout } from '../src/lazy.ts';
import { assert, deepEq, finish, group, testAsync } from './test-util.mts';

group('The new look without its part of the map');
await testAsync(
  'gone after an update, or kept as failed: it is said, and the plain map is there; without a connection it is asked for again',
  async () => {
    const said: string[] = [],
      say = (e: InstanceType<typeof LoadError>) => void said.push(e.failure),
      fails = (e: Error) => orWithout(Promise.reject(e), say).catch((x) => x);
    deepEq(
      [
        await fails(new LoadError('', 'updated')),
        await fails(new LoadError('', 'stuck')),
        await orWithout(Promise.resolve(7), say),
      ],
      [null, null, 7],
    );
    const [offline, other] = [new LoadError('', 'offline'), new Error('x')];
    assert((await fails(offline)) === offline && (await fails(other)) === other);
    deepEq(said, ['updated', 'stuck']);
  },
);

finish('look_layers');
