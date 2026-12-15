// The tour is optional. Only an explicit demo link holds back the map and location prompt.
const intro = new URLSearchParams(location.search).get('intro');
if (intro !== null && intro !== '0') document.documentElement.dataset.onboarding = 'first';
