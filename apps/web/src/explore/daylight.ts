// When the sun rises and sets, to a few minutes (the usual approximation, after the U.S. weather service's). Mountains are not in it.
import { fromSwiss, swissDate } from '../swiss-time.ts';
export interface Daylight {
  rise: number;
  set: number;
}
const EPOCH = 946_728_000,
  DAY = 86_400,
  RAD = Math.PI / 180;
/** The day that `ms` is in, by the Swiss clock; null where the sun does not rise or set that day. */
export function daylight(ms: number, [lng, lat]: LngLat): Daylight | null {
  const noon = fromSwiss(swissDate(ms), '12:00') / 1000,
    mean = Math.round((noon - EPOCH) / DAY) - lng / 360;
  const anomaly = ((357.5291 + 0.98560028 * mean) % 360) * RAD,
    centre = 1.9148 * Math.sin(anomaly) + 0.02 * Math.sin(2 * anomaly) + 0.0003 * Math.sin(3 * anomaly);
  const long = ((anomaly / RAD + centre + 282.9372) % 360) * RAD,
    transit = mean + 0.0053 * Math.sin(anomaly) - 0.0069 * Math.sin(2 * long),
    tilt = Math.asin(Math.sin(long) * Math.sin(23.4397 * RAD));
  // (the sun's upper edge, and what the air bends)
  const hour = (Math.sin(-0.833 * RAD) - Math.sin(lat * RAD) * Math.sin(tilt)) / (Math.cos(lat * RAD) * Math.cos(tilt));
  if (Math.abs(hour) > 1) return null;
  const half = Math.acos(hour) / (2 * Math.PI),
    at = (day: number) => (EPOCH + day * DAY) * 1000;
  return { rise: at(transit - half), set: at(transit + half) };
}
