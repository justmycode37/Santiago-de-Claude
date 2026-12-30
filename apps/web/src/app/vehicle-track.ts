// The rails or the lane a vehicle lies on, from its rear on past its front as far as it needs to brake: where two of them come together, one has to wait for the other.
// The iPhone app's VehicleTrack.swift. Pure: tests/test_look_models.mts
import { rulesNow } from '../rules.ts';
type V2 = [number, number];
/** A stretch of one on which another is too near: where that begins and ends, metres along it, and where along the other it begins (`there`). `deep`: they would lie in each other, not only touch.
 *  `turn`: the cosine of the angle between them, 1 the same way. `right`: the other's middle line lies this far to its right, at least and at most. */
export interface Contact {
  from: number;
  to: number;
  there: number;
  deep: boolean;
  turn: number;
  right: V2;
}
/** On each of them; null: the other does not lie in its way. `ahead`: neither does yet, their ways come together ahead of both. */
export interface Meeting {
  a: Contact | null;
  b: Contact | null;
  ahead: boolean;
}
export class Track {
  private data: { line: V2[]; body: number; width: number };
  private constructor(line: V2[], body: number, width: number) {
    this.data = { line, body, width };
  }
  static of(line: V2[], body: number, width: number) {
    return line.length > 1 ? new Track(line, body, width) : null;
  }
  meeting(other: Track): Meeting | null {
    return rulesNow()?.<Meeting | null>('vehicle-map', { meeting: [this.data, other.data] }) ?? null;
  }
}
