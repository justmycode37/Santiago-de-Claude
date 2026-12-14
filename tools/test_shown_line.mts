// Tests for the engine's line as the page reads and writes one (src/shown-line.ts): the category and number of a
// ride, a departure and a vehicle, and the label on the badge. The lines are the three-country engine's own, as its
// Departures gave them on 2026-12-14 (docs/dach/app-identity.md, "Against the three-country engine"). Offline; exit
// code 1 on any failure.
//
//   node tools/test_shown_line.mts
import { lineLabel, lineParts } from '../src/shown-line.ts';
import { categoryMode } from '../src/line-colors.ts';

let passed = 0, failed = 0;
const check = (ok: unknown, what: string) => { if (ok) passed++; else failed++; console.log('  ' + (ok ? 'ok  ' : 'FAIL') + '  ' + what); };
const RAIL = 1, TRAM = 2, BUS = 3, METRO = 4, BOAT = 5;
/** [mode, category, name, the label, the page's kind of vehicle, the train number a departure has (or none)] */
type Row = [number, string, string, string, string, string?];
const written = (r: Row, number?: string) => { const p = lineParts({ mode: r[0], category: r[1], name: r[2] });
  const road = r[0] === BUS || r[0] === TRAM;
  return { label: lineLabel(number == null ? p : { ...p, number: p.number || (road ? '' : number) }), kind: categoryMode(p.category), parts: p }; };

// ---- Switzerland: as it has always been read
const SWISS: Row[] = [[RAIL, 'IC', 'IC8', 'IC 8', 'train'], [RAIL, 'IR', 'IR15', 'IR 15', 'train'], [RAIL, 'S', 'S7', 'S7', 'train'], [RAIL, 'RE', 'RE24', 'RE 24', 'train'],
  [RAIL, 'EC', 'EC', 'EC', 'train'], [RAIL, 'R', 'R', 'R', 'train'], [RAIL, 'SN', 'SN1', 'SN1', 'train'], [TRAM, 'T', '9', '9', 'tram'], [BUS, 'B', '31', '31', 'bus'],
  [BUS, 'B', 'N8', 'N8', 'bus'], [BUS, 'B', '000063', '63', 'bus'], [METRO, 'M', 'M2', 'M 2', 'tram'], [BOAT, 'BAT', 'BAT', 'BAT', 'boat'], [RAIL, 'PE', 'PE', 'PE', 'train']];
for (const r of SWISS) { const w = written(r); check(w.label === r[3] && w.kind === r[4] && !w.parts.label, `Swiss: ${r[2] || r[1]} (${r[1]}) is written "${r[3]}", a ${r[4]} (got "${w.label}", ${w.kind})`); }
check(JSON.stringify(lineParts({ mode: RAIL, category: 'IC', name: 'IC1' })) === '{"category":"IC","number":"1"}', 'IC1: IC and 1, nothing else');
check(JSON.stringify(lineParts({ mode: BUS, category: 'B', name: '31' })) === '{"category":"B","number":"31"}', 'the bus 31: B and 31');
check(JSON.stringify(lineParts(null)) === '{"category":"","number":""}' && lineLabel(lineParts(undefined)) === '', 'no line at all: nothing, as before');

// ---- Germany and Austria: the feeds have no categories, the engine takes the letters the name starts with
const DACH: Row[] = [
  // trains by their line
  [RAIL, 'ICE', '12', 'ICE 12', 'train'], [RAIL, 'RE', 'RE1', 'RE 1', 'train'], [RAIL, 'RB', 'RB14', 'RB 14', 'train'], [RAIL, 'S', 'S5', 'S5', 'train'], [RAIL, 'MEX', 'MEX16', 'MEX 16', 'train'],
  [RAIL, 'CJX', 'CJX9', 'CJX 9', 'train'], [RAIL, 'REX', 'REX1', 'REX 1', 'train'], [RAIL, 'IC', '91N', 'IC 91N', 'train'], [RAIL, 'WB', 'WB1-W', 'WB 1-W', 'train'], [RAIL, 'RE', 'RE14a', 'RE 14a', 'train'],
  [RAIL, 'R', '7', 'R 7', 'train'], [RAIL, 'FLX', 'FLX10', 'FLX 10', 'train'],
  // a train whose letters the page knows no kind for: its name, and a train still
  [RAIL, 'FEX', 'FEX', 'FEX', 'train'], [RAIL, 'THA', 'THA', 'THA', 'train'], [RAIL, 'SLB', 'SLB', 'SLB', 'train'], [RAIL, 'DRF', 'DRF', 'DRF', 'train'],
  // trams and buses: the name as it stands, and the engine's kind (M is no metro, K no boat)
  [TRAM, 'M', 'M5', 'M5', 'tram'], [TRAM, 'T', '18', '18', 'tram'], [TRAM, 'O', 'O', 'O', 'tram'], [TRAM, 'STB', 'STB', 'STB', 'tram'],
  [BUS, 'M', 'M41', 'M41', 'bus'], [BUS, 'N', 'N60', 'N60', 'bus'], [BUS, 'K', 'K', 'K', 'bus'], [BUS, 'F', 'F', 'F', 'bus'], [BUS, 'B', '69A', '69A', 'bus'], [BUS, 'B', '147', '147', 'bus'],
  [BUS, 'B', 'Lufthansa Express Bus', 'Lufthansa Express Bus', 'bus'], [BUS, 'EV', 'EV3', 'EV3', 'bus'],
  [METRO, 'U', 'U5', 'U5', 'tram'], [BOAT, 'KAT', 'KAT', 'KAT', 'boat'],
];
for (const r of DACH) { const w = written(r); check(w.label === r[3] && w.kind === r[4], `${r[2]} (${r[1]}, mode ${r[0]}) is written "${r[3]}", a ${r[4]} (got "${w.label}", ${w.kind})`); }

// ---- a departure of a train without a line number: its train number, which may have the category in it already
const NUMBERED: Row[] = [[RAIL, 'IC', 'IC', 'IC 747', 'train', 'IC 747'], [RAIL, 'NJ', 'NJ', 'NJ 420', 'train', 'NJ 420'], [RAIL, 'NJ', 'NJ', 'NJ 403', 'train', '000403'], [RAIL, 'EC', 'EC', 'EC 96', 'train', '96'],
  [RAIL, 'RJX', 'RJX', 'RJX 764', 'train', 'RJX 764'], [RAIL, 'ICE', '12', 'ICE 12', 'train', '000273'], [RAIL, 'S', 'S80', 'S80', 'train', 'S 25064'], [RAIL, 'IR', 'IR75', 'IR 75', 'train', '2138'],
  [RAIL, 'SLB', 'SLB', 'SLB', 'train', 'SLB 67'], [BUS, 'K', 'K', 'K', 'bus', ''], [TRAM, 'M', 'M8', 'M8', 'tram', '']];
for (const r of NUMBERED) { const w = written(r, r[5]); check(w.label === r[3] && w.kind === r[4], `a departure of ${r[2]} (${r[1]}), train number "${r[5]}": "${r[3]}" (got "${w.label}")`); }

// ---- the label alone
check(lineLabel({ category: 'IC', number: 'IC' }) === 'IC' && lineLabel({ category: 'ic', number: 'IC 5' }) === 'IC 5', 'the category is written once');
check(lineLabel({ category: 'R', number: 'RE5' }) === 'R RE5' && lineLabel({ category: 'S', number: 'SEV' }) === 'SSEV', 'a number that only starts with the same letters is a number');
check(lineLabel({ category: 'B', number: '?' }) === 'B' && lineLabel({ category: '', number: '12' }) === '12' && lineLabel({}) === '', 'no number, no category');
check(lineLabel({ category: 'R', number: 'FEX', label: 'FEX' }) === 'FEX', 'what a line is written as, where it says so');

console.log('\n' + passed + ' passed, ' + failed + ' failed');
process.exit(failed ? 1 : 0);
