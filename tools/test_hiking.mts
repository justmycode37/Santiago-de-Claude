// Tests for the hiking add-on's arithmetic (src/extensions/hiking/hikes.ts). Run: node tools/test_hiking.mts
import { climb, decodeGpx, formatDuration, hikeKm, hikeMinutes, joinParts, ownHeights, parseGpx, routeSign, splitTitle, thin, thinHike, toLv95, type HikePoint } from '../src/extensions/hiking/hikes.ts';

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
const P2 = '<trkpt lat="47" lon="8"/><trkpt lat="47.01" lon="8.01"/>';
test('GPX as apps write it: the route’s name with route points, not an author’s or a comment’s; GPX 1.0’s file name', () => {
  assert(parseGpx(`<gpx><trk><name>Rec</name><trkseg/></trk><rte><name>Plan</name><rtept lat="47" lon="8"/><rtept lat="47.1" lon="8.1"/></rte></gpx>`)!.name === 'Plan');
  assert(parseGpx(`<gpx><metadata><author><name>Max</name></author></metadata><trk><trkseg>${P2}</trkseg></trk></gpx>`)!.name === '');
  assert(parseGpx(`<gpx><trk><extensions><x:c>M</x:c></extensions><name>Garmin</name><trkseg>${P2}</trkseg></trk></gpx>`)!.name === 'Garmin');
  assert(parseGpx(`<gpx version="1.0"><name>Napf</name><trk><trkseg>${P2}</trkseg></trk></gpx>`)!.name === 'Napf');
  const c = parseGpx(`<gpx><!-- <name>Old</name> <trkpt lat="10" lon="10"/> --><trk><name>Real</name><trkseg>${P2}</trkseg></trk></gpx>`)!;
  assert(c.name === 'Real' && c.points.length === 2, JSON.stringify(c));
});
test('GPX: namespace prefixes, spaces in closing tags, comma heights, no-fix points, CDATA kept as written', () => {
  const g = parseGpx(`<gpx:gpx xmlns:gpx="x"><gpx:trk><gpx:name><![CDATA[A &amp; B]]></gpx:name><gpx:trkseg>
    <gpx:trkpt lat="47" lon="8"><gpx:ele >1000,5</gpx:ele ></gpx:trkpt ><gpx:trkpt lat="0" lon="0"/><gpx:trkpt lat="47.1" lon="8.1"/></gpx:trkseg></gpx:trk></gpx:gpx>`)!;
  assert(g.points.length === 2 && g.points[0][2] === 1000.5 && g.name === 'A &amp; B', JSON.stringify(g));
  const a = parseGpx(`<g:gpx><g:metadata><g:author><g:name>Max</g:name></g:author></g:metadata><g:trk><g:trkseg>${P2}</g:trkseg></g:trk></g:gpx>`)!;
  assert(a.name === '', a.name);
});
test('GPX: runs of unclosed <trkpt and <ele cost one pass, not one each', () => {
  const t0 = performance.now();
  parseGpx('<gpx><trk><trkseg>' + '<trkpt '.repeat(100000) + '</trkseg></trk></gpx>');
  parseGpx('<gpx><trk><trkseg><trkpt lat="47" lon="8.1">' + '<ele '.repeat(100000) + '</trkpt>' + P2 + '</trkseg></trk></gpx>');
  assert(performance.now() - t0 < 1000, `${Math.round(performance.now() - t0)} ms`);
});
test('GPX names: self-closing links and metadata, spaced end tags, CDATA with "<!--" or in parts, hyphenated tags', () => {
  const n = (body: string) => parseGpx(`<gpx>${body}<trk><trkseg>${P2}</trkseg></trk></gpx>`)?.name;
  assert(n('<metadata><link href="a"/><name>Gurten</name><link href="b"><text>B</text></link></metadata>') === 'Gurten');
  assert(n('<metadata/><wpt lat="47" lon="8"><name>Parking</name></wpt>') === '');
  assert(n('<metadata><time>t</time></metadata ><wpt lat="47" lon="8"><name>Parking</name></wpt>') === '');
  assert(n('<metadata><desc><![CDATA[Note <!-- unfinished]]></desc><name>Rigi</name></metadata>') === 'Rigi');
  assert(n('<metadata><name>Tour: <![CDATA[A & B]]> &amp; C</name></metadata>') === 'Tour: A & B & C');
  assert(n('<metadata><x:name-en>Wrong</x:name-en><name>Right</name></metadata>') === 'Right');
  assert(parseGpx(`<g:gpx version="1.0"><g:wpt lat="47" lon="8"><g:name>Parking</g:name></g:wpt><g:trk><g:trkseg>${P2}</g:trkseg></g:trk></g:gpx>`)!.name === '');
});
test('GPX: points written inside CDATA (a description’s HTML, a pasted track) are not the hike’s', () => {
  const g = parseGpx(`<gpx><metadata><desc><![CDATA[<trkpt lat="10" lon="10"/>]]></desc></metadata><trk><name><![CDATA[Real]]></name>
    <trkseg><trkpt lat="47" lon="8"><desc><![CDATA[<p>see <trkpt lat="40" lon="2"></trkpt></p>]]></desc></trkpt><trkpt lat="47.01" lon="8.01"/></trkseg></trk>
    <extensions><![CDATA[<trkpt lat="45" lon="5"/><trkpt lat="45.1" lon="5.1"/>`)!;
  assert(g.name === 'Real' && g.points.length === 2 && g.points[0][1] === 47 && g.points[1][1] === 47.01, JSON.stringify(g));
});
test('GPX: CDATA is text: a pasted track’s name in a description is not the hike’s; a height in parts is whole', () => {
  const g = parseGpx(`<gpx><metadata><desc><![CDATA[<trk><name>Old hike</name>]]></desc></metadata><trk><name>Real</name>
    <trkseg><trkpt lat="47" lon="8"><ele>5<![CDATA[00]]></ele></trkpt><trkpt lat="47.01" lon="8.01"/></trkseg></trk></gpx>`)!;
  assert(g.name === 'Real' && g.points[0][2] === 500, JSON.stringify(g));
  assert(parseGpx(`<gpx><metadata><desc><![CDATA[<trk><name>Old hike</name>]]></desc></metadata><trk><trkseg>${P2}</trkseg></trk></gpx>`)!.name === '');
});
test('GPX: a big file of many comments and CDATA sections is read in one pass', () => {
  const pts = Array.from({ length: 4000 }, (_, i) => `<!-- c ${i} --><trkpt lat="47.${i}" lon="8"><desc><![CDATA[d]]></desc></trkpt>`).join('');
  const t0 = performance.now();
  const g = parseGpx('<gpx><trk><trkseg>' + pts + '<!-- x -->'.repeat(60000) + '</trkseg></trk></gpx>')!;
  assert(g.points.length === 4000, String(g.points.length));
  assert(performance.now() - t0 < 1000, `${Math.round(performance.now() - t0)} ms`);
});
test('decodeGpx: UTF-16 with its mark, ISO-8859-1 as declared, UTF-8 otherwise', () => {
  const s = '<gpx><trk><name>Grüebli</name></trk></gpx>';
  const le = new Uint8Array(2 + s.length * 2); le[0] = 0xff; le[1] = 0xfe;
  for (let i = 0; i < s.length; i++) le[2 + i * 2] = s.charCodeAt(i);
  assert(decodeGpx(le) === s, decodeGpx(le));
  const latin = '<?xml version="1.0" encoding="ISO-8859-1"?>' + s;
  assert(decodeGpx(Uint8Array.from(latin, (c) => c.charCodeAt(0))) === latin);
  assert(decodeGpx(new TextEncoder().encode(s)) === s);
  const lying = '<?xml version="1.0" encoding="utf-16"?>' + s; // .NET: declared UTF-16, saved as UTF-8
  assert(decodeGpx(new TextEncoder().encode(lying)) === lying);
});
test('routeSign: number and kind from the id, none for a GPX hike', () => {
  assert(JSON.stringify(routeSign('s:2.09')) === '{"n":2,"kind":"National"}');
  assert(routeSign('s:38.01')!.kind === 'Regional' && routeSign('s:379.00')!.kind === 'Local');
  assert(routeSign('g:abc') === null && routeSign('s:x') === null);
});
test('splitTitle: name and stretch, brackets inside the stretch kept', () => {
  const t = splitTitle('Gantrisch-Panoramaweg (Plaffeien (Zollhaus) - Gurnigelbad)');
  assert(t.name === 'Gantrisch-Panoramaweg' && t.stretch === 'Plaffeien (Zollhaus) – Gurnigelbad', JSON.stringify(t));
  assert(splitTitle('Aareweg').stretch === '' && splitTitle('(Only brackets)').name === '(Only brackets)');
  assert(splitTitle('Säntis (2502 m)').name === 'Säntis (2502 m)' && splitTitle('Track (1)').stretch === '');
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
  const flat: HikePoint[] = [[8, 47], [8.1, 47.1], [8.2, 47.2]];
  assert(thinHike(flat, 1).length === 1 && thinHike(flat, 0).length === 0, 'thinHike to one point or none ends');
});
test('thinHike keeps the file’s heights when the picks land on points without one', () => {
  // 8,995 points, every 6th without a height from the first: thin's every-6th pick would keep none
  const pts = Array.from({ length: 8995 }, (_, i): HikePoint => i % 6 ? [8, 47 + i / 1e5, 500 + i / 10] : [8, 47 + i / 1e5]);
  const t = thinHike(pts, 1500);
  assert(t.length === 1500 && t[0][1] === pts[0][1] && t[1499][1] === pts[8994][1], 'ends kept');
  assert(t.every((p) => p[2] != null && Math.abs(p[2] - (500 + (p[1] - 47) * 1e4)) < 1), 'every pick has a height from beside it');
  const flat: HikePoint[] = Array.from({ length: 3000 }, (_, i) => [8, 47 + i / 1e5]);
  assert(thinHike(flat, 1500).every((p) => p.length === 2), 'none made up');
});
test('ownHeights picks among the heights there are, not among the gaps', () => {
  // 1,496 points, every 5th after the first without a height: thin's every-5th pick would keep one
  const pts = Array.from({ length: 1496 }, (_, i): HikePoint => i && i % 5 === 0 ? [8, 47] : [8, 47, 500 + i]);
  const hs = ownHeights(pts);
  assert(hs.length === 300 && hs.every(Number.isFinite), `${hs.filter(Number.isFinite).length} of ${hs.length}`);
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
test('hiking time (DIN 33466): flat, steep, rounded to 5 min', () => {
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
