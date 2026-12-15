// Tests for the word of a boarding point (src/platform-word.ts): the engine's noun of the quay where it gives one,
// the kind of vehicle where it gives none; and the country of its stop, which it is translated by. The quays are the three-country engine's own, as its Departures gave
// them on 2026-12-14 (docs/stop-positions.md, "The word for a boarding point"). Offline; exit code 1 on any failure.
//
//   node tools/test_platform_word.mts
import { kindWord, platformWordOf } from '../src/platform-word.ts';
import type { VehicleKind } from '../src/vehicle-kind.ts';
import { QuayNoun } from '../src/gen/kante/v1/engine_api.js';
import { categoryMode } from '../src/line-colors.ts';

let passed = 0, failed = 0;
const check = (ok: unknown, what: string) => { if (ok) passed++; else failed++; console.log('  ' + (ok ? 'ok  ' : 'FAIL') + '  ' + what); };
const KINDS: VehicleKind[] = ['train', 'tram', 'bus', 'boat', 'cable'];

// The engine's noun is the word, whatever stops there
for (const kind of KINDS) {
  check(platformWordOf({ noun: QuayNoun.TRACK }, kind).word === 'Platform', `a track is a platform (${kind})`);
  check(platformWordOf({ noun: QuayNoun.BAY }, kind).word === 'Bay', `a bay is a bay (${kind})`);
  check(platformWordOf({ noun: QuayNoun.PIER }, kind).word === 'Pier', `a pier is a pier (${kind})`);
}
// No noun of a sign: the kind of vehicle
const BY_KIND: Record<VehicleKind, string> = { train: 'Platform', cable: 'Platform', boat: 'Pier', tram: 'Bay', bus: 'Bay' };
for (const kind of KINDS) {
  check(kindWord(kind) === BY_KIND[kind], `by the kind of vehicle alone: ${kind}`);
  for (const [name, quay] of [['no quay', null], ['none given', undefined], ['no noun', {}], ['unspecified', { noun: QuayNoun.UNSPECIFIED }],
    ['known only as the stop', { noun: QuayNoun.STOP }], ['an edge without a name', { noun: QuayNoun.EDGE }]] as const) {
    check(platformWordOf(quay, kind).word === BY_KIND[kind], `${name}: by the kind of vehicle (${kind})`);
  }
}
// As the engine gave them. [where, the line's category, the quay's noun, the word, the word the line's kind alone gave]
const SEEN: [string, string, QuayNoun, string, string][] = [
  ['Wien Hauptbahnhof, U1, "2"', 'U', QuayNoun.TRACK, 'Platform', 'Bay'],
  ['München Marienplatz, U6, "51"', 'U', QuayNoun.TRACK, 'Platform', 'Bay'],
  ['Renens VD, gare, M1, "61/62"', 'M', QuayNoun.TRACK, 'Platform', 'Bay'],
  ['Zürich, Hegibachplatz, trams 4 and 5, "A" and "B" (the Forchbahn\'s tracks too)', 'T', QuayNoun.TRACK, 'Platform', 'Bay'],
  ['Bern, Zytglogge, tram 6, "F"', 'T', QuayNoun.BAY, 'Bay', 'Bay'],
  ['Zürich Stadelhofen, Bahnhof, tram 4, "A"', 'T', QuayNoun.BAY, 'Bay', 'Bay'],
  ['Berlin Hbf, RE 1, "11"', 'RE', QuayNoun.TRACK, 'Platform', 'Platform'],
  ['Basel Bad Bf, RE 7, "9"', 'RE', QuayNoun.TRACK, 'Platform', 'Platform'],
  ['Zürich Bürkliplatz (See), a boat, "5"', 'BAT', QuayNoun.PIER, 'Pier', 'Pier'],
  ['Konstanz Bahnhof, a Swiss train the engine has no platform for', 'S', QuayNoun.STOP, 'Platform', 'Platform'],
  ['Bern, Bahnhof, bus 10, "L"', 'B', QuayNoun.BAY, 'Bay', 'Bay'],
];
for (const [where, category, noun, word, before] of SEEN) {
  check(platformWordOf({ noun }, categoryMode(category)).word === word && kindWord(categoryMode(category)) === before, `${where}: ${word}${word === before ? '' : ' (by the line alone: ' + before + ')'}`);
}

// The stop's country comes with the word: from the boarding point's station, else its own ids; the caller's if given
check(platformWordOf({ noun: QuayNoun.TRACK, stationId: 'st:Parentch:1:sloid:7000' }, 'train').country === 'ch', 'Bern: Switzerland');
check(platformWordOf({ noun: QuayNoun.TRACK, stationId: 'st:de:11000:900003201' }, 'train').country === 'de', 'Berlin Hbf: Germany');
check(platformWordOf({ noun: QuayNoun.BAY, stationId: 'st:at:49:1349' }, 'bus').country === 'at', 'a stop in Vienna: Austria');
check(platformWordOf({ noun: QuayNoun.BAY, sloid: 'ch:1:sloid:7000:1:1' }, 'bus').country === 'ch', 'by the boarding point\'s own id where the station is not given');
check(platformWordOf({ noun: QuayNoun.TRACK }, 'train').country === null && platformWordOf(null, 'train').country === null, 'none known: none');
check(platformWordOf({ noun: QuayNoun.TRACK }, 'train', 'at').country === 'at', 'the caller\'s (a board: its station\'s)');

console.log('\n' + passed + ' passed, ' + failed + ' failed');
process.exit(failed ? 1 : 0);
