import { loadRules, rulesNow } from './rules.ts';
export interface Fix {
  ll: LngLat;
  acc: number;
  t: number;
  speed?: number | null;
  course?: number | null;
  simulated?: boolean;
}
interface GpsEstimate {
  ll: LngLat;
  acc: number;
  t: number;
  taken: boolean;
  raw: boolean;
}

// The shared motion boundary uses latitude first and milliseconds.
export const sensorFix = ({ ll, acc, t, speed, course }: Fix) => ({
  ll: [ll[1], ll[0]],
  acc,
  t,
  speed,
  course,
});

export function motion<T>(question: object): T | null {
  const ask = rulesNow();
  if (!ask) {
    void loadRules().catch(() => {});
    return null;
  }
  return ask<T>('motion', question);
}

export class GpsFilter {
  private state?: string;
  reset() {
    this.state = undefined;
  }
  update(f: Fix): GpsEstimate {
    const result = motion<{ state: string; estimate: GpsEstimate }>({
      filter: { state: this.state, fix: sensorFix(f) },
    });
    this.state = result?.state;
    if (!result) return { ll: f.ll, acc: f.acc, t: f.t, taken: false, raw: false };
    const { estimate } = result;
    return { ...estimate, ll: estimate.raw ? f.ll : [estimate.ll[1], estimate.ll[0]] };
  }
}
export const speedOf = (fixes: readonly Fix[]) => motion<number>({ speed: fixes.map(sensorFix) });
