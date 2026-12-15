// Ticket shop deep links for sbb.ch (CH/LI/fallback), bahn.de (DE), and shop.oebbtickets.at (AT).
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

export const shopFor = (from: TicketEnd): TicketShop => SHOP_OF[from.country || countryOf(from.id) || ''] || 'sbb';

export function ticketLinkFor(a: TicketEnd, b: TicketEnd, depMs: number): TicketLink | null {
  const shop = shopFor(a);
  if (!Number.isFinite(depMs)) return null;
  const t = ticketTime(depMs), day = `${t.year}-${t.month}-${t.day}`;
  const num = (e: TicketEnd) => (e.number ? String(e.number) : uicNumberOf(e.id));
  const ea = num(a), eb = num(b), link = (url: string, exact: boolean): TicketLink => ({ shop, label: SHOP_LABEL[shop], url, exact });
  if (shop === 'sbb') {
    if (!ea || !eb) return link('https://www.sbb.ch/en', false);
    const stop = (e: TicketEnd, id: string) => `${e.name.replace(/[_~]/g, ' ')}_I${id}`;
    return link(`https://www.sbb.ch/en/offer?${new URLSearchParams({ stops: `${stop(a, ea)}~${stop(b, eb)}`, day, time: `${t.hour}_${t.minute}`, moment: 'dep', trip: '0_0' })}`, true);
  }
  if (shop === 'db') {
    if (!ea || !eb) return link('https://www.bahn.de/buchung/fahrplan/suche', false);
    const f = new URLSearchParams({ sts: 'true', so: a.name, zo: b.name, soid: `A=1@L=${ea}@`, zoid: `A=1@L=${eb}@`, hd: `${day}T${t.hour}:${t.minute}:00`, hza: 'D', kl: '2' });
    return link(`https://www.bahn.de/buchung/fahrplan/suche#${f.toString().replace(/\+/g, '%20')}`, true);
  }
  const q = new URLSearchParams(ea && eb
    ? { stationOrigEva: ea, stationDestEva: eb, outwardDateTime: `${day}T${t.hour}:${t.minute}` }
    : { stationOrigName: a.name, stationDestName: b.name, outwardDateTime: `${day}T${t.hour}:${t.minute}` });
  return link(`https://shop.oebbtickets.at/de/ticket?${q.toString().replace(/\+/g, '%20')}`, true);
}
