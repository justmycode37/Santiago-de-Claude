import { ONBOARDING, USED_BEFORE } from '../storage-names.ts';

let show = false;
try {
  const sp = new URLSearchParams(location.search), flag = sp.get('intro');
  if (flag !== null || (!/^#(s|r|journey)=/.test(location.hash) && !sp.has('resume'))) {
    const seen = localStorage.getItem(ONBOARDING);
    if (flag === '0') localStorage.setItem(ONBOARDING, 'done');
    else if (flag !== null || seen === 'started') show = true;
    else if (!seen) {
      const used = USED_BEFORE.some((k) => localStorage.getItem(k) !== null);
      localStorage.setItem(ONBOARDING, used ? 'done' : 'started');
      show = !used;
    }
  }
} catch {}
if (show) document.documentElement.dataset.onboarding = 'first';
