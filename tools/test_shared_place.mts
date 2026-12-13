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

console.log('numbers that are not a point');
check('a time and a postcode in a message', () => assert.deepEqual(sharedPlace({ text: 'Meet @14.30, 1204 Genève' }), { q: 'Meet @14.30, 1204 Genève' }));
check('a time and a date before an address: the address searched', () => {
  assert.deepEqual(sharedPlace({ text: 'Treffpunkt @19.30, 15. Mai, Kramgasse 12, 3011 Bern' }), { q: 'Kramgasse 12, 3011 Bern' });
});
check("a flat's rooms in a link", () => assert.equal(sharedPlace({ text: 'https://www.immoscout24.ch/search?q=3,5-Zimmer+Bern' })?.at, undefined));
check('a price in a link', () => assert.equal(sharedPlace({ text: 'https://example.ch/?q=12,50+CHF' })?.at, undefined));
check('decimals with a word after them', () => {
  assert.equal(sharedPlace({ text: 'https://example.ch/?q=3.5,4.5-Zimmer+Bern' })?.at, undefined);
  assert.equal(sharedPlace({ text: 'https://example.ch/?q=12.50,13.20+CHF' })?.at, undefined);
});

console.log('an address over several lines');
check('a street, then its postcode and town', () => assert.deepEqual(sharedPlace({ text: 'Bahnhofstrasse 1\n3011 Bern' }), { q: 'Bahnhofstrasse 1, 3011 Bern' }));
check('name, street, town and country, each on a line', () => {
  assert.deepEqual(sharedPlace({ text: 'Kunsthaus Zürich\nHeimplatz 1\n8001 Zürich\nSwitzerland' }), { q: 'Heimplatz 1, 8001 Zürich', name: 'Kunsthaus Zürich' });
});
check('a line with a postcode before a name with a number', () => {
  assert.deepEqual(sharedPlace({ text: 'Café Bar 1900\nRue du Rhône 42, 1204 Genève\nhttps://maps.app.goo.gl/xyz' }), { q: 'Rue du Rhône 42, 1204 Genève', name: 'Café Bar 1900' });
});
check('42 bis, 12-14, 12/14', () => {
  assert.deepEqual(sharedPlace({ text: 'Rue de Carouge 42 bis\n1205 Genève' }), { q: 'Rue de Carouge 42 bis, 1205 Genève' });
  assert.deepEqual(sharedPlace({ text: 'Seestrasse 12-14\n8002 Zürich' }), { q: 'Seestrasse 12-14, 8002 Zürich' });
  assert.deepEqual(sharedPlace({ text: 'Hauptstrasse 12/14\n4500 Solothurn' }), { q: 'Hauptstrasse 12/14, 4500 Solothurn' });
});
check('the number before the street (French)', () => {
  assert.deepEqual(sharedPlace({ text: 'Salle communale\n6, Place du Petit-Saconnex\n1209 Genève' }), { q: 'Place du Petit-Saconnex 6, 1209 Genève', name: 'Salle communale' });
});
check('a name before the street on its line', () => {
  assert.deepEqual(sharedPlace({ text: 'Kunsthaus Zürich, Heimplatz 1, 8001 Zürich' }), { q: 'Heimplatz 1, 8001 Zürich', name: 'Kunsthaus Zürich' });
});

console.log('more map links');
check("Google's place: its pin, not the view's middle", () => {
  const p = sharedPlace({ url: 'https://www.google.com/maps/place/Kunsthaus+Z%C3%BCrich/@47.3705,8.5450,17z/data=!3m1!4b1!4m6!3m5!1s0x47900aa5e2f4e1b5:0x2b0c1e8b8f1d5f36!8m2!3d47.3702!4d8.5486!16s%2Fm%2F02r_3k' });
  near(p?.at, 8.5486, 47.3702);
  assert.equal(p?.name, 'Kunsthaus Zürich');
});
check('?query= with an encoded comma and space', () => near(sharedPlace({ text: 'https://www.google.com/maps/search/?api=1&query=47.3769%2C%208.5417' })?.at, 8.5417, 47.3769));
check('?q= with a plus after the comma', () => near(sharedPlace({ text: 'https://maps.google.com/?q=47.3769,+8.5417' })?.at, 8.5417, 47.3769));
check('?q=loc:', () => {
  near(sharedPlace({ text: 'https://maps.google.com/?q=loc:47.37,8.54' })?.at, 8.54, 47.37);
  near(sharedPlace({ text: 'https://maps.google.com/?q=loc:47.3769+8.5417' })?.at, 8.5417, 47.3769);
});
check("a geo: link's text names its point", () => {
  assert.deepEqual(sharedPlace({ text: 'geo:47.3702,8.5486?q=Kunsthaus+Z%C3%BCrich' }), { at: [8.5486, 47.3702], name: 'Kunsthaus Zürich' });
  assert.deepEqual(sharedPlace({ text: 'geo:47.3702,8.5486?q=Kunsthaus Zürich' }), { at: [8.5486, 47.3702], name: 'Kunsthaus Zürich' });
});
check('Apple Maps: a place, and an address', () => {
  const p = sharedPlace({ url: 'https://maps.apple.com/place?address=Heimplatz%201,%208001%20Z%C3%BCrich&coordinate=47.370216%2C8.548619&name=Kunsthaus%20Z%C3%BCrich' });
  near(p?.at, 8.548619, 47.370216);
  assert.equal(p?.name, 'Kunsthaus Zürich');
  assert.deepEqual(sharedPlace({ url: 'https://maps.apple.com/?address=Bundesplatz%203,%203005%20Bern' }), { q: 'Bundesplatz 3, 3005 Bern' });
});
check('OsmAnd', () => {
  near(sharedPlace({ url: 'https://osmand.net/go.html?lat=47.3702&lon=8.5486' })?.at, 8.5486, 47.3702);
  near(sharedPlace({ url: 'https://osmand.net/map?pin=47.37,8.54' })?.at, 8.54, 47.37);
});
check("OpenStreetMap with a zoom between two", () => near(sharedPlace({ url: 'https://www.openstreetmap.org/#map=17.5/47.3702/8.5486' })?.at, 8.5486, 47.3702));
check('a label before a link is no name', () => {
  assert.deepEqual(sharedPlace({ text: 'Location: geo:47.3769,8.5417?z=17' }), { at: [8.5417, 47.3769] });
  assert.deepEqual(sharedPlace({ text: 'location: https://maps.google.com/?q=47.3769,8.5417' }), { at: [8.5417, 47.3769] });
});
check('degrees and minutes with curly quotes', () => near(sharedPlace({ text: '47°22’36.8”N 8°32’30.1”E' })?.at, 8.541694, 47.376889));
check('a short link does not hide a link with a text', () => {
  assert.deepEqual(sharedPlace({ url: 'https://maps.app.goo.gl/AbCdEf123', text: 'https://www.google.com/maps/search/?api=1&query=Bundesplatz+3+Bern' }), { q: 'Bundesplatz 3 Bern' });
});

console.log('a long text');
check('read at once, however it ends', () => {
  for (const text of ['-'.repeat(100_000) + 'x', ', '.repeat(50_000) + 'Switzerland!']) {
    const t = performance.now();
    sharedPlace({ text });
    const ms = performance.now() - t;
    // (a pattern that backtracks takes seconds here; 500 ms leaves room for a machine busy with other tests)
    assert(ms < 500, `${ms.toFixed(0)} ms for "${text.slice(0, 6)}…"`);
  }
});

console.log('in the address');
check('#go=share', () => assert.deepEqual(sharedIn('#go=share&text=geo%3A47.1%2C8.2', ''), { title: null, text: 'geo:47.1,8.2', url: null }));
check("a share target's query", () => assert.deepEqual(sharedIn('', '?title=Zytglogge&text=&url=https%3A%2F%2Fexample.ch'), { title: 'Zytglogge', text: '', url: 'https://example.ch' }));
check('another address is none', () => assert.equal(sharedIn('#settings', '?lang=de'), null));
check('#go=shared and #go=share2 are no share', () => {
  assert.equal(sharedIn('#go=shared', ''), null);
  assert.equal(sharedIn('#go=share2&text=Bern', ''), null);
});
check('a share in both: the one after #go=share, and the query taken out', () => {
  assert.equal(sharedIn('#go=share&text=Z%C3%BCrich', '?text=Bern')?.text, 'Zürich');
  assert.equal(withoutShare('?text=Bern'), '');
});
check('the share taken out of the query, the rest kept', () => {
  assert.equal(withoutShare('?title=a&text=b&url=c'), '');
  assert.equal(withoutShare('?lang=de&text=b'), '?lang=de');
});
check('a query without a share is left as it is', () => assert.equal(withoutShare('?debug&a=%20'), '?debug&a=%20'));

console.log(failed ? `\n${failed} of ${passed + failed} failed` : `\nAll ${passed} passed`);
if (failed) process.exitCode = 1;
