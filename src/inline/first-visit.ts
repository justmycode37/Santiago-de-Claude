import { ONBOARDING, USED_BEFORE } from '../storage-names.ts';

(function () {
  let show = false;
  try {
    const flag = new URLSearchParams(location.search).get('intro');
    if (flag === null && (/^#(s|r|journey)=/.test(location.hash) || new URLSearchParams(location.search).has('resume'))) return;
    const seen = localStorage.getItem(ONBOARDING);
    if (flag === '0') localStorage.setItem(ONBOARDING, 'done');
    else if (flag !== null || seen === 'started') show = true;
    else if (!seen) {
      const used = USED_BEFORE.some((k) => localStorage.getItem(k) !== null);
      localStorage.setItem(ONBOARDING, used ? 'done' : 'started');
      show = !used;
    }
  } catch {}
  if (show) document.documentElement.dataset.onboarding = 'first';
})();
