// Ticket shop deep links by start-station country (sbb.ch, bahn.de, ÖBB; docs/regions.md) on CH/DE/AT Europe/Zurich wall clock.
import { countryOf, uicNumberOf } from './station-id.ts';

export interface TicketEnd { name: string; id: string; number?: number | null; country?: string | null }
export type TicketShop = 'sbb' | 'db' | 'oebb';
export interface TicketLink { shop: TicketShop; label: string; url: string; exact: boolean }
export const SHOP_LABEL: Record<TicketShop, string> = { sbb: 'sbb.ch', db: 'bahn.de', oebb: 'ÖBB' };
const SHOP_OF: Record<string, TicketShop> = { de: 'db', at: 'oebb' };

export const ticketTime = (ms: number) => Object.fromEntries(new Intl.DateTimeFormat('en-GB', {
  timeZone: 'Europe/Zurich', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', hourCycle: 'h23',
}).formatToParts(new Date(ms)).map((p) => [p.type, p.value])) as Record<'year' | 'month' | 'day' | 'hour' | 'minute', string>;
/** Origin-country ticket shop (defaults to sbb.ch for CH/LI, cross-border Swiss-timetable origins, or unknown). */
export const shopFor = (from: TicketEnd): TicketShop => SHOP_OF[from.country || countryOf(from.id) || ''] || 'sbb';

export function ticketLinkFor(a: TicketEnd, b: TicketEnd, depMs: number): TicketLink | null {
  if (!Number.isFinite(depMs)) return null;
  const shop = shopFor(a), t = ticketTime(depMs), day = `${t.year}-${t.month}-${t.day}`;
  const num = (e: TicketEnd) => (e.number ? String(e.number) : uicNumberOf(e.id)), ea = num(a), eb = num(b);
  const link = (url: string, exact: boolean): TicketLink => ({ shop, label: SHOP_LABEL[shop], url, exact });
  const qs = (p: Record<string, string>) => new URLSearchParams(p).toString().replace(/\+/g, '%20'); // shops expect %20, not +
  if (shop === 'sbb') {
    if (!ea || !eb) return link('https://www.sbb.ch/en', false);
    const stop = (e: TicketEnd, id: string) => `${e.name.replace(/[_~]/g, ' ')}_I${id}`;
    return link(`https://www.sbb.ch/en/offer?${new URLSearchParams({ stops: `${stop(a, ea)}~${stop(b, eb)}`, day, time: `${t.hour}_${t.minute}`, moment: 'dep', trip: '0_0' })}`, true);
  }
  if (shop === 'db')
    return !ea || !eb ? link('https://www.bahn.de/buchung/fahrplan/suche', false)
      : link(`https://www.bahn.de/buchung/fahrplan/suche#${qs({ sts: 'true', so: a.name, zo: b.name, soid: `A=1@L=${ea}@`, zoid: `A=1@L=${eb}@`, hd: `${day}T${t.hour}:${t.minute}:00`, hza: 'D', kl: '2' })}`, true);
  const outwardDateTime = `${day}T${t.hour}:${t.minute}`;
  return link(`https://shop.oebbtickets.at/de/ticket?${qs(ea && eb ? { stationOrigEva: ea, stationDestEva: eb, outwardDateTime } : { stationOrigName: a.name, stationDestName: b.name, outwardDateTime })}`, true);
}
