// This is a synchronous render boundary. The bootstrap installs the Rust
// application before any deep link or browser history event can be handled.
import type { Question, Reply } from './types/application.d.ts';
import { rulesNow } from './rules.ts';
export function dispatch<Q extends Question>(event: Q): Reply<Q> {
  const run = rulesNow();
  if (!run) throw new Error('Local application is not ready');
  return run<Reply<Q>>('application', event);
}
