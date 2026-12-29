// Which of its shapes a car is drawn with (apps/ios/Santiago/World/Traffic/TrafficPart.swift). Pure: tests/test_look_models.mts
/** From how large in the picture on something has a finer shape: from larger on while there are too many of them, and as before once there is clearly room, a little in each frame.
 *  So a full station gets simpler without anything changing its shape at once. */
export class Reach {
  by = 1;
  /** Finer shapes came back and were too many at once: so much is drawn without them, and until that is another number they stay away. (Else they would come and go for ever.) */
  private without: number | null = null;
  private tried: 'no' | 'coming' | 'too many' = 'no';
  /** Over so much of its size the finer shape takes the place of the simpler one. */
  static readonly BLEND = 0.15;
  /** How much of the finer shape there is, 0…1. */
  share(size: number, from: number): number {
    return Math.min(1, Math.max(0, (size / (from * this.by) - 1) / Reach.BLEND));
  }
  /** `used`: how much of what there may be would be drawn. Whether it is still on its way. */
  next(used: number): boolean {
    const was = this.by;
    if (used > 0.92) {
      this.by = Math.min(8, was * 1.03);
      if (this.tried === 'coming') this.tried = 'too many';
    } else if (used >= 0.7) this.tried = 'no';
    else if (was > 1) {
      if (this.tried === 'too many') this.without ??= used;
      if (this.without === null || Math.abs(used - this.without) > 0.1)
        [this.by, this.without, this.tried] = [Math.max(1, was / 1.01), null, 'coming'];
    }
    return this.by !== was;
  }
}
/** Its three shapes, of which at most two at a time: all of it, the simpler one, its pictures on a box. Their shares are 1 together. */
export function mixture(shaped: number, whole: number): { near: number; middle: number; box: number } {
  return shaped < 1 ? { near: 0, middle: shaped, box: 1 - shaped } : { near: whole, middle: 1 - whole, box: 0 };
}
