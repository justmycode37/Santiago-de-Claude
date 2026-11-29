// ---- The fare optimizer add-on: trips you confirm are kept on this device (Trip history), and the fare suggestions
//      (pricing-panel.ts, pricing-engine.ts) compare what they cost with travelcards and saver tickets. Its row in the
//      journey's footer (trip-form.ts) takes the place of core's price while Trip history is on. ----
// Trips are kept only while it is on and Trip history too (pricing-history.ts keepTripsWhen). Switched off, nothing
// new is kept; what was kept stays, and Settings › Tickets and travelcards can clear it.
import { load, reloadNote } from '../../lazy.ts';
import { showToast } from '../../toast.ts';
import { PRICING_HISTORY, keepTripsWhen } from '../../pricing-history.ts';
import { SETTINGS } from '../../settings.ts';
import { tripForm } from './trip-form.ts';
import { navRow, section, switchRow } from '../settings-ui.ts';
import type { ExtensionContext } from '../api.ts';

const changed = () => window.dispatchEvent(new Event('pricing-history-change'));

export function activate(ctx: ExtensionContext): void {
  keepTripsWhen(() => SETTINGS.prefs().fareTracking);
  ctx.onDispose(() => {
    keepTripsWhen(null);
    document.querySelector<HTMLDialogElement>('dialog[data-fare-suggestions][open]')?.close();
    changed();
  });

  const openSuggestions = async (trigger: HTMLElement) => {
    if (!SETTINGS.prefs().fareTracking) return;
    try {
      const { openSuggestions: open } = await load(import.meta.url, () => import('./pricing-panel.ts'));
      if (ctx.signal.aborted || !SETTINGS.prefs().fareTracking || !trigger.isConnected) return;
      open({ history: PRICING_HISTORY, trigger, onChange: () => { renderRows(); changed(); } });
    } catch (e) {
      showToast(reloadNote(e, 'to see the fare suggestions') || 'Fare suggestions could not load. Please try again.');
    }
  };

  ctx.contribute('journey.fare', (args) => tripForm(args, openSuggestions));

  // Settings › Tickets and travelcards: Trip history, and the fare suggestions while it is on
  const history = switchRow({
    setting: 'fareTracking', title: 'Trip history', note: 'Save rides you confirm on this device for fare suggestions.',
    icon: { path: 'M3 6h18v4a2 2 0 0 0 0 4v4H3v-4a2 2 0 0 0 0-4zM15 7v2m0 3v1m0 3v1', color: 'var(--navy)' },
  });
  const suggestions = navRow({ title: 'Fare suggestions', onClick: () => openSuggestions(suggestions.row) });
  const rows = document.createElement('div');
  rows.className = 'ext-slot';
  rows.append(history, suggestions.row);
  function renderRows() {
    const count = PRICING_HISTORY.list().length;
    suggestions.row.hidden = !SETTINGS.prefs().fareTracking;
    suggestions.note!.textContent = count ? `${count} saved ${count === 1 ? 'trip' : 'trips'}` : 'See how your saved trips compare';
  }
  ctx.contribute('settings.parts', { where: 'tickets', element: rows, render: renderRows });

  // Developer options: four weeks of dummy commutes (they need Trip history on, or the suggestions ignore them)
  const dummy = switchRow({ id: 'devDummyTrips', title: 'Dummy trips', note: 'Fill trip history with four weeks of Bern ↔ Zürich commutes. Turning it off removes them; your own trips stay.' });
  const dummyInput = dummy.querySelector('input')!;
  const dummyStatus = document.createElement('p');
  dummyStatus.className = 'set-foot';
  dummyStatus.setAttribute('role', 'status');
  dummyStatus.hidden = true;
  dummyInput.addEventListener('change', () => {
    const on = dummyInput.checked; // read first: switching Trip history on draws the switches again
    if (on && !SETTINGS.prefs().fareTracking) SETTINGS.set({ fareTracking: true });
    const saved = PRICING_HISTORY.setDummy(on);
    dummyStatus.hidden = saved;
    if (!saved) dummyStatus.textContent = 'Could not save the dummy trips.';
    SETTINGS.render();
    changed();
  });
  const dev = section({ title: 'Test: fare suggestions', rows: [dummy] });
  dev.append(dummyStatus);
  ctx.contribute('settings.parts', { where: 'dev', element: dev, render: () => { dummyInput.checked = PRICING_HISTORY.hasDummy(); } });

  // the trips changed (here or in another tab): the rows and the journey's footer follow
  ctx.listen(window, 'pricing-history-change', renderRows);
  ctx.listen(window, 'storage', (e) => {
    const key = (e as StorageEvent).key;
    if (key === 'pricing-trip-history-v1' || key === null) renderRows();
  });
  // Trip history switched on or off: the journey's footer changes row (renderFoot follows the setting itself)
  changed();
}
