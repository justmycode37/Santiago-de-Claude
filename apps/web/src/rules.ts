// The small rules that are written once in Rust for the website and the phones (engine/rust/crates/rules): what a question answers is worked out here, on this
// device. The file with them is loaded when they are first asked for.
import { openRules, type Rules } from './rules-door.ts';
import { pageBase } from './util.ts';

declare const __RULES__: string;
export type { Rules };

let there: Rules | undefined, coming: Promise<Rules> | undefined;
export const rulesUrl = (): string => new URL(__RULES__, pageBase()).href;
/** The rules where they are loaded already. */
export const rulesNow = () => there;
/** Loads them once; after a failure, and that they take too long is one, the next call tries again. */
export const loadRules = (): Promise<Rules> =>
  (coming ??= openRules(rulesUrl()).then(
    (rules) => (there = rules),
    (e) => {
      coming = undefined;
      throw e;
    },
  ));
