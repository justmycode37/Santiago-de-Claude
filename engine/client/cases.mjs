// Questions for comparing two engines: seeded, so every run asks the same.
export const TOWNS = [
  'Zürich HB',
  'Bern',
  'Basel SBB',
  'Genève',
  'Lausanne',
  'Luzern',
  'Winterthur',
  'St. Gallen',
  'Lugano',
  'Biel/Bienne',
  'Thun',
  'Köniz',
  'Fribourg/Freiburg',
  'Schaffhausen',
  'Chur',
  'Neuchâtel',
  'Sion',
  'Zug',
  'Yverdon-les-Bains',
  'Olten',
  'Aarau',
  'Baden',
  'Interlaken Ost',
  'Zermatt',
  'Davos Platz',
  'St. Moritz',
  'Bellinzona',
  'Locarno',
  'Brig',
  'Visp',
  'Montreux',
  'Vevey',
  'Nyon',
  'Delémont',
  'Solothurn',
  'Langenthal',
  'Burgdorf',
  'Wil SG',
  'Rapperswil SG',
  'Arth-Goldau',
  'Schwyz',
  'Altdorf UR',
  'Andermatt',
  'Göschenen',
  'Appenzell',
  'Herisau',
  'Glarus',
  'Sargans',
  'Landquart',
  'Scuol-Tarasp',
  'Poschiavo',
  'Grindelwald',
  'Wengen',
  'Gstaad',
  'Spiez',
  'Kandersteg',
  'Murten/Morat',
  'Payerne',
  'Bulle',
  'Aigle',
  'Martigny',
  'Verbier, village',
  'La Chaux-de-Fonds',
  'Le Locle',
  'Porrentruy',
  'Liestal',
  'Zofingen',
  'Lenzburg',
  'Zürich Oerlikon',
  'Zürich, Paradeplatz',
  'Bern, Bärenplatz',
  'Basel, Marktplatz',
  'Luzern, Kantonalbank',
  'Uster',
  'Wetzikon ZH',
  'Vaduz, Post',
];
export function rng(seed) {
  return () => {
    seed = (seed + 0x6d2b79f5) | 0;
    let t = Math.imul(seed ^ (seed >>> 15), 1 | seed);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}
/** `stations`: places as Search gives them. `base`: a day's midnight (seconds), `days` from it on are asked about. */
export function cases(stations, base, n, seed = 1, days = 7) {
  const r = rng(seed),
    pick = (a) => a[Math.floor(r() * a.length)],
    out = [];
  const near = (p, m) => ({
    latE7: p.latE7 + Math.round((r() - 0.5) * m * 180),
    lonE7: p.lonE7 + Math.round((r() - 0.5) * m * 260),
  });
  const place = () => {
    const s = pick(stations);
    return r() < 0.4 ? { id: s.id } : { pos: near(s.pos, 1500), name: r() < 0.5 ? 'Home' : undefined };
  };
  const time = () => base + Math.floor(r() * days) * 86400 + Math.floor((4 + r() * 20) * 3600);
  const options = () =>
    r() < 0.35
      ? {}
      : {
          walkSpeed: pick([0.8, 1.306, 1.6]),
          stairs: pick([1, 1, 1, 2, 3]),
          escalators: r() > 0.1,
          wheelchair: r() < 0.1,
          hills: pick([1, 2, 2, 3]),
          flatterChanges: r() > 0.3,
          transferMarginS: pick([0, 0, 120, 300]),
          maxWalkMin: pick([10, 15, 20, 30, 45]),
          maxTransfers: r() < 0.15 ? pick([0, 1, 2]) : undefined,
          modes: r() < 0.1 ? [1, 2, 3, 4] : [],
        };
  for (let i = 0; i < n; i++) {
    const k = i % 20,
      s = pick(stations);
    if (k < 9) {
      const from = place(),
        to = place();
      out.push([
        'plan',
        {
          start: { case: 'from', value: from },
          to,
          time: time(),
          arriveBy: r() < 0.25,
          options: options(),
          via: r() < 0.15 ? [{ place: { id: pick(stations).id }, stayS: pick([0, 600, 3600]) }] : [],
          choose: r() < 0.5 ? { lessOutside: r() < 0.6 } : undefined,
        },
      ]);
    } else if (k < 11) {
      const a = near(s.pos, 3000),
        b = near(s.pos, 3000);
      out.push([
        'plan',
        { start: { case: 'from', value: { pos: a } }, to: { pos: b }, time: time(), options: options() },
      ]);
    } else if (k < 14) {
      out.push([
        'planWalk',
        {
          from: { pos: near(s.pos, 2500) },
          to: r() < 0.3 ? { id: s.id } : { pos: near(s.pos, 2500), exact: r() < 0.2 },
          time: time(),
          options: options(),
        },
      ]);
    } else if (k < 16)
      out.push([
        'departures',
        { at: { case: 'station', value: s.id }, time: time(), limit: pick([10, 40]), topUp: pick([undefined, 3]) },
      ]);
    else if (k < 17) out.push(['reach', { from: place(), options: options() }]);
    else if (k < 18) out.push(['reverse', { pos: near(s.pos, 2500) }]);
    else if (i % 40 === 18)
      out.push([
        'search',
        {
          near: s.pos,
          tags: pick([['amenity:restaurant'], ['amenity:atm', 'amenity:bank'], ['tourism:hotel']]),
          radiusM: 1500,
          limit: 10,
          named: 5,
        },
      ]);
    else if (k < 19) out.push(['search', { q: s.name.slice(0, 2 + Math.floor(r() * 8)), near: s.pos, limit: 10 }]);
    else out.push(['due', { at: { case: 'station', value: s.id }, t: time() }]);
  }
  return out;
}
/** Paths at which `a` and `b` differ. */
export function diff(a, b, at = '', out = []) {
  if (Object.is(a, b) || out.length > 40) return out;
  if (typeof a !== typeof b || a === null || b === null || typeof a !== 'object') {
    out.push(`${at}: ${show(a)} | ${show(b)}`);
    return out;
  }
  if (Array.isArray(a) && a.length !== b.length) out.push(`${at}.length: ${a.length} | ${b.length}`);
  for (const k of new Set([...Object.keys(a), ...Object.keys(b)]))
    if (k !== 'tookMs') diff(a[k], b[k], at + '.' + k, out);
  return out;
}
const show = (v) => {
  const s =
    typeof v === 'bigint'
      ? v + 'n'
      : (JSON.stringify(v, (_, x) => (typeof x === 'bigint' ? `${x}` : x)) ?? 'undefined');
  return s.length > 90 ? s.slice(0, 90) + '…' : s;
};
