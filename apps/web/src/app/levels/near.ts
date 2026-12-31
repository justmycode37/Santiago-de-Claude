// Whether the map is near enough to a station for its levels. Loads nothing of the app, as it is asked before the rest of it is there.
import { scenePacket } from '../../rules-door.ts';

/** `standing`: metres from the middle of the map to the station whose levels are there, `other`: to one that is ready.
 *  @returns whether the one there is to be made ready, whether the one that is there stays, and whether the other takes its place */
export const near = (at: { zoom: number; standing?: number; other?: number }) =>
  scenePacket<{ asks: boolean; stays: boolean; comes: boolean }>(131, { near: at }).result;
