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
/** The rules, for what is only reached once they are loaded. */
export function rulesThere() {
  if (!there) throw new Error('The shared rules are not loaded yet');
  return there;
}
// Survives failed attempts. Consumers can hydrate once after any successful retry.
let ready: (rules: Rules) => void;
export const rulesReady = new Promise<Rules>((resolve) => {
  ready = resolve;
});
/** Loads them once; after a failure, and that they take too long is one, the next call tries again. */
export const loadRules = (): Promise<Rules> => coming ?? loadRulesFrom(rulesUrl());
/** Workers receive the page's absolute asset URL. Share the same instance with every rule consumer in this realm. */
export const loadRulesFrom = (url: string): Promise<Rules> =>
  (coming ??= openRules(url).then(
    (rules) => {
      there = rules;
      ready(rules);
      return rules;
    },
    (e) => {
      coming = undefined;
      throw e;
    },
  ));
