// What lies over the map: the planner above it, a sheet below or beside it. What the map was sent to and what is chosen on it stay in the part
// that leaves free; how is the engine's (docs/map-engine.md).
import { TRIP } from '../shell/trip-seam.ts';
import { topUiBottom } from './layout-top.ts';
import { mapBarSpace, mapSpace } from './map-space.ts';
import { SETTLES, map, type Room } from './map.ts';
import { journey, placeView, sheet } from './state.ts';

/** Room between what is fitted and what lies over the edges, px (`mapSpace` counts it too). */
const APART: Room = { left: 48, top: 40, right: 48, bottom: 64 },
  /** The card over a chosen place. */
  CARD = 170,
  /** A sheet that is pulled up leaves so much, or what is sent there would be nowhere. */
  LEAST = 180;
const is = (c: string) => document.body.classList.contains(c);

export function mapCover(): Room {
  // (the sheet of the plain map moves the map along with it: home.ts)
  if (is('home-open') && !is('journey-mode')) return map.room;
  const top = Math.max(56, topUiBottom()),
    from = is('journey-mode') && !is('trip-away') ? Math.max(0, window.innerHeight - sheet.y) : placeView.covered,
    isBeside = window.innerWidth >= 700 && !!(from || placeView.side),
    foot = Math.max(mapBarSpace() + 12, mapSpace.foot) - APART.bottom,
    side = (isBeside ? mapSpace.sheet : mapSpace.side) - APART.left;
  return {
    left: side + (TRIP.look && (TRIP.look.still() || (journey.list && isBeside)) ? 36 : 0),
    top: top + (placeView.card ? CARD : 0),
    right: 0,
    bottom: Math.max(0, isBeside ? 0 : Math.min(from, window.innerHeight - top - LEAST), foot),
  };
}
/** A sheet has come, or has another height. */
export function coverMap() {
  // (on a journey the camera stands where the way ahead is seen: follow-cam.ts)
  if (!is('following-position')) map.cover(mapCover(), SETTLES);
}
export const allOf = (nearest: number, room = mapCover()) => ({ room, apart: APART, nearest });
/** The view that shows them all in what is free of the sheet, on north. */
export const showAll = (places: LngLat[], nearest = 17) => map.show(places, allOf(nearest), 700);
