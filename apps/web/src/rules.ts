// The small rules that are written once in Rust for the website and the phones (engine/rust/crates/rules): what a question answers is worked out here, on this
// device. The file with them is loaded when they are first asked for.
import { pageBase } from './util.ts';

declare const __RULES__: string;
// (the types of the tests know no browser)
declare const WebAssembly: { instantiate(file: ArrayBuffer): Promise<{ instance: { exports: unknown } }> };
/** The questions of each crate are in engine/rust/crates/rules/src/<crate>.rs. */
export type Rules = <T>(crate: string, question: object) => T;
interface Door {
  memory: { readonly buffer: ArrayBuffer };
  room(length: number): number;
  ask(): number;
  len(): number;
}

let there: Rules | undefined, coming: Promise<Rules> | undefined;
/** Address of the rules WebAssembly file, for workers that run heavy station walks off the main thread. */
export const rulesUrl = (): string => (typeof __RULES__ === 'string' ? new URL(__RULES__, pageBase()).href : '');
/** The rules where they are loaded already. */
export const rulesNow = () => there;
/** Loads them once; after a failure, and that they take too long is one, the next call tries again. */
export const loadRules = (): Promise<Rules> =>
  (coming ??= open().then(
    (rules) => (there = rules),
    (e) => {
      coming = undefined;
      throw e;
    },
  ));

async function open(): Promise<Rules> {
  // (on a bad network a download can hang for good, and all who ask wait for the same one)
  const r = await fetch(new URL(__RULES__, pageBase()), { signal: AbortSignal.timeout?.(20_000) });
  if (!r.ok) throw new Error(`the rules: HTTP ${r.status}`);
  const { instance } = await WebAssembly.instantiate(await r.arrayBuffer()),
    door = instance.exports as Door,
    write = new TextEncoder(),
    read = new TextDecoder();
  return <T>(crate: string, question: object): T => {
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
