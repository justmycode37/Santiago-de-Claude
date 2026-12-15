// ---- Where a journey's ticket is bought: the shop of the country the journey starts in (sbb.ch for Switzerland and
//      Liechtenstein, bahn.de for Germany, ÖBB's shop for Austria), with the connection filled in where the shop's
//      link can say it. Pure (the tests build journeys' ends as fixtures). The formats, as seen in a real browser
//      (Brave, 14 Dec 2026; docs/regions.md, "Ticket shops"):
//        sbb.ch   /en/offer?stops=Name_I<UIC>~Name_I<UIC>&day=YYYY-MM-DD&time=HH_mm&moment=dep&trip=0_0
//        bahn.de  /buchung/fahrplan/suche#sts=true&so=<name>&zo=<name>&soid=A=1@L=<EVA>@&zoid=A=1@L=<EVA>@
//                 &hd=YYYY-MM-DDTHH:mm:00&hza=D&kl=2   (Berlin Hbf → München Hbf: the connections from that time).
//                 Names without the EVA numbers find nothing ("Keine Verbindungen gefunden"): then only the search.
//        ÖBB      shop.oebbtickets.at/de/ticket?stationOrigEva=<EVA>&stationDestEva=<EVA>&outwardDateTime=
//                 YYYY-MM-DDTHH:mm (Wien Hbf → Salzburg Hbf: the search filled in), or stationOrigName= /
//                 stationDestName= (Innsbruck Hbf → Graz Hbf: the connections at once).
//      The time is the timetable's (the ticket is for the service as timetabled) on the wall clock of Switzerland,
//      Germany and Austria (one zone). ----
import { countryOf, uicNumberOf } from './station-id.ts';

/** One end of the journey as the shops take it. */
export interface TicketEnd {
  /** The station's name. */
  name: string;
  /** Its id, as the engine gives it ("st:Parentch:1:sloid:7000", "st:Parent8000105", "st:de:11000:900003201") or a
   *  UIC / EVA number: the shops get the number where the id carries one (uicNumberOf()). */
  id: string;
  /** Its railway number (EVA) where the id does not say it: what the engine sends with a German or Austrian
   *  station's quay (`Quay.stationNumber`, 8000105 for Frankfurt (Main) Hbf). */
  number?: number | null;
  /** Its country, lowercase ("de"), where known otherwise (else read from the id). */
  country?: string | null;
}
export type TicketShop = 'sbb' | 'db' | 'oebb';
export interface TicketLink {
  shop: TicketShop;
  /** The shop as the button names it: "sbb.ch", "bahn.de", "ÖBB". */
  label: string;
  url: string;
  /** The link carries the journey's two ends and its time (else it opens the shop's empty search). */
  exact: boolean;
}
export const SHOP_LABEL: Record<TicketShop, string> = { sbb: 'sbb.ch', db: 'bahn.de', oebb: 'ÖBB' };
const SHOP_OF: Record<string, TicketShop> = { de: 'db', at: 'oebb' };

/** The wall-clock fields of a moment in Switzerland, Germany and Austria (one zone: Europe/Zurich = Berlin = Vienna). */
export function ticketTime(ms: number) {
  return Object.fromEntries(new Intl.DateTimeFormat('en-GB', {
    timeZone: 'Europe/Zurich', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', hourCycle: 'h23',
  }).formatToParts(new Date(ms)).map((p) => [p.type, p.value])) as Record<'year' | 'month' | 'day' | 'hour' | 'minute', string>;
}

/** The shop for a journey from `from`: the one of the country it starts in. sbb.ch for Switzerland and Liechtenstein,
 *  and, as before Germany and Austria came, wherever else the Swiss timetable starts one (Milano, Paris) or the id does
 *  not say the country. */
export function shopFor(from: TicketEnd): TicketShop {
  return SHOP_OF[from.country || countryOf(from.id) || ''] || 'sbb';
}

/** The ticket link for a journey from `a` to `b` leaving at `depMs` (as timetabled); null without a time. */
export function ticketLinkFor(a: TicketEnd, b: TicketEnd, depMs: number): TicketLink | null {
  const shop = shopFor(a);
  if (!Number.isFinite(depMs)) return null;
  const t = ticketTime(depMs);
  const day = `${t.year}-${t.month}-${t.day}`;
  const numberOf = (e: TicketEnd) => (e.number ? String(e.number) : uicNumberOf(e.id));
  const ea = numberOf(a), eb = numberOf(b);
  const link = (url: string, exact: boolean): TicketLink => ({ shop, label: SHOP_LABEL[shop], url, exact });
  if (shop === 'sbb') {
    if (!ea || !eb) return link('https://www.sbb.ch/en', false);
    const stop = (e: TicketEnd, id: string) => `${e.name.replace(/[_~]/g, ' ')}_I${id}`;
    const q = new URLSearchParams({ stops: `${stop(a, ea)}~${stop(b, eb)}`, day, time: `${t.hour}_${t.minute}`, moment: 'dep', trip: '0_0' });
    return link(`https://www.sbb.ch/en/offer?${q}`, true);
  }
  if (shop === 'db') {
    if (!ea || !eb) return link('https://www.bahn.de/buchung/fahrplan/suche', false);
    const f = new URLSearchParams({
      sts: 'true', so: a.name, zo: b.name, soid: `A=1@L=${ea}@`, zoid: `A=1@L=${eb}@`,
      hd: `${day}T${t.hour}:${t.minute}:00`, hza: 'D', kl: '2',
    });
    // (URLSearchParams writes a space as "+", which the shop's fragment reads as a plus: %20)
    return link(`https://www.bahn.de/buchung/fahrplan/suche#${f.toString().replace(/\+/g, '%20')}`, true);
  }
  const q = ea && eb
    ? new URLSearchParams({ stationOrigEva: ea, stationDestEva: eb, outwardDateTime: `${day}T${t.hour}:${t.minute}` })
    : new URLSearchParams({ stationOrigName: a.name, stationDestName: b.name, outwardDateTime: `${day}T${t.hour}:${t.minute}` });
  return link(`https://shop.oebbtickets.at/de/ticket?${q.toString().replace(/\+/g, '%20')}`, true);
}
