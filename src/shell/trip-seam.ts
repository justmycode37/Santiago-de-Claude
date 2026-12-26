/** Where the new look's journey (trip.ts) joins the app's own sheet. Empty without ?look=13: nothing of it is then called, nor loaded. */
import type { Detent, Positions } from '../util.ts';
/** What the sheet's head knows as it is built: the state of the journey on show. */
export interface TripState { following: boolean; start: number; end: number; now: number; ended: boolean; trouble: boolean; arrived: boolean }
export interface TripLook {
  head(el: HTMLElement, s: TripState): void;
  body(el: Element): void;
  foot(): void;
  /** Where the sheet stops, from where the app would have it. */
  heights<P extends Positions>(p: P): P;
  placed(d: Detent): void;
  /** A finger pulls it. */
  held(): void;
  /** Nothing to pull: the sheet is the column. */
  still(): boolean;
  /** A part of the sheet that scrolls by itself while the sheet is low. */
  scrolls(target: Node): boolean;
}
export const TRIP: { look: TripLook | null } = { look: null };
