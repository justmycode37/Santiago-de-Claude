// The ways to pay for a journey and which pass covers it (src/ticket-options.ts): which fare network a trip lies in,
// the options offered (the SBB deep link first), and what to say of the traveller's GA, Half Fare and regional pass.
// Pure functions, offline. Exit code 1 on any failure.
//
//   node tools/test_ticket_options.mts
import { PRICING_HISTORY } from '../src/pricing-history.ts';
import { useBackend } from '../src/store.ts';
import { NETWORKS, coverage, gaCovers, networkById, networkOf, swissStation, ticketOptions, type LonLat } from '../src/ticket-options.ts';

let passed = 0, failed = 0;
const check = (ok: boolean, what: string) => { if (ok) passed++; else failed++; console.log(`  ${ok ? 'ok  ' : 'FAIL'}  ${what}`); };
const at = (lat: number, lon: number): LonLat => [lon, lat];
const SPOTS = {
  zuerich: at(47.378, 8.54), winterthur: at(47.5, 8.724), uster: at(47.35, 8.72),
  bern: at(46.949, 7.439), biel: at(47.135, 7.247), solothurn: at(47.208, 7.537), burgdorf: at(47.06, 7.627),
  basel: at(47.547, 7.59), liestal: at(47.484, 7.734),
  geneve: at(46.21, 6.142), lausanne: at(46.517, 6.629), nyon: at(46.383, 6.239), montreux: at(46.43, 6.91), aigle: at(46.318, 6.97),
  lugano: at(46.005, 8.947), bellinzona: at(46.196, 9.024), locarno: at(46.172, 8.8),
  stgallen: at(47.423, 9.369), rorschach: at(47.478, 9.488),
  luzern: at(47.05, 8.31), sarnen: at(46.896, 8.246), engelberg: at(46.82, 8.405),
  fribourg: at(46.803, 7.151), bulle: at(46.617, 7.057), chatel: at(46.527, 6.904), payerne: at(46.82, 6.938),
  stmoritz: at(46.498, 9.846), samedan: at(46.534, 9.878),
  zug: at(47.174, 8.517), baden: at(47.476, 8.306), thun: at(46.757, 7.629), flamatt: at(46.891, 7.3), konstanz: at(47.659, 9.176),
};

console.log('network of a trip');
const is = (pts: LonLat[], id: string | null) => (networkOf(pts)?.id ?? null) === id;
check(is([SPOTS.zuerich, SPOTS.winterthur], 'zvv') && is([SPOTS.zuerich, SPOTS.uster, SPOTS.winterthur], 'zvv'), 'Zürich HB – Winterthur is the ZVV');
check(is([SPOTS.bern, SPOTS.burgdorf, SPOTS.solothurn], 'libero') && is([SPOTS.bern, SPOTS.biel], 'libero'), 'Bern, Burgdorf, Solothurn and Biel are Libero');
check(is([SPOTS.basel, SPOTS.liestal], 'tnw'), 'Basel – Liestal is the TNW');
check(is([SPOTS.geneve], 'unireso'), 'Geneva is Unireso');
check(is([SPOTS.lausanne, SPOTS.nyon, SPOTS.montreux, SPOTS.aigle], 'mobilis'), 'Lausanne, Nyon, Montreux and Aigle are Mobilis');
check(is([SPOTS.lugano, SPOTS.bellinzona, SPOTS.locarno], 'arcobaleno'), 'Lugano, Bellinzona and Locarno are Arcobaleno');
check(is([SPOTS.stgallen, SPOTS.rorschach], 'ostwind'), 'St. Gallen – Rorschach is Ostwind');
check(is([SPOTS.luzern, SPOTS.sarnen, SPOTS.engelberg], 'passepartout'), 'Lucerne, Sarnen and Engelberg are Passepartout');
check(is([SPOTS.fribourg, SPOTS.bulle, SPOTS.payerne], 'frimobil'), 'Fribourg, Bulle and Payerne are Frimobil');
check(is([SPOTS.stmoritz, SPOTS.samedan], 'engadin'), 'St. Moritz – Samedan is the Engadin');
check(is([SPOTS.zuerich, SPOTS.bern], null) && is([SPOTS.zuerich, SPOTS.baden], null), 'a trip in two networks, or one that leaves the network, is in none');
check(is([SPOTS.zug], null) && is([SPOTS.thun], null) && is([SPOTS.flamatt], null) && is([SPOTS.chatel], null) && is([SPOTS.konstanz], null), 'places at an edge, or outside, are in none (not claimed)');
// the towns at an edge that a rectangle used to take: over the border, or the next network's
const EDGES: [string, LonLat][] = [
  ['Annemasse', at(46.193, 6.236)], ['Gaillard', at(46.185, 6.207)], ['Ferney-Voltaire', at(46.256, 6.108)], ['Saint-Julien-en-Genevois', at(46.144, 6.081)],
  ['Chens-sur-Léman', at(46.324, 6.273)], ['Yvoire', at(46.37, 6.326)], ['Thonon-les-Bains', at(46.371, 6.479)], ['Évian-les-Bains', at(46.401, 6.59)],
  ['Le Bouveret', at(46.383, 6.857)], ['Vouvry', at(46.337, 6.889)], ['Divonne-les-Bains', at(46.357, 6.14)], ['Jougne', at(46.763, 6.394)],
  ['Saint-Louis', at(47.59, 7.56)], ['EuroAirport', at(47.6, 7.529)], ['Weil am Rhein', at(47.595, 7.62)], ['Grenzach-Wyhlen', at(47.545, 7.67)],
  ['Hégenheim', at(47.561, 7.523)], ['Leymen', at(47.497, 7.483)],
  ['Arcisate', at(45.86, 8.87)], ['Porto Ceresio', at(45.905, 8.9)], ['Lavena Ponte Tresa', at(45.96, 8.86)], ['Maslianico', at(45.843, 9.046)],
  ['Oria (Valsolda)', at(46.035, 9.04)], ['Curiglia', at(46.06, 8.8)],
  ['Sins', at(47.19, 8.39)], ['Merlischachen', at(47.067, 8.4)], ['Küssnacht', at(47.085, 8.44)],
  ['Laupen', at(46.904, 7.24)], ['Gümmenen', at(46.944, 7.24)], ['Albligen', at(46.853, 7.265)],
  ['Preda', at(46.588, 9.774)], ['Bivio', at(46.469, 9.651)], ['Julierpass', at(46.472, 9.73)],
];
const claimed = EDGES.filter(([, p]) => networkOf([p]) !== null).map(([name, p]) => `${name} (${networkOf([p])!.id})`);
check(claimed.length === 0, `the towns over the border, and the next network's, are in none ${claimed.join(', ')}`);
check(is([SPOTS.geneve, EDGES[0][1]], null) && is([SPOTS.basel, EDGES[14][1]], null), 'a trip on from Geneva to Annemasse, or from Basel to Weil am Rhein: none');
check(is([], null) && is([[NaN, 47]], null) && is([SPOTS.zuerich, [8.5, NaN]], null), 'no points, or one that is not a position: none');
// the rectangles must not overlap, or a point could be two networks' (networkOf would then name none of them)
const overlap = (a: (typeof NETWORKS)[number], b: (typeof NETWORKS)[number]) => a.boxes.some((p) => b.boxes.some((q) => p.s <= q.n && q.s <= p.n && p.w <= q.e && q.w <= p.e));
const clashes = NETWORKS.flatMap((a, i) => NETWORKS.slice(i + 1).filter((b) => overlap(a, b)).map((b) => `${a.id}/${b.id}`));
check(clashes.length === 0, `no two networks' rectangles overlap ${clashes.join(', ')}`);
check(NETWORKS.every((n) => /^https:\/\/[^\s]+$/.test(n.url) && networkById(n.id) === n) && new Set(NETWORKS.map((n) => n.id)).size === NETWORKS.length, 'every network has its own id and an https link');
check(networkById('zvv')?.name === 'ZVV' && networkById('x') === undefined && networkById(undefined) === undefined, 'a network by its id');

console.log('the options');
const sbb = 'https://www.sbb.ch/en/offer?stops=Bern_I8507000~Zürich_I8503000&day=2026-12-16&time=08_02&moment=dep&trip=0_0';
const none = ticketOptions(sbb, null), zvv = ticketOptions(sbb, networkById('zvv')!);
check(none[0].id === 'sbb' && none[0].url === sbb, 'SBB first, with the deep link as it was');
check(none.map((o) => o.id).join() === 'sbb,fairtiq,easyride', 'then FAIRTIQ and EasyRide');
check(zvv.map((o) => o.id).join() === 'sbb,zvv,fairtiq,easyride' && zvv[1].label === 'ZVV', 'the network of the trip comes after SBB');
check(ticketOptions(null, networkById('zvv')!).length === 0, 'no SBB link (a walk only): nothing to buy');
check(zvv.slice(1).every((o) => /^https:\/\//.test(o.url) && !o.url.includes('Z%C3%BCrich') && !o.url.includes('?')), 'the others carry nothing of the trip');

console.log('the GA');
// Swiss stations by their UIC numbers (Bern, Zürich HB, Genève, Basel SBB, Zermatt, Luzern), foreign ones as the
// engine names a stop it has no Swiss number for
const CH = ['8507000', '8503000'], GE = ['8501008', '8587057'], BS = ['8500010', '8589000'];
const ANNEMASSE = 'st:Parentfr:Annemasse', WEIL = '8014441';
const rail = { mode: 'rail', operator: 'Schweizerische Bundesbahnen SBB', line: 'IC 8', stations: CH };
const bus = { mode: 'bus', operator: 'PostAuto AG', line: '71', stations: ['8507000', '8507100'] };
check(gaCovers([rail, bus]) && gaCovers([{ mode: 'tram', operator: 'Verkehrsbetriebe Zürich', stations: ['8591000', '8591001'] }]), 'trains, trams and buses between Swiss stations are covered');
check(!gaCovers([]) && !gaCovers([rail, { ...bus, mode: 'cableway' }]), 'none, or a cable car: not claimed');
check(!gaCovers([{ mode: 'tram', operator: 'Transports Publics Genevois', line: '17', stations: [...GE, ANNEMASSE] }]), 'TPG tram 17 on to Annemasse: not claimed');
check(!gaCovers([{ mode: 'tram', operator: 'Basler Verkehrsbetriebe', line: '8', stations: [...BS, WEIL] }]), 'BVB tram 8 on to Weil am Rhein: not claimed');
check(!gaCovers([{ mode: 'rail', operator: 'Schweizerische Bundesbahnen SBB', line: 'SL1', stations: ['8501008', '8774500'] }]), 'the Léman Express into France: not claimed');
check(!gaCovers([rail, { ...rail, line: 'S1', stations: ['8503000', ''] }]) && !gaCovers([{ ...rail, stations: [] }]) && !gaCovers([{ mode: 'rail', operator: 'Schweizerische Bundesbahnen SBB' }]), 'a stop without a Swiss number, or no stops: not claimed');
check(!gaCovers([{ ...rail, operator: '' }]) && !gaCovers([{ ...rail, operator: null }]) && !gaCovers([{ ...rail, operator: '  ' }]), 'no operator: not claimed');
// (a ride you stay seated in that goes on as another trip: each of its legs, the first one covered)
check(!gaCovers([rail, { mode: 'rail', operator: 'Société Nationale des Chemins de fer Français', line: 'TER', stations: CH }]), 'a later leg of a foreign operator: not claimed');
const foreign = ['SBB GmbH', 'SBB GmbH (Grenzverkehr)', 'Deutsche Bahn', 'DB Regio AG Baden-Württemberg', 'ÖBB', 'Österreichische Bundesbahnen',
  'Société Nationale des Chemins de fer Français', 'SWEG Südwestdeutsche Landesverkehrs-GmbH', 'SüdbadenBus', 'Verkehrsverbund Vorarlberg',
  'Verkehrsverbund Hegau-Bodensee', 'Fplan VHB SBP', 'Distribus', "Transports Publics de l'agglomération d'Annemasse", 'TAC Mobilités (Annemasse Agglo)',
  "Réseau de transports de l'agglomération de Thonon", 'SIBRA', 'RDTAin', 'Trenitalia', 'Trenord'];
check(foreign.every((operator) => !gaCovers([{ mode: 'bus', operator, stations: CH }])), 'a foreign operator, by its register name: not claimed');
const mountain = ['Jungfraubahnen', 'Gornergrat Bahn', 'Elektrobus Zermatt', 'Montreux-Vevey-Riviera (MTGN)', 'MVR mtgn Glion–Rochers-de-Naye',
  'Brienz Rothorn Bahn', 'Ferrovia Monte Generoso', 'Pilatus-Bahnen', 'Rigi Bahnen'];
check(mountain.every((operator) => !gaCovers([{ mode: 'rail', operator, stations: ['8505000', '8505001'] }])), 'a mountain railway or bus that costs (the Zermatt e-bus too): not claimed');
check(gaCovers([{ ...rail, operator: 'Berner Oberland-Bahnen' }]) && gaCovers([{ ...bus, operator: 'DBL' }]), 'a name that only contains one of those letters is not one');
console.log('the GA on the lakes');
const boat = (operator: string) => [{ mode: 'boat', operator, stations: ['8503651', '8503652'] }];
check(['Zürichsee-Schifffahrtsgesellschaft', 'Schifffahrtsgesellschaft des Vierwaldstättersees', 'BLS Schifffahrt AG',
  'Compagnie Générale de Navigation sur le lac Léman', 'Schweiz. Schifffahrtsgesellschaft Untersee und Rhein AG', 'Schweizerische Bodensee Schifffahrt SBS',
  'Società Navigazione del Lago di Lugano', 'Navigazione Lago Maggiore', 'Bielersee-Schifffahrts-Gesellschaft AG'].every((o) => gaCovers(boat(o))), 'the lake companies on which it is valid: covered');
check(!gaCovers(boat('Stoll Schifffahrten AG')) && !gaCovers(boat('')) && !gaCovers(boat('Evian')), 'any other boat: priced');
check(!gaCovers([{ mode: 'boat', operator: 'Compagnie Générale de Navigation sur le lac Léman', stations: ['8501121', 'st:Parentfr:Evian'] }]), 'a crossing to a French port: priced');
check(swissStation('8507000') && !swissStation('8014441') && !swissStation('') && !swissStation(null) && !swissStation('85070001'), 'a Swiss station is a UIC number 85xxxxx');

console.log('what to say of the passes');
const zv = networkById('zvv')!;
check(coverage({ ga: true }, [rail], null)?.text === 'Covered by your GA', 'a GA: covered');
check(coverage({ ga: true, halfFare: true }, [rail], zv)?.kind === 'ga', 'a GA before the others');
check(coverage({ ga: true }, [rail, { ...rail, mode: 'cableway' }], null) === null, 'a GA that does not cover every ride, and nothing else held: nothing');
check(coverage({ ga: true, halfFare: true }, [rail, { ...rail, mode: 'boat', operator: 'Stoll Schifffahrten AG' }], null)?.kind === 'half', 'a GA that does not cover it, with a Half Fare: the Half Fare price');
check(coverage({ regional: 'zvv' }, [rail], zv)?.kind === 'regional' && coverage({ regional: 'zvv' }, [rail], zv)!.name === 'ZVV' && /zones/.test(coverage({ regional: 'zvv' }, [rail], zv)!.text), 'a ZVV pass on a trip in the ZVV: in its network, check the zones (no claim of cover)');
check(coverage({ regional: 'zvv' }, [rail], networkById('libero')!) === null && coverage({ regional: 'zvv' }, [rail], null) === null, 'a ZVV pass elsewhere, or where the network is not known: nothing');
check(coverage({ halfFare: true }, [rail], null)?.text === 'Half Fare price', 'a Half Fare: the Half Fare price');
check(coverage({}, [rail], zv) === null && coverage({ ga: false, halfFare: false, regional: null }, [rail], zv) === null, 'nothing held: nothing');

console.log('the passes kept in the profile (Settings › Personal preferences)');
{
  const kept = new Map<string, string>();
  useBackend({ getItem: (k) => kept.get(k) ?? null, setItem: (k, v) => { kept.set(k, v); }, removeItem: (k) => { kept.delete(k); } });
  check(PRICING_HISTORY.profile().hasGA === undefined && PRICING_HISTORY.profile().regionalPass === undefined, 'none held at first');
  check(PRICING_HISTORY.setGA(true) && PRICING_HISTORY.profile().hasGA === true, 'a GA is kept');
  check(PRICING_HISTORY.setHalfFare(true) && PRICING_HISTORY.profile().hasGA === true && PRICING_HISTORY.profile().hasHalfFare === true, 'beside the Half Fare');
  check(PRICING_HISTORY.setRegionalPass('zvv') && PRICING_HISTORY.profile().regionalPass === 'zvv', 'a regional pass is kept by its network');
  check(!PRICING_HISTORY.setRegionalPass('ZVV 1; drop') && PRICING_HISTORY.profile().regionalPass === 'zvv', 'a word that is not a network id is refused');
  check(PRICING_HISTORY.setRegionalPass('') && PRICING_HISTORY.profile().regionalPass === undefined && PRICING_HISTORY.profile().hasGA === true, 'none again, the rest stays');
  kept.set('pricing-profile-v1', JSON.stringify({ hasGA: 'yes', regionalPass: 7, hasHalfFare: true }));
  check(PRICING_HISTORY.profile().hasGA === undefined && PRICING_HISTORY.profile().regionalPass === undefined && PRICING_HISTORY.profile().hasHalfFare === true, 'a stored value of the wrong kind is dropped');
  useBackend(undefined);
}

console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
