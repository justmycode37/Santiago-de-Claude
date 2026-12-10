// Tests for the Cassie add-on's parts that need no page (src/extensions/cassie/protocol.ts): where its server is, the
// messages it reads, WAV, speech detection and the orb's figure for a card. Offline; exit code 1 on any failure.
//
//   node tools/test_cassie.mts
import {
  cassieAddress, encodeWav, figureFor, readMessage, reconnectDelayMs, resample, rms, SpeechDetector, type Card,
} from '../src/extensions/cassie/protocol.ts';
import { readFigureSpec } from '../src/extensions/cassie/orb/figures/spec.ts';
import { buildFigure } from '../src/extensions/cassie/orb/figures/figure.ts';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

console.log('where the server is');
check(cassieAddress('', undefined) === 'ws://127.0.0.1:8787/ws', 'no config: the server on this machine');
check(cassieAddress('', { cassieUrl: 'https://cassie.example.ch/' }) === 'wss://cassie.example.ch/ws', 'config.js names it, https → wss');
check(cassieAddress('', { cassieUrl: '' }) === null, "config.js '' switches it off");
check(cassieAddress('?cassie=off', undefined) === null, '?cassie=off switches it off');
check(cassieAddress('?cassie=http://localhost:9000', { cassieUrl: 'https://cassie.example.ch' }) === 'ws://localhost:9000/ws', 'a link may pick one on this machine');
check(cassieAddress('?cassie=https://evil.example', { cassieUrl: 'https://cassie.example.ch' }) === 'wss://cassie.example.ch/ws', "a link may not pick someone else's");
check(cassieAddress('?cassieToken=a b', undefined) === 'ws://127.0.0.1:8787/ws?token=a%20b', 'the token goes along');

console.log('reaching it again');
check(reconnectDelayMs(0, () => 0.5) === 1000 && reconnectDelayMs(3, () => 0.5) === 8000, '1 s, then doubling');
check(reconnectDelayMs(20, () => 1) === 15000 && reconnectDelayMs(20, () => 0) === 10500, 'at most 15 s, spread down to 70 %');

console.log('messages');
check(readMessage('nonsense') === null && readMessage('{"type":"say","turn":"x","text":"a","audio":null}') === null, 'malformed is dropped');
const ui = readMessage(JSON.stringify({ type: 'ui', turn: 2, cards: [{ type: 'info', title: 't', body: 'b' }, { type: 'evil' }] }));
check(!!ui && ui.type === 'ui' && ui.cards.length === 1, 'unknown cards are left out');
check(readMessage('{"type":"done","turn":3}')?.type === 'done', 'done');

console.log('sound');
{
  const x = new Float32Array(48000).map((_, i) => Math.sin(i / 10) * 0.5);
  const y = resample(x, 48000);
  check(y.length === 16000, '48 kHz → 16 kHz keeps the length in time');
  const wav = encodeWav(new Float32Array([0, 1, -1, 2]));
  const v = new DataView(wav.buffer);
  check(String.fromCharCode(...wav.subarray(0, 4)) === 'RIFF' && v.getUint32(24, true) === 16000 && wav.length === 44 + 8, 'a 16 kHz 16-bit WAV');
  check(v.getInt16(46, true) === 32767 && v.getInt16(48, true) === -32767 && v.getInt16(50, true) === 32767, 'samples clipped to ±1');
  check(Math.abs(rms(new Float32Array([0.5, -0.5])) - 0.5) < 1e-9, 'loudness');
}

console.log('speech detection');
{
  const d = new SpeechDetector();
  const run = (level: number, ms: number, raise = 1) => { const out: string[] = []; for (let t = 0; t < ms; t += 20) { const e = d.feed(level, 20, raise); if (e) out.push(e); } return out; };
  run(0.003, 2000);
  check(run(0.1, 600).join() === 'start', 'speech starts after a moment of loudness');
  check(run(0.003, 1000).join() === 'end', 'and ends after a pause');
  run(0.1, 140);
  check(run(0.003, 1000).join() === 'short', 'a knock is too short to be a question');
  check(run(0.03, 600, 3).join() === '', 'while Cassie speaks the bar is higher');
  d.reset();
  check(run(0.08, 8000).join() === 'start,short', 'a steady noise (a train) is not a question');
  check(d.threshold() > 0.08 && run(0.08, 3000).join() === '', 'and raises the bar');
}

console.log('the orb’s figures');
{
  const conn: Card = { type: 'connections', title: 'Verbindungen', from: null, to: { name: 'Zürich HB', lat: 47.4, lon: 8.5 },
    items: [{ dep: '08:18', arr: '09:28', dep_ts: 0, minutes: 70, transfers: 0, delay: 0, platform: '7', lines: ['IC 1'], categories: ['IC'], board: 'Bern' }] };
  const deps: Card = { type: 'departures', title: 'Abfahrten', stop: null, items: [{ time: '08:03', ts: 0, line: 'T 9', category: 'T', to: 'Wankdorf', platform: 'B', delay: 0 }] };
  const cards: Card[] = [conn, deps, { type: 'info', id: 'dog', title: 'SBB', body: '…' }, { type: 'handover', title: 'Notruf', numbers: [] }];
  for (const c of cards) {
    const spec = readFigureSpec(figureFor(c));
    check(!!spec && buildFigure(spec).dots.length > 50, `${c.type}: a figure the orb can draw`);
  }
  const f = figureFor(conn);
  check(!!f && f.kind === 'amount' && f.text === '08:18' && f.icon === 'train', 'a journey: when it leaves, by train');
  const g = figureFor(deps);
  check(!!g && g.kind === 'icon' && g.name === 'tram', 'departures: a tram');
}

console.log(`\n${passed} passed, ${failed} failed`);
if (failed) process.exit(1);
