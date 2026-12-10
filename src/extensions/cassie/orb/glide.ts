/**
 * A move from one place to another that starts slowly, is fastest half-way and arrives
 * slowly: the place follows 6s⁵ − 15s⁴ + 10s³ over its time, the same curve as a change of
 * the orb's picture (`changeEase` in orb-field.ts).
 *
 * A move may be sent somewhere else before it has arrived. It then lets the speed it has
 * run out over a short while and sets off for the new place in the same breath, so
 * nothing jumps or stops dead, and it never passes the place it was heading for.
 */

/** The longest a move that is sent on takes to lose the speed it had, in seconds. */
const BRAKE_SECONDS = 0.3;

export class Glide {
  /** Where it is. */
  place: number;
  /** How fast it moves, per second. */
  speed = 0;
  private from: number;
  private to: number;
  private begun = 0;
  private seconds = 0;
  // Sent on while moving: the speed it had, how long that takes to run out, and how far it carries.
  private carried = 0;
  private brake = 0;
  private drift = 0;

  constructor(place: number) {
    this.place = this.from = this.to = place;
  }

  /** Where it is going. */
  get goal(): number {
    return this.to;
  }

  /** Puts it at `place` at once. */
  set(place: number): void {
    this.place = this.from = this.to = place;
    this.speed = this.carried = this.brake = this.drift = 0;
    this.seconds = 0;
  }

  /**
   * Sets off for `to` at the moment `now` (seconds), to take `seconds`. One that rests
   * first waits for `wait` seconds; one that is moving turns at once and has the time of
   * the wait on top, so that it still arrives when it would have.
   */
  go(to: number, now: number, seconds: number, wait = 0): void {
    this.at(now);
    if (!(seconds > 0 && Number.isFinite(seconds))) return this.set(to);
    if (!(wait > 0 && Number.isFinite(wait))) wait = 0;
    const speed = this.speed;
    const heading = this.to;
    const resting = speed === 0;
    this.from = this.place;
    this.to = to;
    this.begun = resting ? now + wait : now;
    this.seconds = resting ? seconds : seconds + wait;
    this.carried = speed;
    this.brake = 0;
    if (!resting) {
      // The room for its speed to run out: up to the new place if that lies ahead, else
      // up to the place it was heading for.
      const ahead = (to - this.place) * Math.sign(speed);
      const room = ahead > 0 ? ahead : Math.abs(heading - this.place);
      this.brake = Math.min(BRAKE_SECONDS, this.seconds, (3 * room) / Math.abs(speed));
    }
    this.drift = (speed * this.brake) / 3;
  }

  /** Where it is at the moment `now`. */
  at(now: number): number {
    if (this.seconds === 0) return this.place;
    const since = now - this.begun;
    const s = since / this.seconds;
    if (s >= 1) {
      this.set(this.to);
    } else if (since > 0) {
      const s2 = s * s;
      // The speed it had runs out as (1 − u)²; what it carries in that time is its sum.
      const u = this.brake > 0 ? Math.min(1, since / this.brake) : 1;
      const left = 1 - u;
      const way = this.to - this.from - this.drift;
      this.place =
        this.from +
        this.carried * this.brake * (u - u * u + (u * u * u) / 3) +
        way * s2 * s * (s * (6 * s - 15) + 10);
      this.speed = this.carried * left * left + (way * 30 * s2 * (1 - s) * (1 - s)) / this.seconds;
    } else {
      // Not set off yet (or asked about an earlier moment): where and as fast as it began.
      this.place = this.from;
      this.speed = this.carried;
    }
    return this.place;
  }
}
