// The small rules the website shares with the phones (engine/rust/crates/rules), as WebAssembly for src/rules.ts. The site's build and the tests ask for it;
// where nothing has changed that takes a moment.
import { execFileSync } from 'node:child_process';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const RUST = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../../../engine/rust'),
  TARGET = 'wasm32-unknown-unknown';
/** The file, made by the Rust that is installed. */
export function rulesWasm(): string {
  // CI supplies the same immutable artifact to the release build and the tests.
  if (process.env.SANTIAGO_RULES_WASM) return path.resolve(process.env.SANTIAGO_RULES_WASM);
  const how = [
    'rustc',
    '--quiet',
    '--locked',
    '-p',
    'kante-rules',
    '--features',
    'web',
    '--lib',
    '--crate-type',
    'cdylib',
    '--profile',
    'rules',
    '--target',
    TARGET,
  ];
  try {
    execFileSync('cargo', [...how, '--target-dir', path.join(RUST, 'target')], { cwd: RUST, stdio: 'inherit' });
  } catch (e) {
    throw new Error(
      `the shared rules (engine/rust/crates/rules) were not built. They need Rust (https://rustup.rs) and: rustup target add ${TARGET}`,
      { cause: e },
    );
  }
  return path.join(RUST, 'target', TARGET, 'rules/kante_rules.wasm');
}
