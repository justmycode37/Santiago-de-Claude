// The ways to pay for a journey besides SBB's ticket page, and which pass of the traveller's covers it. Plain functions
// on what the app already has (a ride's stops with a position, its mode and operator, and the travel profile in
// pricing-history.ts), no page: tools/test_ticket_options.mts runs them. app/ticket-chooser.ts draws the chooser; the
// SBB link itself is app/journey-actions.ts. docs/journeys.md ("More ways to buy") and docs/external-services.md.

/** [longitude, latitude], as the journey's ride steps carry their stops. */
export type LonLat = readonly [number, number];

// ---- The fare networks (Tarifverbünde) ---------------------------------------------------------------------------
// The app has no zone or network data of its own: a stop of the engine's plan says where it is, not which fare network
// it is in. So a network is described here by a few rectangles that lie INSIDE its area (south, north, west, east, in
// degrees), drawn to leave the edges out: a trip is "in" a network only when every stop of every ride is a Swiss
// station (the caller's test: swissStation(), below) and in one of that network's rectangles, and no other network's.
// The edges given up include the towns over the border and the next network's (tools/test_ticket_options.mts names
// them). A trip near a network's edge, or one that crosses into the next, is in
// none, and the chooser says nothing about it (unsure: not claimed). The rectangles are a rough reading of the
// networks' maps, not their zone plans; they only choose which link to offer, never a price.
interface Box { s: number; n: number; w: number; e: number }
export interface TicketNetwork {
  id: string;
  /** What the traveller knows it by ("ZVV", "Libero"). */
  name: string;
  boxes: readonly Box[];
  /** Where to buy a ticket of this network: an official page of the network or of its operator, which the traveller
   *  reads or buys on. No link carries the trip: none of these pages documents one. */
  url: string;
  /** What the link opens (the chooser's second line), as that page is. */
  opens: string;
}

export const NETWORKS: readonly TicketNetwork[] = [
  // the canton of Zürich's core: the city, the lake's shores, Winterthur and the Glatt valley, the Oberland up to Bubikon
  { id: 'zvv', name: 'ZVV', boxes: [{ s: 47.26, n: 47.52, w: 8.45, e: 8.85 }],
    url: 'https://www.zvv.ch/en/service/apps/zvv-app.html', opens: 'ZVV app and ticket shop' },
  // Bern, the Mittelland up to Burgdorf and Solothurn, and the Biel / Lyss side (a second rectangle: Flamatt and the
  // Fribourg side are left out)
  { id: 'libero', name: 'Libero', boxes: [{ s: 46.85, n: 47.22, w: 7.32, e: 7.65 }, { s: 47.04, n: 47.22, w: 7.2, e: 7.32 }],
    url: 'https://www.sbb.ch/en/offers/libero-fare-network', opens: 'The Libero fare network on sbb.ch' },
  // Basel and its agglomeration, Liestal and the Birs valley down to Laufen
  // (two rectangles that stay off the border: Saint-Louis, the EuroAirport, Weil am Rhein, Grenzach-Wyhlen, Hégenheim
  // and Leymen are outside, and so are Allschwil, Riehen and Laufen)
  { id: 'tnw', name: 'TNW', boxes: [{ s: 47.53, n: 47.575, w: 7.565, e: 7.635 }, { s: 47.42, n: 47.53, w: 7.53, e: 7.75 }],
    url: 'https://www.tnw.ch/en/service/abos-tickets-kaufen/ticket-app', opens: 'TNW Tickets app' },
  // the canton of Geneva: the city, the airport, Carouge, Lancy and Onex, and the right bank up to Versoix (the Léman
  // Pass extends it over the border: the same page). Annemasse, Gaillard, Ferney-Voltaire, Saint-Julien, Meyrin and
  // Chêne-Bourg are outside
  { id: 'unireso', name: 'Unireso', boxes: [{ s: 46.17, n: 46.24, w: 6.09, e: 6.195 }, { s: 46.24, n: 46.29, w: 6.14, e: 6.2 }],
    url: 'https://www.tpg.ch/en/tpg-plus-app-your-mobility-assistant', opens: 'tpg+ app (Unireso and Léman Pass)' },
  // Ticino from Biasca to Balerna, Locarno to Lugano and Mendrisio (Luino, the Misox, Chiasso, Ponte Tresa, Arcisate,
  // Porto Ceresio, the Val Veddasca and the Valsolda are left out)
  { id: 'arcobaleno', name: 'Arcobaleno', boxes: [{ s: 46.12, n: 46.4, w: 8.78, e: 9.1 }, { s: 46, n: 46.12, w: 8.85, e: 9.02 }, { s: 45.84, n: 46, w: 8.935, e: 9.03 }],
    url: 'https://arcobaleno.ch/app', opens: 'Arcobaleno app' },
  // St. Gallen, the Rhine valley down to the lake, Thurgau's east
  { id: 'ostwind', name: 'Ostwind', boxes: [{ s: 47.36, n: 47.58, w: 8.97, e: 9.58 }],
    url: 'https://www.ostwind.ch/en/about/services/apps/', opens: 'OSTWIND ticket apps' },
  // Lucerne, Obwalden and Nidwalden (Küssnacht and Merlischachen, Sins and Sursee are left out)
  { id: 'passepartout', name: 'Passepartout', boxes: [{ s: 46.8, n: 47.04, w: 8.05, e: 8.43 }, { s: 47.04, n: 47.06, w: 8.05, e: 8.39 }, { s: 47.06, n: 47.16, w: 8.05, e: 8.36 }],
    url: 'https://passepartout.ch/', opens: 'Passepartout tickets' },
  // the canton of Fribourg and the Broye (not Bern's Laupen and Gümmenen, nor Flamatt, Schmitten and Albligen)
  { id: 'frimobil', name: 'Frimobil', boxes: [{ s: 46.56, n: 46.87, w: 6.85, e: 7.25 }, { s: 46.87, n: 46.95, w: 6.85, e: 7.2 }],
    url: 'https://frimobil.ch/', opens: 'Frimobil tickets' },
  // Vaud, from Coppet and Nyon to the Riviera, Aigle and the Jura foot. Not Châtel-St-Denis, nor Payerne (Frimobil's);
  // not the lake's French shore (Chens, Yvoire, Thonon, Évian), nor Valais' (Le Bouveret, Vouvry), nor Divonne and
  // Jougne over the Jura border
  { id: 'mobilis', name: 'Mobilis', boxes: [
    { s: 46.31, n: 46.37, w: 6.17, e: 6.24 }, { s: 46.37, n: 46.5, w: 6.17, e: 6.28 }, // Coppet, Nyon, Gland
    { s: 46.43, n: 46.68, w: 6.28, e: 6.84 }, { s: 46.68, n: 46.78, w: 6.45, e: 6.84 }, // Rolle to Vevey, Morges, Lausanne, Orbe
    { s: 46.43, n: 46.5, w: 6.84, e: 6.905 }, { s: 46.31, n: 46.5, w: 6.905, e: 7 }, // La Tour-de-Peilz, Clarens; Montreux to Aigle
  ],
    url: 'https://www.mobilis-vaud.ch/en/billets/', opens: 'Mobilis tickets' },
  // the Upper Engadin, Maloja to S-chanf (not Bivio and the Julier, nor Preda and the Albula)
  { id: 'engadin', name: 'Engadin', boxes: [{ s: 46.38, n: 46.44, w: 9.67, e: 9.95 }, { s: 46.44, n: 46.56, w: 9.76, e: 9.95 }, { s: 46.56, n: 46.63, w: 9.86, e: 9.99 }],
    url: 'https://engadinbus.ch/einzelbillette', opens: 'Engadin Bus tickets' },
];
const byId = new Map(NETWORKS.map((n) => [n.id, n]));
/** A network by its id (what Settings keeps); undefined for any other word. */
export const networkById = (id: unknown): TicketNetwork | undefined => (typeof id === 'string' ? byId.get(id) : undefined);

const inBox = ([lon, lat]: LonLat, b: Box) => lat >= b.s && lat <= b.n && lon >= b.w && lon <= b.e;
/** The fare network a trip lies in entirely: every point (every stop of every ride) in that network's rectangles and
 *  in no other's. null for none, for a trip in two, for no points, and for a point that is not a position (a stop
 *  without one: unsure, not claimed). */
export function networkOf(points: readonly LonLat[]): TicketNetwork | null {
  if (!points.length || !points.every(([lon, lat]) => Number.isFinite(lon) && Number.isFinite(lat))) return null;
  const all = NETWORKS.filter((network) => points.every((p) => network.boxes.some((b) => inBox(p, b))));
  if (all.length !== 1) return null;
  // (no point may also lie in another network's rectangles: the networks' own rectangles do not overlap, but a point
  // on an edge of two would not be named by either)
  const [network] = all;
  return points.some((p) => NETWORKS.some((other) => other !== network && other.boxes.some((b) => inBox(p, b)))) ? null : network;
}

// ---- The other ways to pay ----------------------------------------------------------------------------------------

export interface TicketOption {
  /** 'sbb' (the deep link), 'fairtiq', 'easyride', or the network's id. */
  id: string;
  label: string;
  /** What it is, in a few words (a fixed English text, which the app's own translations have). None but SBB's link
   *  carries the trip: the sheet says so once. */
  note: string;
  url: string;
}
/** The ways to buy a ticket for this trip, the SBB deep link first (as it always was). Then the regional network's app
 *  when the trip lies in one, then the two ways to pay by checking in. None of the links after the first carries the
 *  trip: FAIRTIQ and EasyRide start in their apps, and the network pages are where its tickets are bought (what each
 *  `note` says). `sbbUrl`: SBB's ticket page for this exact connection (null: it has none, the trip has no stop id).
 *  An empty list when there is no SBB link at all: no trip to buy (a walk only). */
export function ticketOptions(sbbUrl: string | null, network: TicketNetwork | null): TicketOption[] {
  if (!sbbUrl) return [];
  return [
    { id: 'sbb', label: 'SBB', note: 'This connection, ready to buy on sbb.ch', url: sbbUrl },
    ...(network ? [{ id: network.id, label: network.name, note: network.opens, url: network.url }] : []),
    { id: 'fairtiq', label: 'FAIRTIQ', note: 'Check-in app: the fare is worked out after the ride', url: 'https://fairtiq.com/en/how-it-works' },
    { id: 'easyride', label: 'EasyRide', note: 'Check-in in the SBB app', url: 'https://www.sbb.ch/en/travel-information/apps/sbb-mobile/easyride.html' },
  ];
}

// ---- Which pass covers the trip -----------------------------------------------------------------------------------

/** What the coverage reads of one leg of a ride (a ride the traveller stays seated in while the vehicle goes on as
 *  another trip has a leg for each trip): its mode word (modeWord() of kante-api.ts: 'rail', 'bus', 'cableway'…), the
 *  names of its line and operator (as the timetable's register writes them), and the UIC number of every stop it
 *  calls at, boarding and alighting included (journey-steps.ts stopUic(): '' for a stop that has none). */
export interface RideFacts { mode: string; operator?: string | null; line?: string | null; stations?: readonly string[] }
/** What the traveller says they hold (Settings › Personal preferences; pricing-history.ts profile). */
export interface Passes { ga?: boolean; halfFare?: boolean; regional?: string | null }

/** A station of Switzerland's: a UIC number of the Swiss register (85xxxxx, as engine.ts uicOf() gives it for a Swiss
 *  stop id). Anything else, a foreign station's number or none at all, is not. */
export const swissStation = (uic: string | null | undefined) => /^85\d{5}$/.test(String(uic ?? ''));

// The GA is valid on Switzerland's trains, trams and buses, and on most of its lake boats; not on the mountain and
// cable railways, which only reduce it or are outside it, nor beyond the border. Coverage is claimed only on positive
// evidence, never because nothing speaks against it: every leg of every ride
//  - calls at Swiss stations only (each stop a Swiss UIC number: a tram to Annemasse or Weil am Rhein, a Léman Express
//    into France, a boat to Évian is not covered as a whole, and a stop without a number is not known to be Swiss);
//  - names its operator (a leg without one is not claimed);
//  - is a train, tram, bus or metro, or a boat of one of the lake companies below; and
//  - is not of an operator below whose rides are outside the GA: foreign railways and bus companies (by their names
//    in the register, which writes them out: "Société Nationale des Chemins de fer Français", "Österreichische
//    Bundesbahnen"; "SBB GmbH" is SBB's German company on the German side of Lake Constance), and the mountain
//    railways and buses that only reduce it.
// The station test is what keeps trips abroad out; the names catch a foreign operator's ride between two Swiss-numbered
// stops and the mountain lines. Both lists err towards showing a price ("unknown" is "not covered").
const GA_MODES = new Set(['rail', 'tram', 'bus', 'metro']);
const NOT_GA = new RegExp([
  // foreign railways and bus companies: short names as words, register names as written
  String.raw`(^|[^\p{L}])(DB|SNCF|ÖBB|TILO|VHB|SBB GmbH)(?![\p{L}])`,
  'Deutsche Bahn', 'DB Regio', 'Société Nationale des Chemins de fer', 'Österreichische Bundesbahnen', 'Trenitalia', 'Trenord',
  'SWEG', 'Südbaden ?Bus', 'Verkehrsverbund Vorarlberg', 'Verkehrsverbund Hegau', 'fplan bod', 'Distribus',
  "agglomération d'Annemasse", 'TAC Mobilit', 'Thonon', 'Évian', 'Evian', 'SIBRA', 'RDT ?Ain', 'Flixbus',
  // mountain railways and buses outside the GA (or only reduced on it)
  'Jungfrau', 'Wengernalp', 'Schynige', 'Gornergrat', 'Elektrobus Zermatt', 'Pilatus', 'Rigi', 'Titlis', 'Schilthorn',
  'Stoos', 'Rothorn', 'Generoso', String.raw`\(?MTGN\)?`, 'Rochers-de-Naye',
].join('|'), 'iu');
// Lake boats of companies on which the GA is valid (the Swiss stops of their lakes: a crossing to a foreign port fails
// the station test above). Any other boat is priced.
const GA_BOATS = new RegExp([
  'Zürichsee[- ]?Schiff', '\\bZSG\\b', 'Vierwaldstättersee', '\\bSGV\\b', String.raw`\bBLS\b.*(Schiff|bateau)`,
  'Navigation sur le lac Léman', '\\bCGN\\b', 'Untersee und Rhein', '\\bURh\\b', 'Schweizerische Bodensee', '\\bSBS\\b',
  'Navigazione del Lago di Lugano', '\\bSNL\\b', 'Lago Maggiore', 'Bielersee', 'lacs de Neuchâtel et Morat',
].join('|'), 'iu');
const legCovered = (r: RideFacts) => {
  const operator = (r.operator || '').trim();
  if (!operator || !r.stations?.length || !r.stations.every(swissStation)) return false;
  if (NOT_GA.test(`${operator} ${r.line || ''}`)) return false;
  return GA_MODES.has(r.mode) || (r.mode === 'boat' && GA_BOATS.test(operator));
};
/** Whether the GA covers every leg of every ride (the claim "Covered by your GA"): false for none, and for any leg that
 *  is not known to be covered (see above). */
export function gaCovers(rides: readonly RideFacts[]): boolean {
  return rides.length > 0 && rides.every(legCovered);
}

/** `name`: the network, for a regional pass (said before the text). */
export type Coverage = { kind: 'ga' | 'regional' | 'half'; text: string; name?: string };
/** What to say of the traveller's passes for this trip, or null (nothing to say, never a guess):
 *  - a GA that covers every ride: "Covered by your GA";
 *  - a regional pass of the network the trip lies in: that it is in their pass's network ("check your zones": the
 *    app knows no zones, so it cannot say they cover it);
 *  - a Half Fare Travelcard: that the price is the Half Fare price. */
export function coverage(passes: Passes, rides: readonly RideFacts[], network: TicketNetwork | null): Coverage | null {
  if (passes.ga && gaCovers(rides)) return { kind: 'ga', text: 'Covered by your GA' };
  if (network && passes.regional === network.id) return { kind: 'regional', name: network.name, text: 'In the network of your regional travelcard: check that your zones cover it' };
  if (passes.halfFare) return { kind: 'half', text: 'Half Fare price' };
  return null;
}
