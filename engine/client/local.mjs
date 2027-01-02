// Local Kante session for Node tools. HTTP is used only for release files and live overlays.
import { create, fromBinary, toBinary } from '@bufbuild/protobuf';
import { Code, ConnectError, createClient } from '@connectrpc/connect';
import { LocalEngine } from '../../apps/web/src/gen/kante/v1/engine_pb.js';
import { readFile } from 'node:fs/promises';
import { resolve } from 'node:path';
import { setTimeout as rest } from 'node:timers/promises';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { runEngine } from '../../apps/web/src/local-engine.ts';
import { startupSessions } from '../../apps/web/src/startup-policy.ts';

const http = (value) => /^https?:\/\//.test(value);
const programDir = fileURLToPath(new URL('program/threads/', import.meta.url));
const modules = new Map();
// The example-trip tool installs a simulated page clock after importing this module.
// Rust deadlines and idle cleanup must continue advancing in real time.
const timers = { setTimeout, clearTimeout };
export function loadProgram(wasm) {
  const folder = resolve(wasm || programDir);
  // Concurrent clients can share one compiled program. Each owns its Rust Session.
  if (!modules.has(folder))
    modules.set(
      folder,
      (async () => {
        const program = await import(pathToFileURL(resolve(folder, 'kante_client.js')));
        const bytes = await readFile(resolve(folder, 'kante_client_bg.wasm'));
        if (program.start_pool) {
          const { start } = await import(pathToFileURL(resolve(folder, 'pool.mjs')));
          return start(Number(process.env.THREADS ?? 2), await WebAssembly.compile(bytes));
        }
        const { memory } = await program.default({ module_or_path: bytes });
        return { program, memory };
      })().catch((e) => {
        modules.delete(folder);
        throw e;
      }),
    );
  return modules.get(folder);
}

/** Files and live can be directories containing release.json and now respectively, or a common site origin. */
export async function open(files, wasm, live, now = 0, download = fetch) {
  if (!files) throw Error('Supply a client release directory or its site origin');
  if (http(files)) {
    const site = files.replace(/\/client\/?$/, '');
    if (live === files) live = site;
    files = site;
  }
  const { program, memory } = await loadProgram(wasm);
  const waiting = new Map(),
    stats = { files: 0, bytes: 0, engineMs: 0 };
  let closed = false,
    ids = 0,
    skew = 0,
    isOpen,
    failed;
  const opened = new Promise((ok, no) => ([isOpen, failed] = [ok, no]));
  const read = (path) =>
    readFile(path).then(
      (data) => ({ status: 200, data, date: now }),
      () => ({ status: 404 }),
    );
  const kept = (path) =>
    path.startsWith('client/') && !http(files) ? read(resolve(files, path.slice(7))) : Promise.resolve({ status: 0 });
  const get = async (path, pauseMs) => {
    const client = path.startsWith('client/');
    if (!client && !path.startsWith('live/')) throw Error('Unexpected engine download');
    const source = client ? files : live;
    let got;
    if (!source) got = { status: 404 };
    else if (!http(source)) got = await read(resolve(source, path.slice(client ? 7 : 5)));
    else {
      const r = await download(source.replace(/\/+$/, '') + '/' + path, {
        signal: AbortSignal.timeout(pauseMs || 30000),
        credentials: 'omit',
        redirect: 'error',
      });
      got = {
        status: r.status,
        data: new Uint8Array(await r.arrayBuffer()),
        date: Date.parse(r.headers.get('date') ?? '') / 1000 || 0,
        etag: r.headers.get('etag') ?? '',
      };
    }
    stats.files++;
    stats.bytes += got.data?.length ?? 0;
    return got;
  };
  let ended;
  const fail = (error) => {
    ended = error;
    failed(error);
    for (const { reject } of waiting.values()) reject(error);
    waiting.clear();
  };
  const told = ({ kind, id, text, code, data, live }) => {
    if (kind === 'open') isOpen();
    else if (kind === 'closed') fail(new Error('Cannot open client release at ' + files));
    else if (kind === 'log') console.error(text);
    else if (['done', 'refused', 'none'].includes(kind) && waiting.has(id)) {
      waiting
        .get(id)
        .resolve(
          kind === 'done' ? { done: data, live } : kind === 'refused' ? { code, message: text } : { [kind]: true },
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
  const engine = runEngine(session, { get, kept, told, crashed: fail, clock, timers });
  engine.say(() => session.front(true, clock()));
  try {
    await opened;
  } catch (e) {
    engine.close();
    session.free();
    throw e;
  }
  return {
    stats,
    mb: () => Math.round(memory.buffer.byteLength / 1e6),
    ask: (method, request, signal) =>
      new Promise((resolve, reject) => {
        if (ended) return reject(ended);
        const id = ++ids;
        const cancel = () => {
          waiting.delete(id);
          engine.say(() => session.cancel(id, clock()));
          reject(new ConnectError('Stopped', Code.Canceled));
        };
        if (signal?.aborted) return cancel();
        signal?.addEventListener('abort', cancel, { once: true });
        waiting.set(id, {
          resolve: (r) => {
            signal?.removeEventListener('abort', cancel);
            resolve(r.done && !r.live && startupSessions.get(method)?.live ? { none: true } : r);
          },
          reject: (e) => {
            signal?.removeEventListener('abort', cancel);
            reject(e);
          },
        });
        engine.say(() => session.ask(id, method, request, true, clock()));
      }),
    /** So long nobody asks. (Before and after it is given the time to do what there is to do.) */
    pause: async (ms) => {
      await rest(20);
      skew += ms;
      engine.say(() => {});
      await rest(20);
    },
    close: () => {
      if (closed) return;
      closed = true;
      engine.close();
      session.free();
      fail(new Error('Session closed'));
    },
  };
}

// Open lazily so GetMeta, GetFormation and fixture replays need no local timetable.
export function local(source, download = fetch) {
  const [files, wasm, live = http(files) ? files : undefined] = source.split(',');
  let opening,
    idle,
    active = 0;
  const close = () => {
    timers.clearTimeout(idle);
    opening?.then(
      (engine) => engine.close(),
      () => {},
    );
    opening = undefined;
  };
  return {
    close,
    stream() {
      throw new ConnectError('Unsupported operation', Code.Unimplemented);
    },
    async unary(method, signal, timeout, _header, input) {
      if (method.parent !== LocalEngine) throw new ConnectError('Unsupported operation', Code.Unimplemented);
      const request = toBinary(method.input, create(method.input, input));
      timers.clearTimeout(idle);
      active++;
      try {
        const engine = await (opening ??= open(files, wasm, live, 0, download).catch((e) => {
          opening = undefined;
          throw e;
        }));
        const stop = timeout ? AbortSignal.timeout(timeout) : null;
        const r = await engine.ask(
          method.name,
          request,
          stop && signal ? AbortSignal.any([stop, signal]) : (stop ?? signal),
        );
        if (r.code) throw new ConnectError(r.message, Code[r.code]);
        if (!r.done) throw new ConnectError('No local answer for ' + method.name, Code.Unavailable);
        return {
          stream: false,
          service: method.parent,
          method,
          header: new Headers(),
          trailer: new Headers(),
          message: fromBinary(method.output, r.done),
        };
      } finally {
        if (!--active) idle = timers.setTimeout(close, 1000);
      }
    },
  };
}

export function client(source) {
  const transport = local(source);
  return { ...createClient(LocalEngine, transport), close: transport.close };
}
