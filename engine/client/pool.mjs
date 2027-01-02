// One compiled module and one shared memory per engine. The engine worker is thread zero.
import * as program from './kante_client.js';

const workers = [];
export async function start(count, module) {
  if (!Number.isInteger(count) || count < 1 || count > 8) throw Error('Expected 1–8 threads');
  const { memory } = program.initSync({ module });
  const Worker = globalThis.Worker ?? (await import('node:worker_threads')).Worker;
  let timer;
  try {
    const ready = Array.from(
      { length: count - 1 },
      () =>
        new Promise((ok, fail) => {
          const worker = new Worker(new URL('./thread.mjs', import.meta.url), { type: 'module' });
          workers.push(worker);
          if (worker.once) {
            worker.once('error', fail);
            worker.once('message', () => {
              worker.unref();
              ok();
            });
          } else {
            worker.onerror = fail;
            worker.onmessage = ok;
          }
          worker.postMessage({ module, memory });
        }),
    );
    // Rayon waits synchronously for all threads. Start it only once every worker has loaded.
    const timeout = new Promise((_, fail) => {
      timer = setTimeout(() => fail(Error('WASM worker startup timed out')), 5000);
    });
    await Promise.race([Promise.all(ready), timeout]);
    program.start_pool(count);
    return { program, memory };
  } catch (e) {
    for (const worker of workers) worker.terminate();
    throw e;
  } finally {
    clearTimeout(timer);
  }
}
