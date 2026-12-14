// ---- Settings › Personal preferences: the travel passes of Germany and Austria the traveller holds (src/passes.ts),
//      under the Half Fare switch. Shown only while the app covers the country (plan decision 12: what a region does
//      not have is not offered); for Switzerland alone, nothing here. ----
import { switchRow } from '../extensions/settings-ui.ts';
import { PASS_PRICES, heldPasses, holdPass, onPassesChange, type PassId } from '../passes.ts';
import { coveredCountries, onCoveredCountries } from '../stop-region.ts';

// The rows: the passes that cover journeys, and the discount cards (the regional KlimaTickets are left out: the app
// cannot tell which journeys they cover, src/passes.ts covers()).
const ROWS: { id: PassId; note: string }[] = [
  { id: 'deutschlandticket', note: 'Regional and local transport in Germany. Journeys on it show as covered.' },
  { id: 'bahncard25', note: '25 % off bahn.de’s fares.' },
  { id: 'bahncard50', note: '50 % off bahn.de’s Flexpreis, 25 % off its Sparpreis.' },
  { id: 'bahncard100', note: 'Trains in Germany. Journeys on them show as covered.' },
  { id: 'klimaticket', note: 'Public transport in Austria. Journeys on it show as covered.' },
  { id: 'vorteilscard', note: 'Up to half off ÖBB’s Standard-Ticket.' },
];
const CARD = { path: 'M3 6h18v12H3zM3 10h18M7 15h5', color: 'var(--navy)' };

let box: HTMLElement | null = null;
const inputs = new Map<PassId, HTMLInputElement>();
let status: HTMLElement | null = null;

function build(into: HTMLElement) {
  box = into;
  for (const { id, note } of ROWS) {
    const row = switchRow({ id: 'pass-' + id, title: PASS_PRICES[id].name, note, icon: CARD });
    row.dataset.country = PASS_PRICES[id].country;
    const input = row.querySelector('input')!;
    input.addEventListener('change', () => {
      const saved = holdPass(id, input.checked);
      if (status) { status.hidden = saved; status.textContent = saved ? '' : 'Could not save your pass.'; }
      renderPasses();
    });
    inputs.set(id, input);
    into.append(row);
  }
  status = document.createElement('p');
  status.className = 'set-foot';
  status.setAttribute('role', 'status');
  status.hidden = true;
  into.after(status);
  onPassesChange(renderPasses); // (another tab)
  onCoveredCountries(renderPasses);
}

/** Draws the rows (Settings calls it as it draws itself): those of the countries covered now, each as kept. */
export function renderPasses() {
  if (!box) {
    const into = document.getElementById('passRows');
    if (!into) return;
    build(into);
  }
  const covered = coveredCountries(), held = heldPasses();
  let any = false;
  for (const row of box!.querySelectorAll<HTMLElement>('.set-row')) {
    const shown = covered.has(row.dataset.country || '');
    row.hidden = !shown;
    any ||= shown;
  }
  box!.hidden = !any;
  for (const [id, input] of inputs) input.checked = held.includes(id);
}
