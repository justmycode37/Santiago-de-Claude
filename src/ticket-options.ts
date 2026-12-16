// The ways to pay for a journey besides SBB's ticket page, and which pass of the traveller's covers it. Plain functions
// on what the app already has (a ride's stops with a position, its mode and operator, and the travel profile in
// pricing-history.ts), no page: tools/test_ticket_options.mts runs them. app/ticket-chooser.ts draws the chooser; the
// SBB link itself is app/journey-actions.ts. docs/journeys.md ("More ways to buy") and docs/external-services.md.

/** [longitude, latitude], as the journey's ride steps carry their stops. */
export type LonLat = readonly [number, number];

// ---- The fare networks (Tarifverbünde) ---------------------------------------------------------------------------
// The app has no zone or network data of its own: a stop of the engine's plan says where it is, not which fare network
// it is in. So a network is described here by a few rectangles that lie INSIDE its area (south, north, west, east, in
// degrees), drawn to leave the edges out: a trip is "in" a network only when every stop of every ride is in one of that
// network's rectangles, and no other network's. A trip near a network's edge, or one that crosses into the next, is in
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
  { id: 'tnw', name: 'TNW', boxes: [{ s: 47.42, n: 47.6, w: 7.45, e: 7.75 }],
    url: 'https://www.tnw.ch/en/service/abos-tickets-kaufen/ticket-app', opens: 'TNW Tickets app' },
  // the canton of Geneva (the Léman Pass extends it over the border: the same page)
  { id: 'unireso', name: 'Unireso', boxes: [{ s: 46.12, n: 46.3, w: 6, e: 6.28 }],
    url: 'https://www.tpg.ch/en/tpg-plus-app-your-mobility-assistant', opens: 'tpg+ app (Unireso and Léman Pass)' },
  // Ticino from Biasca to Chiasso, Locarno to Lugano (Luino and the Misox are left out)
  { id: 'arcobaleno', name: 'Arcobaleno', boxes: [{ s: 45.84, n: 46.4, w: 8.78, e: 9.1 }],
    url: 'https://arcobaleno.ch/app', opens: 'Arcobaleno app' },
  // St. Gallen, the Rhine valley down to the lake, Thurgau's east
  { id: 'ostwind', name: 'Ostwind', boxes: [{ s: 47.36, n: 47.58, w: 8.97, e: 9.58 }],
    url: 'https://www.ostwind.ch/en/about/services/apps/', opens: 'OSTWIND ticket apps' },
  // Lucerne, Obwalden and Nidwalden
  { id: 'passepartout', name: 'Passepartout', boxes: [{ s: 46.8, n: 47.2, w: 8.05, e: 8.43 }],
    url: 'https://passepartout.ch/', opens: 'Passepartout tickets' },
  // the canton of Fribourg and the Broye
  { id: 'frimobil', name: 'Frimobil', boxes: [{ s: 46.56, n: 46.95, w: 6.85, e: 7.28 }],
    url: 'https://frimobil.ch/', opens: 'Frimobil tickets' },
  // Vaud, from Nyon to the Riviera and the Jura foot (not Châtel-St-Denis, nor Payerne: Frimobil's)
  { id: 'mobilis', name: 'Mobilis', boxes: [{ s: 46.31, n: 46.5, w: 6.2, e: 7 }, { s: 46.5, n: 46.78, w: 6.2, e: 6.84 }],
    url: 'https://www.mobilis-vaud.ch/en/billets/', opens: 'Mobilis tickets' },
  // the Upper Engadin, Maloja to S-chanf
  { id: 'engadin', name: 'Engadin', boxes: [{ s: 46.38, n: 46.63, w: 9.65, e: 9.99 }],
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

/** What the coverage reads of a ride: its mode word (modeWord() of kante-api.ts: 'rail', 'bus', 'cableway'…) and the
 *  names of its line and operator. */
export interface RideFacts { mode: string; operator?: string | null; line?: string | null }
/** What the traveller says they hold (Settings › Personal preferences; pricing-history.ts profile). */
export interface Passes { ga?: boolean; halfFare?: boolean; regional?: string | null }

// The GA is valid on trains, trams and buses of Switzerland's public transport, and not on boats, mountain and cable
// railways, which only reduce it or are outside it, nor beyond the border. A ride is claimed as covered only when its
// mode is one of the first; and not when its operator or line names one of the foreign or mountain operators below
// (the engine names an operator by its register's name, "SBB GmbH" for the German side of Lake Constance). Short by
// design: a name not listed here is claimed, so the list is the cases known to cost something.
const GA_MODES = new Set(['rail', 'tram', 'bus', 'metro']);
const NOT_GA = /(^|[^\p{L}])(DB|SNCF|ÖBB|Trenitalia|TILO|Trenord|SBB GmbH|Deutsche Bahn|Flixbus|Jungfrau\p{L}*|Gornergrat\p{L}*|Pilatus\p{L}*|Rigi\p{L}*|Titlis\p{L}*|Schilthorn\p{L}*|Stoos\p{L}*|Schynige\p{L}*|Wengernalp\p{L}*)(?![\p{L}])/iu;
/** Whether the GA covers every ride (the claim "Covered by your GA"): false for none, and for any ride that is not a
 *  train, tram or bus, or is a foreign or mountain operator's. */
export function gaCovers(rides: readonly RideFacts[]): boolean {
  return rides.length > 0 && rides.every((r) => GA_MODES.has(r.mode) && !NOT_GA.test(`${r.operator || ''} ${r.line || ''}`));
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
