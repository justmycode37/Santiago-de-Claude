// First visit on this device: the introduction (onboarding.ts) comes before the map and before the location prompt.
// 'onboarding' in localStorage: 'started' until it has been finished, then 'done'. A device that has used the app
// before never sees it. ?intro shows it again, ?intro=0 switches it off (tests, screen recordings).
// A new device also keeps "no add-ons" now, as its own choice: the app starts lean, and the add-ons are offered where
// they fit (src/extensions/suggest.ts). The rule itself is first-visit-rule.ts.
import { EXTENSIONS, ONBOARDING } from '../storage-names.ts';
import { firstVisit } from '../first-visit-rule.ts';

(function () {
  let show = false;
  try {
    const q = new URLSearchParams(location.search);
    const skip = /^#(s|r|journey)=/.test(location.hash) || q.has('resume'); // (resume: the app started again: app/resume.ts)
    const v = firstVisit((k) => localStorage.getItem(k), q.get('intro'), skip);
    if (v.onboarding) localStorage.setItem(ONBOARDING, v.onboarding);
    if (v.lean) localStorage.setItem(EXTENSIONS, '{"v":1,"on":{}}');
    show = v.show;
  } catch (e) {} // nothing can be remembered here: better never than on every visit
  if (show) document.documentElement.dataset.onboarding = 'first';
})();
