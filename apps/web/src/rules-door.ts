import type { RuleName } from './types/rule-name.d.ts';

// Opens the file with the shared rules (engine/rust/crates/rules). Apart from rules.ts, as a worker has no page to take the address from.

// (the types of the tests know no browser)
declare const WebAssembly: { instantiate(file: ArrayBuffer): Promise<{ instance: { exports: unknown } }> };
/** The questions of each crate are in engine/rust/crates/rules/src/<crate>.rs. */
export type Rules = <T>(crate: RuleName, question: object) => T;
interface Door {
  memory: { readonly buffer: ArrayBuffer };
  room(length: number): number;
  ask(): number;
  len(): number;
}

export async function openRules(url: string | URL): Promise<Rules> {
  // (on a bad network a download can hang for good, and all who ask wait for the same one)
  const r = await fetch(url, { signal: AbortSignal.timeout?.(20_000) });
  if (!r.ok) throw new Error(`the rules: HTTP ${r.status}`);
  const { instance } = await WebAssembly.instantiate(await r.arrayBuffer()),
    door = instance.exports as Door,
    write = new TextEncoder(),
    read = new TextDecoder();
  sceneDoor = door;
  return <T>(crate: RuleName, question: object): T => {
    const text = write.encode(JSON.stringify({ [crate]: question })),
      at = door.room(text.length);
    // (the memory is another one after it has grown)
    new Uint8Array(door.memory.buffer, at, text.length).set(text);
    const from = door.ask(),
      said = JSON.parse(read.decode(new Uint8Array(door.memory.buffer, from, door.len()))) as { is: T; wrong?: string };
    if (said.wrong !== undefined) throw new Error(`the rules do not understand: ${said.wrong}`);
    return said.is;
  };
}

// The same WASM memory as JSON questions. Copy once before the next ask or
// memory growth can invalidate the result. No numbers are formatted as text.
let sceneDoor: Door | undefined;
export class InvalidScene extends Error {}
export function sceneBatch(operation: number, parts: ArrayBufferView[]): ArrayBuffer {
  const door = sceneDoor;
  if (!door) throw new Error('Scene rules have not loaded');
  const size = parts.reduce((n, a) => n + a.byteLength, 8),
    start = door.room(size),
    bytes = new Uint8Array(door.memory.buffer, start, size);
  bytes.set([0, 83, 67, 49]);
  new DataView(bytes.buffer, start).setUint32(4, operation, true);
  let at = 8;
  for (const part of parts) {
    bytes.set(new Uint8Array(part.buffer, part.byteOffset, part.byteLength), at);
    at += part.byteLength;
  }
  const from = door.ask(),
    length = door.len();
  if (!length) throw new InvalidScene('Invalid scene batch');
  return door.memory.buffer.slice(from, from + length);
}

const encoder = new TextEncoder(),
  decoder = new TextDecoder();
/** A scene whose answer is a packet: JSON, and from byte `from` of `data` on packed numbers. What a question lacks is thrown.
 *  @param question JSON, or numbers as the batch takes them */
export function scenePacket<T>(operation: number, question: object | ArrayBufferView[]) {
  const data = sceneBatch(operation, Array.isArray(question) ? question : [encoder.encode(JSON.stringify(question))]),
    n = new DataView(data).getUint32(0, true),
    result = JSON.parse(decoder.decode(new Uint8Array(data, 4, n))) as T & { wrong?: string };
  if (result?.wrong !== undefined) throw new Error(`the rules draw nothing: ${result.wrong}`);
  return { result: result as T, data, from: 4 + Math.ceil(n / 4) * 4 };
}
