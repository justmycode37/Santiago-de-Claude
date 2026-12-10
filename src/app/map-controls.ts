// ---- Map controls: "Show my location"; the simulated clock's chip on the map and its controls in developer mode ----
import { map, setTwoFingerTurn } from './map.ts';
import { SETTINGS } from '../settings.ts';
import { onPosition, userLngLat } from './location.ts';
import { mapPadding } from './pill.ts';
import { stopFollowing } from './vehicle-follow.ts';
import { appSettingsAction, showToast } from '../toast.ts';
import { CLOCK, nowMs } from '../now.ts';
import { fromSwiss, swissDate, swissDayLabel, swissHm } from '../swiss-time.ts';

const locateBtn = document.getElementById('locateBtn')!;
let asking = false;

const isIos = () => /iP(hone|ad|od)/.test(navigator.userAgent) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);
const inApp = () => !!(window as unknown as { Capacitor?: { isNativePlatform?(): boolean } }).Capacitor?.isNativePlatform?.();
// What to do when the browser (or Android, for the app) does not let the page have the location
const blockedText = () => (inApp()
  ? 'Location is off for this app. Allow it in Android’s settings (Permissions › Location), then try again.'
  : isIos()
    ? 'Location is blocked. Allow it in Settings › Privacy & Security › Location Services › Safari Websites, then try again.'
    : 'Location is blocked for this site. Allow it in the browser’s site settings, then try again.');
// (the app: a button to Android's page for it)
const sayBlocked = () => showToast(blockedText(), 8000, inApp() ? appSettingsAction() : null);
async function blocked() {
  try { return (await navigator.permissions.query({ name: 'geolocation' })).state === 'denied'; } catch (e) { return false; }
}

function centreOn(ll: LngLat) {
  stopFollowing(); // the map shows you, not a vehicle
  map.flyTo({ center: ll, zoom: Math.max(map.getZoom(), 16), padding: mapPadding(), speed: 1.4 });
  locateBtn.classList.add('on'); // until the map is moved away
}
function setAsking(on: boolean) {
  asking = on;
  locateBtn.setAttribute('aria-busy', String(on));
}
// Your position when the page has it; else it is asked for, and what stands in the way is said
async function locate() {
  if (userLngLat) { centreOn(userLngLat); return; }
  if (asking) return;
  if (!window.isSecureContext) { showToast('Open this page over HTTPS to use your location.', 6000); return; }
  if (!('geolocation' in navigator)) { showToast('This browser does not support location.', 6000); return; }
  if (await blocked()) { sayBlocked(); return; }
  setAsking(true);
  // (the first visit's introduction may have held the live updates back: they start now)
  if (window.EARLY_GEO && window.EARLY_GEO.start && !window.EARLY_GEO.started) window.EARLY_GEO.start();
  navigator.geolocation.getCurrentPosition((p) => {
    setAsking(false);
    onPosition(p); // (outside Switzerland it says so, and there is nothing to show)
    if (userLngLat) centreOn(userLngLat);
  }, (e) => {
    setAsking(false);
    if (userLngLat) { centreOn(userLngLat); return; } // a fix came in meanwhile
    if (e.code === 1) { sayBlocked(); return; }
    showToast(e.code === 3 ? 'Your location could not be found in time. Try again in a moment.' : 'Your location could not be found.', 8000);
  }, { enableHighAccuracy: true, maximumAge: 10000, timeout: 15000 });
}

// The simulated clock (developer mode, ?clock=; src/clock.ts): a chip at the bottom of the map says it runs, and when
// it is; a tap ends it. Starting or ending it starts the page again, at that time (everything asked for and planned so
// far was for the other).
const chips = () => document.querySelectorAll<HTMLButtonElement>('.clock-chip'); // (the place sheet has a copy: place-sheet.ts)
let chipTimer = 0;
function showClock() {
  const on = CLOCK.simulated();
  chips().forEach((c) => { c.hidden = !on; });
  if (!on) { clearInterval(chipTimer); chipTimer = 0; return; }
  const t = nowMs(), text = `${swissDayLabel(t, Date.now())} ${swissHm(t)}`; // (the day as seen from the real one)
  chips().forEach((c) => {
    c.querySelector('.clock-chip-text')!.textContent = text;
    c.setAttribute('aria-label', `Simulated time: ${text}. Tap to go back to the real time`);
  });
  if (!chipTimer) chipTimer = setInterval(showClock, 5000);
}

// Developer mode → "Test: another time": a Swiss date and time to run the app at, or back to the real time
const devDate = document.getElementById('devClockDate') as HTMLInputElement;
const devTime = document.getElementById('devClockTime') as HTMLInputElement;
const devState = document.getElementById('devClockState')!;
function showDevClock() {
  const t = nowMs();
  if (!devDate.value) devDate.value = swissDate(t);
  if (!devTime.value) devTime.value = swissHm(t);
  devState.textContent = CLOCK.simulated() ? `Running at ${swissDayLabel(t, Date.now())} ${swissHm(t)} (Swiss time).` : '';
  (document.getElementById('devClockStop') as HTMLButtonElement).disabled = !CLOCK.simulated();
}

/** What this part of the page does when it starts (main.ts calls it, in the order the parts start). */
export function start() {
  // Settings › "Turn the map with two fingers" (map.ts)
  setTwoFingerTurn(SETTINGS.prefs().twoFingerTurn);
  SETTINGS.onChange((patch) => { if ('twoFingerTurn' in patch) setTwoFingerTurn(SETTINGS.prefs().twoFingerTurn); });
  locateBtn.addEventListener('click', () => { void locate(); });
  map.on('movestart', (e) => { if (e.originalEvent) locateBtn.classList.remove('on'); });
  document.addEventListener('click', (e) => { if ((e.target as Element).closest?.('.clock-chip')) CLOCK.stop(); }); // (the place sheet's copy comes later)
  document.getElementById('devClockStart')!.addEventListener('click', () => {
    const at = fromSwiss(devDate.value, devTime.value);
    if (!Number.isFinite(at)) { devState.textContent = 'Choose a date and a time.'; return; }
    CLOCK.start(at);
    location.reload();
  });
  document.getElementById('devClockStop')!.addEventListener('click', () => CLOCK.stop());
  showDevClock();
  const wasSimulated = CLOCK.simulated();
  CLOCK.onChange(() => {
    if (wasSimulated && !CLOCK.simulated()) location.reload();
  });
  showClock();
}
