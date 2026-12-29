// A whole file by fetch, given up only when nothing more of it arrives: a slow connection may take as long as it needs.
export const STALL_MS = 20000;
export async function steadyFetch(ask: (signal: AbortSignal) => Promise<Response>): Promise<ArrayBuffer> {
  const stop = new AbortController(),
    parts: Uint8Array<ArrayBuffer>[] = [];
  const inTime = <T>(step: Promise<T>) =>
    new Promise<T>((done, fail) => {
      const timer = setTimeout(() => (fail(new Error(`no data for ${STALL_MS / 1000} s`)), stop.abort()), STALL_MS);
      step.then(done, fail).finally(() => clearTimeout(timer));
    });
  const res = await inTime(ask(stop.signal));
  if (!res.ok || !res.body) throw new Error(String(res.status));
  const reader = res.body.getReader();
  try {
    for (let r = await inTime(reader.read()); !r.done; r = await inTime(reader.read())) parts.push(r.value);
  } catch (e) {
    void reader.cancel().catch(() => {}); // (an answer asked for elsewhere does not know the signal)
    throw e;
  }
  return new Blob(parts).arrayBuffer();
}
