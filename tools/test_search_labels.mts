// Tests for swisstopo's search labels as search results (src/app/search.ts parseResult()): the name, and where it is
// (the municipalities after the name's " - ", also when the name itself has one). The labels are as the SearchServer
// gives them (api3.geo.admin.ch, type=locations). Offline; exit code 1 on any failure.
//
//   node --experimental-test-module-mocks tools/test_search_labels.mts
import { mock } from 'node:test';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };

const [major, minor] = process.versions.node.split('.').map(Number);
const hasExports = major > 25 || (major === 25 && minor >= 9) || (major === 24 && minor >= 15);
const maplibre = { Marker: class {} };
mock.module('maplibre-gl', (hasExports ? { exports: maplibre } : { namedExports: maplibre }) as Parameters<typeof mock.module>[1]);
(globalThis as Record<string, unknown>).document = { getElementById: () => ({ querySelector: () => ({}) }), createElement: () => ({ setAttribute: () => {} }) };

// (imported by a URL tsc does not follow: the page modules behind it are checked with the DOM's types, not Node's)
const { parseResult }: { parseResult(a: { label: string; origin: string; objectclass?: string }): { title: string; subtitle: string } } =
  await import(new URL('../src/app/search.ts', import.meta.url).href);
const gaz = (label: string) => parseResult({ label, origin: 'gazetteer' });

const quarter = gaz('<i>Quartier</i> <b>Bahnhof - Werft</b> (LU) - Luzern');
check(quarter.title === 'Bahnhof - Werft', `a name with " - " keeps it (${quarter.title})`);
check(/Luzern/.test(quarter.subtitle) && !/Werft/.test(quarter.subtitle), `…and is in Luzern, not "Werft" (${quarter.subtitle})`);
const aare = gaz('<i>Fliessgewaesser</i> <b>Aare</b> (BE) - Unterseen,Ringgenberg (BE),Interlaken');
check(/Unterseen \+2/.test(aare.subtitle), `the first municipality and how many more (${aare.subtitle})`);
const exit = gaz('<i>Ausfahrt</i> <b>St. Gallen-Winkeln</b> (SG) - St. Gallen');
check(/St\. Gallen/.test(exit.subtitle) && exit.title === 'St. Gallen-Winkeln', `a name with a plain hyphen (${exit.title} · ${exit.subtitle})`);
const amp = gaz('<i>Schul- und Hochschulareal</i> <b>Privatschule SchülerIn & Co.</b> (LU) - Ebikon');
check(amp.title === 'Privatschule SchülerIn & Co.' && /Ebikon/.test(amp.subtitle), `an "&" as swisstopo gives it, raw (${amp.title} · ${amp.subtitle})`);
const blonay = gaz('<i>Ort</i> <b>St-Légier-La Chiésaz</b> (VD) - Blonay - Saint-Légier');
check(/Blonay - Saint-Légier/.test(blonay.subtitle), `a municipality with " - " is whole (${blonay.subtitle})`);
const many = gaz('<i>Region</i> <b>Lavaux</b> (VD) - Blonay - Saint-Légier,Vevey,Montreux');
check(/Blonay - Saint-Légier \+2/.test(many.subtitle), `…also among others (${many.subtitle})`);
const noCanton = gaz('<i>Ort</i> <b>Foo</b> - Bar');
check(/Bar/.test(noCanton.subtitle), `a label without a canton keeps its municipality (${noCanton.subtitle})`);

console.log(`${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
