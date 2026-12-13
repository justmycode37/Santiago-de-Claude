// First visit on this device: the introduction (onboarding.ts) comes before the map and before the location prompt.
// 'onboarding' in localStorage: 'started' until it has been finished, then 'done'. A device that has used the app
// before never sees it. ?intro shows it again, ?intro=0 switches it off (tests, screen recordings).
import { ONBOARDING, USED_BEFORE } from '../storage-names.ts';

(function () {
  let show = false;
  try {
    const flag = new URLSearchParams(location.search).get('intro');
    // (a shared journey, and the privacy page: read before anything else, the introduction comes the next time)
    if (flag === null && (/^#(s|r|journey)=/.test(location.hash) || location.hash === '#settings/privacy')) return;
    if (flag === null && new URLSearchParams(location.search).has('resume')) return; // (the app started again: app/resume.ts)
    const seen = localStorage.getItem(ONBOARDING);
    if (flag === '0') localStorage.setItem(ONBOARDING, 'done');
    else if (flag !== null || seen === 'started') show = true;
    else if (!seen) {
      const used = USED_BEFORE.some((k) => localStorage.getItem(k) !== null);
      localStorage.setItem(ONBOARDING, used ? 'done' : 'started');
      show = !used;
    }
  } catch (e) {} // nothing can be remembered here: better never than on every visit
  if (show) document.documentElement.dataset.onboarding = 'first';
})();
