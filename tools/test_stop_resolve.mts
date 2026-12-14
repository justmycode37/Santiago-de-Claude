// Tests for a stop the base map shows by name only (src/stop-resolve.ts): what the engine's search is asked, and
// which of its stations is the stop. Offline; exit code 1 on any failure.
//
//   node tools/test_stop_resolve.mts
import { RESOLVE_M, nameWords, pickStation, sameName, stopModes, stopSearch } from '../src/stop-resolve.ts';

let passed = 0, failed = 0;
const check = (ok: unknown, what: string) => { if (ok) passed++; else failed++; console.log('  ' + (ok ? 'ok  ' : 'FAIL') + '  ' + what); };
const same = (a: unknown, b: unknown) => JSON.stringify(a) === JSON.stringify(b);

// ---- names
check(same(nameWords('Berlin Hbf'), ['berlin', 'haupt', 'bahnhof']) && same(nameWords('S+U Berlin Hauptbahnhof'), ['s', 'u', 'berlin', 'haupt', 'bahnhof']) && same(nameWords('Ostbf'), ['ost', 'bahnhof']), 'short forms written out');
check(same(nameWords('Königstraße'), ['konig', 'strasse']) && same(nameWords('Königstr.'), ['konig', 'strasse']) && same(nameWords('Marienplatz'), ['marienplatz']), 'a street, however written');
for (const [a, b] of [['Berlin Hauptbahnhof', 'S+U Berlin Hauptbahnhof'], ['Hauptbahnhof', 'Berlin, Hauptbahnhof'], ['München Hbf', 'München Hauptbahnhof'], ['Wien Hauptbahnhof', 'Wien Hbf'],
  ['Bahnhof', 'Konstanz, Bahnhof'], ['Basel Badischer Bahnhof', 'Basel Badischer Bf'], ['Königstraße', 'Stuttgart, Königstr.'], ['Hauptbahnhof (Tram)', 'Hauptbahnhof'], ['ZOB', 'ZOB'], ['München Ostbahnhof', 'München Ost Bf']]) {
  check(sameName(a, b) && sameName(b, a), a + ' = ' + b);
}
for (const [a, b] of [['Hauptbahnhof', 'Ostbahnhof'], ['Berlin Hauptbahnhof', 'Berlin Ostbahnhof'], ['Marienplatz', 'Karlsplatz'], ['Konstanz', 'Kreuzlingen'], ['', 'Bern'], ['Rathaus', 'Rathausplatz'],
  ['Rathaus', 'Rathausstraße'], ['Bahnhof', 'Hauptbahnhof'], ['Konstanz', 'Konstanz, Bahnhof'], ['Berlin Hauptbahnhof', 'Berlin Hauptbahnhof (tief)']]) {
  check(!sameName(a, b) && !sameName(b, a), a + ' ≠ ' + b);
}

// ---- what is asked
const hbf = { name: ' Berlin Hauptbahnhof ', ll: [13.3695, 52.5251] as [number, number], cls: 'railway' };
const q = stopSearch(hbf);
check(q.q === 'Berlin Hauptbahnhof' && same(q.near, hbf.ll) && q.limit === 12, 'the name, around the place');
const mLat = (q.box[3] - q.box[1]) / 2 * 111_320, mLng = (q.box[2] - q.box[0]) / 2 * 111_320 * Math.cos(52.5251 * Math.PI / 180);
check(Math.abs(mLat - RESOLVE_M) < 1 && Math.abs(mLng - RESOLVE_M) < 1, 'inside a box that reaches as far as a station may be, north and east alike');

// ---- which station
const at = (dEast: number, dNorth: number): [number, number] => [hbf.ll[0] + dEast / (111_320 * Math.cos(52.5251 * Math.PI / 180)), hbf.ll[1] + dNorth / 111_320];
const S = (id: string, name: string, ll: [number, number]) => ({ id, name, ll });
const berlin = S('st:de:11000:900003201', 'S+U Berlin Hauptbahnhof', at(120, -60));
check(pickStation(hbf, [S('st:de:11000:900003202', 'Berlin, Invalidenpark', at(30, 20)), berlin])?.id === berlin.id, 'the station of that name, not a nearer stop of another');
check(pickStation(hbf, [S('a', 'Berlin Hauptbahnhof (tief)', at(200, 0)), S('b', 'Berlin Hauptbahnhof', at(90, 0))])?.id === 'b', 'of two of that name, the nearer');
check(pickStation(hbf, [S('a', 'Berlin Hauptbahnhof', at(RESOLVE_M + 30, 0))]) === null, 'not one further off than a station can be');
check(pickStation({ name: 'ZOB', ll: hbf.ll }, [S('a', 'Busbahnhof', at(20, 10)), S('b', 'Hauptbahnhof', at(60, 0))])?.id === 'a', 'no station of that name: the one at the very spot');
check(pickStation({ name: 'ZOB', ll: hbf.ll }, [S('a', 'Busbahnhof', at(90, 10))]) === null, 'and none when it is merely near');
check(pickStation(hbf, []) === null, 'the engine has none there');
check(pickStation({ name: 'Konstanz', ll: [9.1773, 47.6588] }, [S('bus', 'Konstanz, Bahnhof', [9.17699, 47.65935]), S('rail', 'Konstanz', [9.17731, 47.65875])])?.id === 'rail', 'Konstanz and its bus stop: the nearer to the symbol tapped');

// ---- the kind of stop: what the map's symbol says stops there, and what the engine says does (its Place.modes).
// Konstanz as the three-country engine's search answered for it on 2026-12-14 (German names: "Konstanz Bahnhof")
const RAIL = 1, TRAM = 2, BUS = 3, METRO = 4, BOAT = 5, ON_DEMAND = 10;
const K = (id: string, name: string, ll: [number, number], modes: number[]) => ({ id, name, ll, modes });
const konstanz = [K('st:de:08335:6554', 'Konstanz Bahnhof', [9.177333, 47.65874], [RAIL, BUS]), K('st:Parentch:1:sloid:1101535', 'Konstanz, Bahnhof', [9.1769913, 47.6593454], [BUS, ON_DEMAND]),
  K('st:de:08335:11812', 'Konstanz Bodanplatz', [9.173838, 47.658135], [BUS]), K('st:de:08335:11904', 'Konstanz Bürgerbüro', [9.172401, 47.662419], [BUS]),
  K('st:de:08335:11301', 'Konstanz Hafen', [9.178527, 47.660186], [BOAT]), K('st:de:08335:11882', 'Konstanz Bahnhof (Bus)', [9.176632, 47.658008], [BUS, ON_DEMAND]),
  K('st:Parentch:1:sloid:1101615', 'Konstanz, Schweizer Bahnhof', [9.1767937, 47.6585467], [BUS])];
const symbol = { name: 'Konstanz', ll: [9.17722, 47.65887] as [number, number], cls: 'railway', sub: 'station' };
check(same(stopModes(symbol), [1, 8, 4, 6]) && same(stopModes({ ...symbol, sub: 'tram_stop' }), [TRAM, METRO]) && same(stopModes({ ...symbol, cls: 'bus', sub: 'bus_stop' }), [BUS, ON_DEMAND])
  && same(stopModes({ name: 'x', ll: [0, 0] }), []) && same(stopModes({ ...symbol, sub: '' }), []), 'what stops at a stop of the map, by its symbol; nothing where the map does not say');
check(pickStation(symbol, konstanz)?.id === 'st:de:08335:6554', 'the railway station "Konstanz" of the map is "Konstanz Bahnhof", not the pier "Konstanz Hafen" nor a bus stop');
check(pickStation({ name: 'Bahnhof', ll: [9.17699, 47.65935], cls: 'bus', sub: 'bus_stop' }, konstanz)?.id === 'st:Parentch:1:sloid:1101535', 'the bus stop "Bahnhof" before it is the bus stop');
check(pickStation({ name: 'Hafen', ll: [9.1786, 47.6602] }, konstanz)?.id === 'st:de:08335:11301', 'a stop whose kind the map does not say: by its name, as before');
check(sameName('Konstanz', 'Konstanz Bahnhof', true) && sameName('Lindau-Insel', 'Lindau Inselbahnhof', true) && !sameName('Bahnhof', 'Hauptbahnhof', true) && !sameName('Konstanz', 'Kreuzlingen Bahnhof', true)
  && sameName('Bahnhof', 'Konstanz, Bahnhof', true), 'between two railway stations "Bahnhof" says nothing more; a main station is still another');
const twoKinds = [K('tram', 'Hauptbahnhof', at(10, 0), [TRAM, BUS]), K('rail', 'Berlin Hauptbahnhof', at(150, 0), [RAIL])];
check(pickStation({ ...hbf, name: 'Hauptbahnhof', sub: 'halt' }, twoKinds)?.id === 'rail' && pickStation({ ...hbf, name: 'Hauptbahnhof', sub: 'tram_stop' }, twoKinds)?.id === 'tram',
  'of two stops of one name, the one of the symbol\'s kind, though the other is nearer');
check(pickStation({ ...hbf, name: 'Hauptbahnhof', sub: 'halt' }, [K('bus', 'Hauptbahnhof', at(120, 0), [BUS])])?.id === 'bus'
  && pickStation({ ...hbf, name: 'Hauptbahnhof', sub: 'tram_stop' }, [K('rail', 'Wien Hauptbahnhof', at(120, 0), [RAIL])])?.id === 'rail', 'none of its kind: one of another with that name, or with where it is in front');
check(pickStation({ ...hbf, name: 'Hauptbahnhof', sub: 'halt' }, [K('bus', 'Berlin Hauptbahnhof Nord', at(120, 0), [BUS])]) === null && pickStation(symbol, [konstanz[4]]) === null,
  '… and not one that says more ("Konstanz Hafen" alone is not the station "Konstanz")');
check(pickStation({ ...hbf, name: 'Hauptbahnhof', sub: 'halt' }, [S('a', 'Berlin Hauptbahnhof', at(90, 0))])?.id === 'a', 'a station that does not say what stops there is of every kind');

console.log('\n' + passed + ' passed, ' + failed + ' failed');
process.exit(failed ? 1 : 0);
