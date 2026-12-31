// Which level of a station the map shows: by itself, where the traveller is or is about to be, or by hand. The rules decide (docs/shared-logic.md, "The level map").
import { openStation } from '../../station-route.ts';
import { answer, type Scene } from './scene.ts';
import type { P } from './field.ts';

/** A walk's part in the station. */
export interface WalkHere {
  /** By its levels, for the rules. */
  way: object;
  /** From where to where of it is in the station, metres. */
  span: [number, number];
  /** Its last level, if that is at this station. */
  end: number | null;
}
export interface WalkLine {
  /** In metres round the station. */
  line: P[];
  /** The level at each place. Our own router has them by the model of `levelsOf` already, everybody else by the numbers of the signs. */
  levels?: readonly (number | null)[];
  levelsOf?: string;
}
/** @param holds whether a place is in the station  @returns null: it has no part there */
export const walkHere = (
  { key, survey }: Pick<Scene, 'key' | 'survey'>,
  parts: WalkLine[],
  holds: (p: P) => boolean,
): WalkHere | null =>
  answer({
    walk: {
      ...{ key, station: survey && openStation(survey).id },
      parts: parts.map(({ line, levels, levelsOf }) => ({ line, levels, levelsOf })),
      inside: parts.flatMap(({ line }) => line.map(holds)),
    },
  });

/** What the traveller does at the station now. */
export interface Play {
  /** The step of the journey: another one, and what was chosen by hand is over. */
  step: string;
  /** They are on it; else it is only looked at. */
  followed: boolean;
  walk?: WalkHere;
  /** How far along their walk they are. */
  metres?: number;
  /** Without a walk: where they wait. */
  level?: number;
}
interface Shown {
  state: string;
  /** The level to be shown; null: the station as it is seen from outside. */
  level: number | null;
  /** The one the traveller is on. */
  here: number | null;
  byHand: boolean;
}
export class Guide {
  private readonly floors: number[];
  shown: Shown = { state: '', level: null, here: null, byHand: false };
  constructor(floors: number[]) {
    this.floors = floors;
  }
  go(play: Play | null) {
    this.shown = answer({ go: { state: this.shown.state, floors: this.floors, play } });
  }
  choose(level: number | null) {
    this.shown = answer({ choose: { state: this.shown.state, level } });
  }
}
