// Tests for the hiking add-on's arithmetic (src/extensions/hiking/hikes.ts). Run: node tools/test_hiking.mts
import { climb, formatDuration, hikeKm, hikeMinutes, joinParts, parseGpx, splitTitle, thin, toLv95 } from '../src/extensions/hiking/hikes.ts';

let passed = 0, failed = 0;
function test(name: string, fn: () => void) {
  try { fn(); passed++; console.log(`  ok    ${name}`); }
  catch (e) { failed++; console.log(`  FAIL  ${name}\n        ${(e as Error).message}`); }
}
function assert(cond: unknown, msg?: string): asserts cond { if (!cond) throw new Error(msg || 'assertion failed'); }

test('GPX: a track of two segments, its name, heights where given', () => {
  const g = parseGpx(`<?xml version="1.0"?><gpx><metadata><name>File</name></metadata><trk><name>Gurten &amp; back</name>
    <trkseg><trkpt lat="46.919" lon="7.439"><ele>560.5</ele></trkpt><trkpt lon='7.440' lat='46.920'/></trkseg>
    <trkseg><trkpt lat="46.921" lon="7.441"><ele>600</ele><time>x</time></trkpt></trkseg></trk></gpx>`);
  assert(g, 'parsed');
  assert(g.name === 'Gurten & back', g.name);
  assert(g.points.length === 3, String(g.points.length));
  assert(g.points[0][0] === 7.439 && g.points[0][1] === 46.919 && g.points[0][2] === 560.5, JSON.stringify(g.points[0]));
  assert(g.points[1].length === 2, 'no height');
});
test('GPX: a route when there is no track; the file name when nothing else is named; nothing → null', () => {
  const g = parseGpx('<gpx><metadata><name><![CDATA[Rundweg]]></name></metadata><rte><rtept lat="47" lon="8"/><rtept lat="47.01" lon="8.01"/></rte></gpx>');
  assert(g && g.points.length === 2 && g.name === 'Rundweg', JSON.stringify(g));
  assert(parseGpx('<gpx><wpt lat="47" lon="8"/></gpx>') === null);
  assert(parseGpx('not xml at all') === null);
  assert(parseGpx('<gpx><trkpt lat="91" lon="8"/><trkpt lat="x" lon="8"/></gpx>') === null, 'bad coordinates left out');
});
test('splitTitle: name and stretch, brackets inside the stretch kept', () => {
  const t = splitTitle('Gantrisch-Panoramaweg (Plaffeien (Zollhaus) - Gurnigelbad)');
  assert(t.name === 'Gantrisch-Panoramaweg' && t.stretch === 'Plaffeien (Zollhaus) – Gurnigelbad', JSON.stringify(t));
  assert(splitTitle('Aareweg').stretch === '' && splitTitle('(Only brackets)').name === '(Only brackets)');
});
test('GPX: a point’s name is not the track’s; bad entities and blank coordinates are left alone; points left open are read fast', () => {
  const g = parseGpx('<gpx><trk><trkseg><trkpt lat="47" lon="8"><name>Bench</name></trkpt><trkpt lat="" lon=""/><trkpt lat="47.01" lon="8.01"/></trkseg></trk>'
    + '<metadata><name>A &#9999999; &toString; b</name></metadata></gpx>');
  assert(g && g.points.length === 2, JSON.stringify(g));
  assert(g.name === 'A &#9999999; &toString; b', g.name);
  const open = '<gpx>' + '<trkpt lat="47" lon="8">'.repeat(40000) + '</gpx>';
  const t0 = Date.now();
  parseGpx(open);
  assert(Date.now() - t0 < 1000, `took ${Date.now() - t0} ms`);
});
test('thin keeps the ends and at most max points', () => {
  const pts = Array.from({ length: 1000 }, (_, i) => i);
  const t = thin(pts, 10);
  assert(t.length === 10 && t[0] === 0 && t[9] === 999, t.join());
  assert(thin([1, 2], 10).length === 2);
});
test('joinParts turns parts round and puts them on the right end', () => {
  const line = joinParts([[[0, 0], [1, 0]], [[2, 0], [1, 0]], [[-1, 0], [0, 0]]]);
  assert(JSON.stringify(line) === JSON.stringify([[-1, 0], [0, 0], [0, 0], [1, 0], [1, 0], [2, 0]]), JSON.stringify(line));
  // parts out of order: A→B, C→D, B→C still make one line A…D with no jump
  const out = joinParts([[[0, 0], [1, 0]], [[2, 0], [3, 0]], [[1, 0], [2, 0]]]);
  assert(out.map((p) => p[0]).join() === '0,1,1,2,2,3', JSON.stringify(out));
  assert(joinParts([]).length === 0);
});
test('climb ignores jitter under 3 m', () => {
  assert(JSON.stringify(climb([500, 501, 500, 501, 500])) === '{"up":0,"down":0}');
  assert(JSON.stringify(climb([500, 600, 550, NaN, 700])) === '{"up":250,"down":50}');
});
test('hiking time: flat, steep, and Swiss sign rounding', () => {
  assert(hikeMinutes(8, 0, 0) === 120, String(hikeMinutes(8, 0, 0)));
  // 4 km (60 min) with 600 m up (120 min): 120 + 30
  assert(hikeMinutes(4, 600, 0) === 150, String(hikeMinutes(4, 600, 0)));
  assert(formatDuration(152) === '2 h 30 min' && formatDuration(120) === '2 h' && formatDuration(2) === '5 min', formatDuration(152));
});
test('hikeKm measures along the line', () => {
  const km = hikeKm([[7.44, 46.95], [7.44, 46.96]]);
  assert(Math.abs(km - 1.112) < 0.01, String(km));
});
test('LV95: Bern’s old observatory is 2 600 000 / 1 200 000 to about a metre', () => {
  const [e, n] = toLv95(7.438632495, 46.951082877);
  assert(Math.abs(e - 2600000) < 2 && Math.abs(n - 1200000) < 2, `${e} ${n}`);
});

console.log(`\n${passed} passed, ${failed} failed`);
if (failed) process.exit(1);
