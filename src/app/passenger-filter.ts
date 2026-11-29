// Metres along one identified trip. The engine supplies the motion between fixes. Estimate the
// displacement from that motion, then ease the drawn centre towards it without running backwards.
export class PassengerFilter {
  private bias = 0;
  private biasSpeed = 0;
  private drift = 0;
  private baseline: { at: number; phone: number; prior: number } | null = null;
  private offset: number | null = null;
  private observed = -Infinity;
  private lastFix = -Infinity;
  private phone = 0;
  private priorAtFix = 0;
  private kmM = NaN;
  private at = -Infinity;
  private handover = 0;
  private handoverAt = -Infinity;

  update(now: number, prior: number, halfLength: number, fix?: { at: number; m: number; accuracy: number }) {
    const dt = Math.max(0, (now - this.at) / 1000);
    const step = Math.min(dt, 1);
    if (now - this.observed <= 10000) this.bias += this.drift * step;
    if (fix && fix.at > this.lastFix && now - fix.at <= 5000 && fix.accuracy <= 60) {
      this.lastFix = fix.at;
      // Keep the passenger's first plausible displacement from the centre (especially on a long train).
      const offset = this.offset ?? Math.max(-halfLength, Math.min(halfLength, fix.m - prior));
      const delta = fix.m - offset - prior;
      const innovation = delta - this.bias;
      const elapsed = (fix.at - this.observed) / 1000;
      const residual = (fix.m - this.phone) - (prior - this.priorAtFix);
      if (elapsed > 25 || Math.abs(residual) <= Math.max(24, Math.min(45, 2 * fix.accuracy)) + 2 * elapsed) {
        const stationary = Math.abs(prior - this.priorAtFix) < 1 && Math.abs(fix.m - this.phone) <= Math.max(10, fix.accuracy);
        this.offset = offset;
        if (!stationary || elapsed > 25) this.bias += innovation * (this.observed === -Infinity ? 1 : 18 / (18 + Math.max(3, fix.accuracy)));
        // Velocity from a longer baseline than two jittery fixes. This lets the phone put a
        // tram at a red light even when the stop times have it still rolling down the street.
        const base = this.baseline, seconds = base ? (fix.at - base.at) / 1000 : 0;
        if (!base || elapsed > 25) { this.baseline = { at: fix.at, phone: fix.m, prior }; this.drift = 0; }
        else if (seconds >= 6) {
          const measured = Math.abs(fix.m - base.phone) < fix.accuracy ? 0 : fix.m - base.phone;
          const speedError = (measured - (prior - base.prior)) / seconds;
          this.drift += (speedError - this.drift) * 20 / (20 + Math.max(3, fix.accuracy));
          this.baseline = { at: fix.at, phone: fix.m, prior };
        }
        if (this.observed === -Infinity) {
          const centre = prior + this.bias;
          this.handover = Number.isFinite(this.kmM) ? this.kmM - centre : 0;
          this.handoverAt = now;
          this.kmM = centre;
          this.prevPrior = prior;
        }
        this.observed = fix.at;
        this.phone = fix.m;
        this.priorAtFix = prior;
      }
    }
    if (now - this.observed > 10000) { this.bias *= Math.exp(-dt / 5); this.drift = 0; }
    const advance = Math.min(90 * dt, Math.max(0, prior - this.prevPrior));
    const predicted = Number.isFinite(this.kmM) ? this.kmM + advance : prior;
    const target = prior + this.bias;
    const error = target - predicted;
    const wanted = Math.max(-90, Math.min(90, this.drift + error / 3));
    this.biasSpeed += Math.max(-1.2 * step, Math.min(1.2 * step, wanted - this.biasSpeed));
    const correction = this.biasSpeed * step;
    this.kmM = Math.max(Number.isFinite(this.kmM) ? this.kmM : prior, predicted + correction);
    this.prevPrior = prior;
    this.at = now;
    const t = Math.min(1, (now - this.handoverAt) / 2000);
    return this.kmM + this.handover * (1 - t * t * (3 - 2 * t));
  }
  rebase(metres: (m: number) => number) {
    if (!Number.isFinite(this.kmM)) return;
    this.handover = metres(this.kmM + this.handover) - metres(this.kmM);
    this.kmM = metres(this.kmM);
    this.bias = metres(this.prevPrior + this.bias) - metres(this.prevPrior);
    this.prevPrior = metres(this.prevPrior);
    this.phone = metres(this.phone);
    this.priorAtFix = metres(this.priorAtFix);
    this.biasSpeed = this.drift = 0;
    this.baseline = null;
  }
  get lastObservation() { return this.observed; }
  private prevPrior = 0;
}
