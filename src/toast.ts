// ---------- Toast: a message at the bottom of the screen, for a few seconds ----------
import { announce } from './announce.ts';
export const toast = document.getElementById('toast')!;
let toastTimer: number | undefined;
// Gone from view, gone for a screen reader too: its words go once it has faded out (not while another is shown)
const emptyWhenHidden = new MutationObserver(() => {
  if (toast.classList.contains('show')) return;
  setTimeout(() => { if (!toast.classList.contains('show')) toast.textContent = ''; }, 400);
});
emptyWhenHidden.observe(toast, { attributes: true, attributeFilter: ['class'] });
export function showToast(text: string, ms = 4000) {
  toast.textContent = text;
  toast.classList.add('show');
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => toast.classList.remove('show'), ms);
  announce(text); // (the toast itself is no live region: the page's translation would have it read twice)
}
