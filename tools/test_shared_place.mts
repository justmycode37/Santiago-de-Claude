// A place shared with the app (src/shared-place.ts): what it finds in shares as other apps send them.
import assert from 'node:assert/strict';
import { sharedIn, sharedPlace, withoutShare } from '../src/shared-place.ts';

let passed = 0, failed = 0;
function check(name: string, run: () => void) {
  try { run(); passed++; console.log('  ok    ' + name); } catch (e) { failed++; console.log('  FAIL  ' + name + '\n        ' + (e as Error).message.split('\n').join('\n        ')); }
}
const near = (a: [number, number] | undefined, lng: number, lat: number) => {
  assert(a, 'no point');
  assert(Math.abs(a[0] - lng) < 1e-4 && Math.abs(a[1] - lat) < 1e-4, `${a} is not ${lng},${lat}`);
};

console.log('geo: links (a tap on an address in another app)');
check('a point', () => near(sharedPlace({ text: 'geo:47.3769,8.5417' })?.at, 8.5417, 47.3769));
check('a point with its name', () => {
  const p = sharedPlace({ text: 'geo:0,0?q=47.3702,8.5486(Kunsthaus Zürich)' });
  near(p?.at, 8.5486, 47.3702);
  assert.equal(p?.name, 'Kunsthaus Zürich');
});
check('an address to search for', () => assert.deepEqual(sharedPlace({ text: 'geo:0,0?q=Heimplatz+1,+8001+Z%C3%BCrich' }), { q: 'Heimplatz 1, 8001 Zürich' }));
check('q= after another field', () => assert.deepEqual(sharedPlace({ text: 'geo:0,0?z=17&q=Bahnhofstrasse%201%2C%20Z%C3%BCrich' }), { q: 'Bahnhofstrasse 1, Zürich' }));
check('0,0 alone is no place', () => assert.equal(sharedPlace({ text: 'geo:0,0' }), null));

console.log('a place shared from a map');
check('name, address and a short link: the address searched, the name kept', () => {
  assert.deepEqual(sharedPlace({ text: 'Kunsthaus Zürich\nHeimplatz 1, 8001 Zürich, Switzerland\nhttps://maps.app.goo.gl/AbCdEf123' }),
    { q: 'Heimplatz 1, 8001 Zürich', name: 'Kunsthaus Zürich' });
});
check('a link with the point in it', () => {
  const p = sharedPlace({ title: 'Zürich HB', url: 'https://www.google.com/maps/place/Z%C3%BCrich+HB/@47.3779,8.5402,17z/data=!3m1' });
  near(p?.at, 8.5402, 47.3779);
  assert.equal(p?.name, 'Zürich HB');
});
check('?q= with a point (a location in a chat)', () => near(sharedPlace({ text: 'https://maps.google.com/?q=46.9480,7.4474' })?.at, 7.4474, 46.948));
check('?query= with a text', () => assert.deepEqual(sharedPlace({ text: 'https://www.google.com/maps/search/?api=1&query=Bundesplatz+3+Bern' }), { q: 'Bundesplatz 3 Bern' }));
check('OpenStreetMap', () => near(sharedPlace({ url: 'https://www.openstreetmap.org/?mlat=46.2044&mlon=6.1432#map=17/46.2044/6.1432' })?.at, 6.1432, 46.2044));
check('a dropped pin in degrees and minutes', () => near(sharedPlace({ text: '47°22\'36.8"N 8°32\'30.1"E\nhttps://maps.app.goo.gl/x' })?.at, 8.541694, 47.376889));
check('plain coordinates in a message', () => near(sharedPlace({ text: 'Meet me here: 47.0502, 8.3093 at 14:30' })?.at, 8.3093, 47.0502));
check('a time or a price is not a point', () => assert.deepEqual(sharedPlace({ text: 'Bern 14.30, 12.50 CHF' }), { q: 'Bern 14.30, 12.50 CHF' }));

console.log('text only');
check('an address', () => assert.deepEqual(sharedPlace({ text: 'Spitalgasse 4, 3011 Bern' }), { q: 'Spitalgasse 4, 3011 Bern' }));
check('a name', () => assert.deepEqual(sharedPlace({ text: 'Zytglogge' }), { q: 'Zytglogge' }));
check('a name with a number in it is a name', () => assert.deepEqual(sharedPlace({ text: 'Café 3 Könige' }), { q: 'Café 3 Könige' }));
check('a link glued to the text is left out', () => assert.deepEqual(sharedPlace({ text: 'Bundesplatz 3, 3005 Bern:https://maps.app.goo.gl/x' }), { q: 'Bundesplatz 3, 3005 Bern' }));
check('a short link alone names nothing', () => assert.equal(sharedPlace({ text: 'https://maps.app.goo.gl/AbCdEf123' }), null));
check('nothing', () => assert.equal(sharedPlace({}), null));
check('a long message is cut', () => assert((sharedPlace({ text: 'x'.repeat(500) })?.q ?? '').length <= 120));

console.log('in the address');
check('#go=share', () => assert.deepEqual(sharedIn('#go=share&text=geo%3A47.1%2C8.2', ''), { title: null, text: 'geo:47.1,8.2', url: null }));
check("a share target's query", () => assert.deepEqual(sharedIn('', '?title=Zytglogge&text=&url=https%3A%2F%2Fexample.ch'), { title: 'Zytglogge', text: '', url: 'https://example.ch' }));
check('another address is none', () => assert.equal(sharedIn('#settings', '?lang=de'), null));
check('the share taken out of the query, the rest kept', () => {
  assert.equal(withoutShare('?title=a&text=b&url=c'), '');
  assert.equal(withoutShare('?lang=de&text=b'), '?lang=de');
});

console.log(failed ? `\n${failed} of ${passed + failed} failed` : `\nAll ${passed} passed`);
if (failed) process.exitCode = 1;
