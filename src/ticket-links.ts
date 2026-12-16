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

export const ticketTime = (ms: number) => Object.fromEntries(new Intl.DateTimeFormat('en-GB', {
  timeZone: 'Europe/Zurich', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', hourCycle: 'h23',
}).formatToParts(new Date(ms)).map((p) => [p.type, p.value])) as Record<'year' | 'month' | 'day' | 'hour' | 'minute', string>;

/** The shop for a journey from `from`: the one of the country it starts in. sbb.ch for Switzerland and Liechtenstein,
 *  and, as before Germany and Austria came, wherever else the Swiss timetable starts one (Milano, Paris) or the id does
 *  not say the country. */
export const shopFor = (from: TicketEnd): TicketShop => SHOP_OF[from.country || countryOf(from.id) || ''] || 'sbb';

export function ticketLinkFor(a: TicketEnd, b: TicketEnd, depMs: number): TicketLink | null {
  if (!Number.isFinite(depMs)) return null;
  const shop = shopFor(a), t = ticketTime(depMs), day = `${t.year}-${t.month}-${t.day}`;
  const num = (e: TicketEnd) => (e.number ? String(e.number) : uicNumberOf(e.id)), ea = num(a), eb = num(b);
  const link = (url: string, exact: boolean): TicketLink => ({ shop, label: SHOP_LABEL[shop], url, exact });
  const qs = (p: Record<string, string>) => new URLSearchParams(p).toString().replace(/\+/g, '%20'); // (URLSearchParams writes "+", shops read %20)
  if (shop === 'sbb') {
    if (!ea || !eb) return link('https://www.sbb.ch/en', false);
    const stop = (e: TicketEnd, id: string) => `${e.name.replace(/[_~]/g, ' ')}_I${id}`;
    return link(`https://www.sbb.ch/en/offer?${new URLSearchParams({ stops: `${stop(a, ea)}~${stop(b, eb)}`, day, time: `${t.hour}_${t.minute}`, moment: 'dep', trip: '0_0' })}`, true);
  }
  if (shop === 'db') {
    return !ea || !eb ? link('https://www.bahn.de/buchung/fahrplan/suche', false)
      : link(`https://www.bahn.de/buchung/fahrplan/suche#${qs({ sts: 'true', so: a.name, zo: b.name, soid: `A=1@L=${ea}@`, zoid: `A=1@L=${eb}@`, hd: `${day}T${t.hour}:${t.minute}:00`, hza: 'D', kl: '2' })}`, true);
  }
  const outwardDateTime = `${day}T${t.hour}:${t.minute}`;
  return link(`https://shop.oebbtickets.at/de/ticket?${qs(ea && eb ? { stationOrigEva: ea, stationDestEva: eb, outwardDateTime } : { stationOrigName: a.name, stationDestName: b.name, outwardDateTime })}`, true);
}
