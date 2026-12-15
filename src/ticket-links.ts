// Ticket shop deep links by start-station country (docs/regions.md, "Ticket shops"):
//   sbb.ch   /en/offer?stops=Name_I<UIC>~Name_I<UIC>&day=YYYY-MM-DD&time=HH_mm&moment=dep&trip=0_0
//   bahn.de  /buchung/fahrplan/suche#sts=true&so=<name>&zo=<name>&soid=A=1@L=<EVA>@&zoid=A=1@L=<EVA>@
//            &hd=YYYY-MM-DDTHH:mm:00&hza=D&kl=2  (names without EVA find nothing -> empty search)
//   ÖBB      shop.oebbtickets.at/de/ticket?stationOrigEva=<EVA>&stationDestEva=<EVA>&outwardDateTime=YYYY-MM-DDTHH:mm
//            (or stationOrigName= / stationDestName= when EVA numbers are absent)
// Times are timetabled departures on the CH/DE/AT wall clock (Europe/Zurich).
import { countryOf, uicNumberOf } from './station-id.ts';

export interface TicketEnd { name: string; id: string; number?: number | null; country?: string | null }
export type TicketShop = 'sbb' | 'db' | 'oebb';
export interface TicketLink { shop: TicketShop; label: string; url: string; exact: boolean }
export const SHOP_LABEL: Record<TicketShop, string> = { sbb: 'sbb.ch', db: 'bahn.de', oebb: 'ÖBB' };
const SHOP_OF: Record<string, TicketShop> = { de: 'db', at: 'oebb' };

export function ticketTime(ms: number) {
  return Object.fromEntries(new Intl.DateTimeFormat('en-GB', {
    timeZone: 'Europe/Zurich', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', hourCycle: 'h23',
  }).formatToParts(new Date(ms)).map((p) => [p.type, p.value])) as Record<'year' | 'month' | 'day' | 'hour' | 'minute', string>;
}

/** The shop for a journey from `from`: the one of the country it starts in. sbb.ch for Switzerland and Liechtenstein,
 *  and, as before Germany and Austria came, wherever else the Swiss timetable starts one (Milano, Paris) or the id does
 *  not say the country. */
export const shopFor = (from: TicketEnd): TicketShop => SHOP_OF[from.country || countryOf(from.id) || ''] || 'sbb';

export function ticketLinkFor(a: TicketEnd, b: TicketEnd, depMs: number): TicketLink | null {
  const shop = shopFor(a);
  if (!Number.isFinite(depMs)) return null;
  const t = ticketTime(depMs);
  const day = `${t.year}-${t.month}-${t.day}`;
  const num = (e: TicketEnd) => (e.number ? String(e.number) : uicNumberOf(e.id));
  const ea = num(a);
  const eb = num(b);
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
  const q = new URLSearchParams(ea && eb
    ? { stationOrigEva: ea, stationDestEva: eb, outwardDateTime: `${day}T${t.hour}:${t.minute}` }
    : { stationOrigName: a.name, stationDestName: b.name, outwardDateTime: `${day}T${t.hour}:${t.minute}` });
  return link(`https://shop.oebbtickets.at/de/ticket?${q.toString().replace(/\+/g, '%20')}`, true);
}
