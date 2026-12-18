// A place's phone number and website when OpenStreetMap lists several (src/contact.ts), and the tel: link of the first.
//
//   node tools/test_contact.mts

let passed = 0, failed = 0;
const check = (ok: unknown, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };
const { firstValue, telHref } = await import(new URL('../src/contact.ts', import.meta.url).href);

console.log('first value of several');
check(firstValue('+41 21 803 24 41;+41 78 632 13 89') === '+41 21 803 24 41', 'two numbers: the first');
check(firstValue(' https://a.ch ; https://b.ch') === 'https://a.ch', 'spaces around the separator');
check(firstValue('a.ch') === 'a.ch' && firstValue('') === '' && firstValue(null) === '' && firstValue(undefined) === '', 'one value, none');
check(firstValue(';+41 31 000 00 00') === '', 'an empty first value stays empty (no guessing)');

console.log('tel: link');
check(telHref('+41 21 803 24 41;+41 78 632 13 89') === 'tel:+41218032441', 'two numbers: one dialable link');
check(telHref('+41 (0)31 311 11 11') === 'tel:+410313111111', 'spaces and brackets dropped');
check(telHref('') === '' && telHref(null) === '' && telHref('n/a') === '' && telHref('+') === '', 'no digits: no link');

console.log(`${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
