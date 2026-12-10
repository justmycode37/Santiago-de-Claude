// ---- A place shared with the app from another one (src/shared-place.ts: Android's share sheet, a geo: link): the
//      trip there from where you are. A point becomes the destination's pin at once; a name or an address is put in
//      the search box and searched, for you to pick the right result. ----
import { sharedPlace, type Shared } from '../shared-place.ts';
import { showToast } from '../toast.ts';
import { dropPin } from './pins.ts';
import { inputs } from './search.ts';
import { setField } from './trip-ends.ts';
import { uncoverSearch } from './sheet.ts';

export function openShared(shared: Shared) {
  const place = sharedPlace(shared);
  if (!place) { showToast('No place found in what was shared.'); return; }
  if (place.at) { dropPin('to', place.at, place.name); return; }
  const input = inputs.to;
  setField('to', place.q!);
  uncoverSearch();
  input.focus();
  try { input.setSelectionRange(input.value.length, input.value.length); } catch { /* (a type without a caret) */ }
  input.dispatchEvent(new Event('input', { bubbles: true })); // searched as if typed (trip-ends.ts)
}
