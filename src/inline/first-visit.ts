// Only an explicit tour link holds back the map and the location prompt.
// Preserve the migration for devices that used Santiago before add-on settings.
import { ONBOARDING, USED_BEFORE, storageName } from '../storage-names.ts';

const intro = new URLSearchParams(location.search).get('intro');
if (intro !== null && intro !== '0') document.documentElement.dataset.onboarding = 'first';
else {
  try {
    const key = storageName(ONBOARDING);
    if (intro === '0' || (!localStorage.getItem(key) && USED_BEFORE.some(k => localStorage.getItem(storageName(k)) !== null)))
      localStorage.setItem(key, 'done');
  } catch { /* storage unavailable */ }
}
