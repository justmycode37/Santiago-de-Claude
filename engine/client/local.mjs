// The browser's engine in node, behind the same client as a server: for tests.
import { create, fromBinary, toBinary } from '@bufbuild/protobuf';
import { Code, ConnectError } from '@connectrpc/connect';
import { readFile } from 'node:fs/promises';
import { resolve } from 'node:path';
import { setTimeout as rest } from 'node:timers/promises';
import { pathToFileURL } from 'node:url';
import { runEngine } from '../../apps/web/src/local-engine.ts';

/** `files`: a folder with a release's; `wasm`: one with the program; `live`: the URL of the server it has live data of, or a folder with what was there under /live/ (`now`: its clock then). */
export async function open(files, wasm, live, now = 0) {
  const program = await import(pathToFileURL(resolve(wasm, 'kante_client.js'))),
    { memory } = await program.default({ module_or_path: await readFile(resolve(wasm, 'kante_client_bg.wasm')) });
  const waiting = new Map(),
    stats = { files: 0, bytes: 0, engineMs: 0 };
  let ids = 0,
    skew = 0,
    isOpen,
    failed;
  const opened = new Promise((ok, no) => ([isOpen, failed] = [ok, no]));
  const read = (path) =>
    readFile(path).then(
      (data) => ({ status: 200, data, date: now }),
      () => ({ status: 404 }),
    );
  const get = async (path) => {
    let got;
    if (path.startsWith('client/')) got = await read(resolve(files, path.slice(7)));
    else if (!live?.startsWith('http')) got = live ? await read(resolve(live, path.slice(5))) : { status: 404 };
    else {
      const r = await fetch(`${live}/${path}`);
      const date = Date.parse(r.headers.get('date') ?? '') / 1000 || 0;
      got = { status: r.status, data: new Uint8Array(await r.arrayBuffer()), date };
    }
    [stats.files, stats.bytes] = [stats.files + 1, stats.bytes + (got.data?.length ?? 0)];
    return got;
  };
  const told = ({ kind, id, text, code, data }) => {
    if (kind === 'open') isOpen();
    else if (kind === 'closed') failed(new Error('not open'));
    else if (kind === 'log') console.log(text);
    else if (waiting.has(id) && kind !== 'began') {
      waiting.get(id)(
        kind === 'done' ? { done: data } : kind === 'refused' ? { code, message: text } : { [kind]: true },
      );
      waiting.delete(id);
    }
  };
  const session = new program.Session(undefined, false, 0),
    next = session.next.bind(session),
    clock = () => Math.round(performance.now() + skew);
  session.next = (t) => {
    const t0 = performance.now(),
      task = next(t);
    stats.engineMs += performance.now() - t0;
    return task;
  };
  const crashed = (e) => {
    throw e;
  };
  const engine = runEngine(session, { get, told, crashed, clock });
  engine.say(() => session.front(true, clock()));
  await opened;
  return {
    stats,
    mb: () => Math.round(memory.buffer.byteLength / 1e6),
    ask: (method, request) =>
      new Promise((ok) => {
        waiting.set(++ids, ok);
        engine.say(() => session.ask(ids, method, request, !live, clock()));
      }),
    /** So long nobody asks. (Before and after it is given the time to do what there is to do.) */
    pause: async (ms) => {
      await rest(20);
      skew += ms;
      engine.say(() => {});
      await rest(20);
    },
    close: engine.close,
  };
}

export async function local(files, wasm, url) {
  const t0 = performance.now(),
    engine = await open(files, wasm, url);
  console.log(`engine ready in ${(performance.now() - t0).toFixed(0)} ms, ${engine.mb()} MB`);
  let plans = false;
  process.on('exit', () => console.log(`  ${JSON.stringify(engine.stats)}, ${engine.mb()} MB`));
  return {
    async unary(method, _signal, _timeout, _header, input) {
      const request = toBinary(method.input, create(method.input, input));
      // (as the app does; every other time, for both ways to be compared)
      if (method.name === 'Plan' && (plans = !plans)) await engine.ask('Prepare', request);
      const r = ['Plan', 'PlanWalk', 'Reach', 'Departures', 'GetTrip', 'Reverse', 'Search'].includes(method.name)
        ? await engine.ask(method.name, request)
        : { servers: true };
      if (r.servers) throw new ConnectError('for the server', Code.Unimplemented);
      if (r.code) throw new ConnectError(r.message, Code[r.code]);
      if (!r.done) throw new ConnectError(JSON.stringify(r), Code.Unavailable);
      return {
        stream: false,
        service: method.parent,
        method,
        header: new Headers(),
        trailer: new Headers(),
        message: fromBinary(method.output, r.done),
      };
    },
  };
}
