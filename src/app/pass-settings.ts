// Settings › Personal preferences: DE/AT travel pass toggles (src/passes.ts), hidden unless the engine covers that country.
import { switchRow } from '../extensions/settings-ui.ts';
import { PASS_PRICES, heldPasses, holdPass, onPassesChange, type PassId } from '../passes.ts';
import { coveredCountries, onCoveredCountries } from '../regions.ts';

const ROWS: [PassId, string][] = [
  ['deutschlandticket', 'Regional and local transport in Germany. Journeys on it show as covered.'],
  ['bahncard25', '25 % off bahn.de’s fares.'], ['bahncard50', '50 % off bahn.de’s Flexpreis, 25 % off its Sparpreis.'],
  ['bahncard100', 'Trains in Germany. Journeys on them show as covered.'],
  ['klimaticket', 'Public transport in Austria. Journeys on it show as covered.'],
  ['vorteilscard', 'Up to half off ÖBB’s Standard-Ticket.'],
];
const CARD = { path: 'M3 6h18v12H3zM3 10h18M7 15h5', color: 'var(--navy)' }, inputs = new Map<PassId, HTMLInputElement>();
let box: HTMLElement | null = null, status: HTMLElement | null = null;

function build(into: HTMLElement) {
  box = into;
  for (const [id, note] of ROWS) {
    const row = switchRow({ id: 'pass-' + id, title: PASS_PRICES[id].name, note, icon: CARD }), input = row.querySelector('input')!;
    row.dataset.country = PASS_PRICES[id].country;
    input.addEventListener('change', () => {
      const saved = holdPass(id, input.checked);
      if (status) { status.hidden = saved; status.textContent = saved ? '' : 'Could not save your pass.'; }
      renderPasses();
    });
    inputs.set(id, input); into.append(row);
  }
  status = document.createElement('p'); status.className = 'set-foot'; status.setAttribute('role', 'status'); status.hidden = true;
  into.after(status); onPassesChange(renderPasses); onCoveredCountries(renderPasses);
}
export function renderPasses() {
  if (!box) { const into = document.getElementById('passRows'); if (!into) return; build(into); }
  const covered = coveredCountries(), held = heldPasses();
  let any = false;
  for (const row of box!.querySelectorAll<HTMLElement>('.set-row')) { const shown = covered.has(row.dataset.country || ''); row.hidden = !shown; any ||= shown; }
  box!.hidden = !any;
  for (const [id, input] of inputs) input.checked = held.includes(id);
}
