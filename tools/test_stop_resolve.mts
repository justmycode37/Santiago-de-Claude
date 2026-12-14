// Tests for a stop the base map shows by name only (src/stop-resolve.ts): what the engine's search is asked, and
// which of its stations is the stop. Offline; exit code 1 on any failure.
//
//   node tools/test_stop_resolve.mts
import { RESOLVE_M, nameWords, pickStation, sameName, stopSearch } from '../src/stop-resolve.ts';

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

console.log('\n' + passed + ' passed, ' + failed + ' failed');
process.exit(failed ? 1 : 0);
