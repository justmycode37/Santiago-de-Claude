// The engine in a browser's worker (or in node): loads what a question needs, and asks again until nothing is missing.

const STATIC = 6; // files loaded at once
const ROUNDS = 40;

/**
 * file(name): the bytes of a file of the release, or null if there is none. live(name, etag): of the server's live
 * files. Both reject when they cannot be had.
 */
export async function open({ Kante, file, live, base }) {
  const kante = new Kante(base ?? (await file('base')));
  let turn = Promise.resolve();
  const stats = { asked: 0, rounds: 0, files: 0, bytes: 0 };

  async function fetchAll(names, signal) {
    const queue = [...names];
    const out = [];
    await Promise.all(Array.from({ length: STATIC }, async () => {
      for (let name; (name = queue.pop()); ) {
        signal?.throwIfAborted();
        const ofServer = name.startsWith('live/') || name.startsWith('occupancy/');
        // Without the server's forecast there simply is none; without a piece of the map there is no answer.
        const data = ofServer ? await live(name).catch(() => null) : await file(name);
        if (!ofServer && !data) throw new Error(`${name} is missing`);
        stats.files++;
        stats.bytes += data?.length ?? 0;
        out.push([name, data]);
      }
    }));
    return out;
  }

  async function one(method, request, signal) {
    const t = { method, engine: 0, load: 0, rounds: 0, files: 0 };
    stats.asked++;
    try {
      for (let round = 0; round < ROUNDS; round++) {
        signal?.throwIfAborted();
        const t0 = performance.now();
        const r = kante.ask(method, request);
        const { done, wants, code, message } = r;
        r.free();
        t.engine += performance.now() - t0;
        t.rounds++;
        stats.rounds++;
        if (done) return { done, t };
        if (code) return { code, message, t };
        if (wants.includes('server')) return { elsewhere: true, t };
        const t1 = performance.now();
        t.files += wants.length;
        for (const [name, data] of await fetchAll(wants, signal)) kante.add(name, data ?? undefined);
        t.load += performance.now() - t1;
      }
      throw new Error('too many rounds');
    } catch (e) {
      kante.giveUp();
      throw e;
    }
  }

  return {
    stats, feed: kante.feed(), trips: kante.trips(),
    /** Live data from the server; null: from here on the timetable alone. */
    setLive: data => (turn = turn.catch(() => {}).then(() => kante.live(data ?? undefined))),
    /** One question at a time: the engine has one set of loaded pieces. */
    ask(method, request, signal) {
      const mine = turn.catch(() => {}).then(() => one(method, request, signal));
      turn = mine;
      return mine;
    },
  };
}
