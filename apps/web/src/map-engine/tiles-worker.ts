// Builds the map's tiles beside the page, which goes on drawing meanwhile.
import type { Program, WebTiles, WorkerAnswer, WorkerAsk } from './program.ts';

const scope = globalThis as unknown as {
  postMessage(m: WorkerAnswer, move: Transferable[]): void;
  onmessage: ((e: { data: WorkerAsk }) => void) | null;
};
let program: Promise<Program> | undefined,
  tiles: WebTiles | undefined,
  last: Promise<void> = Promise.resolve();

async function load(script: string, module: WebAssembly.Module): Promise<Program> {
  const p = (await import(script)) as Program;
  await p.default({ module_or_path: module });
  return p;
}

async function take(ask: WorkerAsk): Promise<void> {
  if ('module' in ask) {
    program = load(ask.script, ask.module);
    await program;
  } else if ('style' in ask) {
    tiles?.free();
    tiles = new (await program!).WebTiles(ask.style);
  } else {
    const { stamp, z, x, y, files } = ask.job,
      parts = tiles?.build(z, x, y, files, ask.job.photo);
    scope.postMessage(
      { job: { stamp, z, x, y }, parts },
      (parts ?? []).map((p) => p.buffer),
    );
  }
}
// (one after the other: a style that comes between two tiles is for the second)
scope.onmessage = ({ data }) =>
  void (last = last
    .then(() => take(data))
    .catch((e: unknown) => {
      console.error('the map’s worker:', e);
      if ('job' in data) scope.postMessage({ job: data.job }, []);
    }));
