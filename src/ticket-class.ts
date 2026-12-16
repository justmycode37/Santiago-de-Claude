// The class the traveller rides in, 1st or 2nd (kept in the browser, `stv-class`): chosen in the 3D station view, where
// the coach plan looks for a seat in it, and read by the journey list, which shows the crowding and the price of that
// class. A module of its own so that the list does not pull in the station view, which is loaded only when opened.
import { defineKey } from './store.ts';

export type TicketClass = 1 | 2;
export const CLASS_KEY = defineKey<TicketClass>('stv-class', { parse: (raw) => (raw === '1' ? 1 : 2), serialize: String, default: () => 2 });
