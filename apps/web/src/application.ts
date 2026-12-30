// This is a synchronous render boundary. The bootstrap installs the Rust
// application before any deep link or browser history event can be handled.
import type { Question } from './types/application.d.ts';
import { rulesNow } from './rules.ts';
export function dispatch<T>(event: Question): T {
  const run = rulesNow();
  if (!run) throw new Error('Local application is not ready');
  return run<T>('application', event);
}
