// ---- The engine's holidays (GetHolidays) for src/holidays.ts: asked once its meta lists them ("holidays"), the days
//      from a year ago to two years ahead (some 100 kB); asked again at the next meta when the call failed. Until
//      they have come a place's holiday hours are not said (src/holidays.ts). ----
import { KANTE } from '../engine.ts';
import { dayNumber, holidaysKnown, readHolidays, useHolidays } from '../holidays.ts';
import { nowMs } from '../now.ts';

let asked = false;
/** Called at every answer of the meta (src/app/map.ts). */
export function loadHolidays() {
  if (asked || holidaysKnown() || !KANTE.has('holidays')) return;
  asked = true;
  const today = dayNumber(new Date(nowMs()));
  KANTE.holidays(today - 366, today + 731).then(
    (h) => { useHolidays(readHolidays(h)); },
    () => { asked = false; },
  );
}
