// Only an explicit tour link holds back the map and the location prompt.
// Preserve the migration for devices that used Santiago before add-on settings.
import { ONBOARDING, USED_BEFORE } from '../storage-names.ts';

const intro = new URLSearchParams(location.search).get('intro');
if (intro !== null && intro !== '0') document.documentElement.dataset.onboarding = 'first';
else {
  try {
    if (intro === '0' || (!localStorage.getItem(ONBOARDING) && USED_BEFORE.some(k => localStorage.getItem(k) !== null)))
      localStorage.setItem(ONBOARDING, 'done');
  } catch { /* storage unavailable */ }
}
