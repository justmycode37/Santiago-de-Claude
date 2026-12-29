// What to take instead of a journey that does not run, as in the iPhone app.
/** One journey of the list: when it leaves and is there, and whether it can still be made. */
export interface Way {
  start: number;
  end: number;
  runs: boolean;
}
/** The first after `was`; where there is none, the last before it. What is there later than `by` comes last. */
export function nextWay<T extends Way>(list: T[], was: number, now: number, by = Infinity): T | null {
  const ways = list.filter((w) => w.runs && w.start > now).sort((a, b) => a.start - b.start),
    inTime = ways.filter((w) => w.end <= by);
  const after = (l: T[]) => l.find((w) => w.start >= was) ?? l.at(-1);
  return after(inTime) ?? after(ways) ?? null;
}
