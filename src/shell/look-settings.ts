// The new look shows the live vehicles from the start, as the iPhone app does, to who has no settings yet. Saved settings
// stay as they are (someone may have switched them off), and with the old look they are as they were.
import { textKey } from '../store.ts';
import { SETTINGS as SAVED } from '../storage-names.ts';
import { SETTINGS } from '../settings.ts';
import { lookLost, vehiclesFor } from './look.ts';
const KEY = textKey('look-vehicles');
export function keepLookSettings(look13: boolean) {
  if (lookLost()) return; // (the old look for one visit only)
  const now = vehiclesFor(look13, KEY.get(), SETTINGS.prefs().liveVehicles, textKey(SAVED).get() !== null);
  if (now.keep !== undefined) KEY.set(now.keep);
  if (now.show !== undefined) SETTINGS.set({ liveVehicles: now.show });
}
