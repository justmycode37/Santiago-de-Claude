// Runs kante-ways walked-line shaping off the main thread so large stations do not stall the page.
export type WaysWorkerAsk =
  | { id: number; wasmUrl: string; kind: 'load'; key: string; model: object }
  | { id: number; wasmUrl: string; kind: 'ask'; key: string; query: object };
export type WaysWorkerAnswer =
  | { id: number; ok?: true; expired?: true; reply?: unknown; error?: string };

interface Door {
  memory: { readonly buffer: ArrayBuffer };
  room(length: number): number;
  ask(): number;
  len(): number;
}
type AskFn = <T>(crate: string, question: object) => T;

const scope = globalThis as unknown as {
  postMessage(m: WaysWorkerAnswer): void;
  onmessage: ((e: MessageEvent<WaysWorkerAsk>) => void) | null;
};

let rulesP: Promise<AskFn> | undefined,
  rulesSrc = '';
const handles = new Map<string, number>();

function openRules(wasmUrl: string): Promise<AskFn> {
  if (rulesP && rulesSrc === wasmUrl) return rulesP;
  rulesSrc = wasmUrl;
  handles.clear();
  rulesP = fetch(wasmUrl, { signal: AbortSignal.timeout?.(20_000) })
    .then((r) => (r.ok ? r.arrayBuffer() : Promise.reject(new Error(`the rules: HTTP ${r.status}`))))
    .then((bytes) => WebAssembly.instantiate(bytes))
    .then(({ instance }) => {
      const door = instance.exports as unknown as Door,
        write = new TextEncoder(),
        read = new TextDecoder();
      return <T>(crate: string, question: object): T => {
        const text = write.encode(JSON.stringify({ [crate]: question })),
          at = door.room(text.length);
        new Uint8Array(door.memory.buffer, at, text.length).set(text);
        const from = door.ask(),
          said = JSON.parse(read.decode(new Uint8Array(door.memory.buffer, from, door.len()))) as {
            is: T;
            wrong?: string;
          };
        if (said.wrong !== undefined) throw new Error(`the rules do not understand: ${said.wrong}`);
        return said.is;
      };
    })
    .catch((e) => {
      rulesP = undefined;
      throw e;
    });
  return rulesP;
}

// Keep messages serialized so load completes before ask for the same station.
let chain = Promise.resolve();
scope.onmessage = ({ data: m }) => {
  chain = chain.then(async () => {
    try {
      const ask = await openRules(m.wasmUrl);
      if (m.kind === 'load') {
        const loaded = ask<{ id: number }>('ways', { load: m.model });
        handles.delete(m.key);
        handles.set(m.key, loaded.id);
        while (handles.size > 4) handles.delete(handles.keys().next().value!);
        scope.postMessage({ id: m.id, ok: true });
        return;
      }
      const handleId = handles.get(m.key);
      if (handleId == null) return scope.postMessage({ id: m.id, expired: true });
      const reply = ask<{ expired?: boolean }>('ways', { ask: { ...m.query, id: handleId } });
      if (reply?.expired) {
        handles.delete(m.key);
        return scope.postMessage({ id: m.id, expired: true });
      }
      scope.postMessage({ id: m.id, reply });
    } catch (e) {
      scope.postMessage({ id: m.id, error: e instanceof Error ? e.message : String(e) });
    }
  });
};
