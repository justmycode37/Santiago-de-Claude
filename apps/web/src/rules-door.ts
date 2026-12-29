// Opens the file with the shared rules (engine/rust/crates/rules). Apart from rules.ts, as a worker has no page to take the address from.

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

export async function openRules(url: string | URL): Promise<Rules> {
  // (on a bad network a download can hang for good, and all who ask wait for the same one)
  const r = await fetch(url, { signal: AbortSignal.timeout?.(20_000) });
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
