/** What wasm-bindgen makes of kante/engine/crates/client (kante/client/build.sh). */
declare module 'kante-program' {
  export default function (from: { module_or_path: string | URL | BufferSource }): Promise<{ memory: WebAssembly.Memory }>;
  export const Kante: unknown;
}
