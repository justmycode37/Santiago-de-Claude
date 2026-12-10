// Tests for what is said to a screen reader (src/announce.ts): the words put in #srSay, in the app's language, and a
// sentence of parts translated part by part (a direction is translated as the screen has it, not inside a new
// sentence). The page is a stand-in: #srSay is a plain object, the app's language a fake APP_LANG.say. Offline; exit
// code 1 on any failure.
//
//   node --experimental-test-module-mocks tools/test_announce.mts
import { mock } from 'node:test';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

const srSay = { textContent: '' };
const asked: string[] = [];
// German, answered out of order: the later part first
const DE: Record<string, string> = { '3 of 5.': '3 von 5.', 'Turn left': 'Links abbiegen', 'No results': 'Keine Ergebnisse' };
let lang: { say(text: string, cb: (t: string) => void): void } | undefined = {
  say(text, cb) { asked.push(text); setTimeout(() => cb(DE[text] ?? text), text === '3 of 5.' ? 50 : 10); },
};
Object.assign(globalThis, {
  document: { getElementById: (id: string) => (id === 'srSay' ? srSay : null) },
  window: { get APP_LANG() { return lang; } },
});
mock.timers.enable({ apis: ['setTimeout', 'Date'] });

// (imported by a URL tsc does not follow: the module is checked with the DOM's types, with the page)
const A: { announce(parts: string | readonly string[], quietMs?: number): void } =
  await import(new URL('../src/announce.ts', import.meta.url).href);

console.log('parts, each in the app\'s language');
A.announce(['3 of 5.', 'Turn left']);
mock.timers.tick(130);
check(srSay.textContent === '', 'nothing said before every part is in');
check(asked.join('|') === '3 of 5.|Turn left', `each part asked for on its own (${asked.join('|')})`);
mock.timers.tick(60);
check(srSay.textContent === '3 von 5. Links abbiegen', `said together, in their order (${srSay.textContent})`);
mock.timers.tick(3000);
check(srSay.textContent === '3 von 5. Links abbiegen', 'not replaced by the English once the parts are in');

console.log('one text');
asked.length = 0;
A.announce('No results');
mock.timers.tick(130); // (a timer set while the clock is moved on runs at the next move)
mock.timers.tick(20);
check(asked.join('|') === 'No results' && srSay.textContent === 'Keine Ergebnisse', `translated once, from the English (${srSay.textContent})`);

console.log('no translation in time, or none at all: the English');
lang = { say() { /* never answers */ } };
A.announce(['3 of 5.', 'Turn left']);
mock.timers.tick(200);
check(srSay.textContent === '', 'waits for the translation');
mock.timers.tick(2000);
check(srSay.textContent === '3 of 5. Turn left', `the English after 2 s (${srSay.textContent})`);

// one part translated, the other not (its answer lost): what was translated is kept
lang = { say(text, cb) { if (text === 'Turn left') setTimeout(() => cb(DE[text]), 10); } };
A.announce(['4 of 5.', 'Turn left']);
mock.timers.tick(200);
mock.timers.tick(2000);
check(srSay.textContent === '4 of 5. Links abbiegen', `after 2 s: the part translated, the English of the other (${srSay.textContent})`);
lang = undefined;
A.announce(['', 'Turn right']);
mock.timers.tick(200);
check(srSay.textContent === 'Turn right', `no app language: the English, empty parts left out (${srSay.textContent})`);

mock.timers.reset();
console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
