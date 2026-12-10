// ---- The padding to give map.fitBounds() for the room you want around what it shows. MapLibre adds it to the map's
//      own padding, which a camera move with `padding` leaves behind (the place card's, the locate button's, a step's):
//      after a place's card (276 + 409 px of a 838 px screen) a journey's fit asked for 198 + 443 more, did not fit,
//      and the map stayed where it was ("Map cannot fit within canvas"). Given as what is wanted less what the map has,
//      the two make what is wanted: a side may come out below 0, which MapLibre takes as it is (the centre's offset
//      is the same difference, so the result is the fit with exactly `want` and no padding of the map's). ----
import { map } from './map.ts';

export interface Padding { top: number; bottom: number; left: number; right: number }

export function fitPadding(want: Padding): Padding {
  const has = map.getPadding();
  const of = (n: number | undefined) => n || 0;
  return { top: want.top - of(has.top), bottom: want.bottom - of(has.bottom), left: want.left - of(has.left), right: want.right - of(has.right) };
}
