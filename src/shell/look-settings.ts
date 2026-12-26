// The new look shows the live vehicles from the start, as the iPhone app does. With the old look they are as they were.
import { textKey } from '../store.ts';
import { SETTINGS } from '../settings.ts';
const KEY = textKey('look-vehicles');
export function keepLookSettings(look13: boolean) {
  const was = KEY.get(), shown = SETTINGS.prefs().liveVehicles;
  if (look13 && !was) {
    KEY.set(shown ? 'own' : 'on');
    if (!shown) SETTINGS.set({ liveVehicles: true });
  } else if (!look13 && was) {
    KEY.remove();
    if (was === 'on' && shown) SETTINGS.set({ liveVehicles: false });
  }
}
