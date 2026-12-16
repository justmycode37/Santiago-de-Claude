// The ways to pay for a journey and which pass covers it (src/ticket-options.ts): which fare network a trip lies in,
// the options offered (the SBB deep link first), and what to say of the traveller's GA, Half Fare and regional pass.
// Pure functions, offline. Exit code 1 on any failure.
//
//   node tools/test_ticket_options.mts
import { PRICING_HISTORY } from '../src/pricing-history.ts';
import { useBackend } from '../src/store.ts';
import { NETWORKS, coverage, gaCovers, networkById, networkOf, ticketOptions, type LonLat } from '../src/ticket-options.ts';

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
const rail = { mode: 'rail', operator: 'Schweizerische Bundesbahnen SBB', line: 'IC 8' }, bus = { mode: 'bus', operator: 'PostAuto Schweiz AG', line: '71' };
check(gaCovers([rail, bus]) && gaCovers([{ mode: 'tram' }]), 'trains, trams and buses are covered');
check(!gaCovers([]) && !gaCovers([rail, { mode: 'cableway' }]) && !gaCovers([rail, { mode: 'boat' }]), 'none, a cable car or a boat: not claimed');
check(!gaCovers([{ mode: 'rail', operator: 'SBB GmbH' }]) && !gaCovers([{ mode: 'rail', operator: 'Deutsche Bahn' }]) && !gaCovers([{ mode: 'rail', operator: 'ÖBB' }]), 'a foreign operator: not claimed');
check(!gaCovers([{ mode: 'rail', operator: 'Jungfraubahnen' }]) && !gaCovers([{ mode: 'rail', operator: 'Gornergrat Bahn' }]), 'a mountain railway that costs: not claimed');
check(gaCovers([{ mode: 'rail', operator: 'Berner Oberland-Bahnen' }]) && gaCovers([{ mode: 'bus', operator: 'DBL' }]), 'a name that only contains one of those letters is not one');

console.log('what to say of the passes');
const zv = networkById('zvv')!;
check(coverage({ ga: true }, [rail], null)?.text === 'Covered by your GA', 'a GA: covered');
check(coverage({ ga: true, halfFare: true }, [rail], zv)?.kind === 'ga', 'a GA before the others');
check(coverage({ ga: true }, [rail, { mode: 'cableway' }], null) === null, 'a GA that does not cover every ride, and nothing else held: nothing');
check(coverage({ ga: true, halfFare: true }, [rail, { mode: 'boat' }], null)?.kind === 'half', 'a GA that does not cover it, with a Half Fare: the Half Fare price');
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
