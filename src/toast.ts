// ---------- Toast: a message at the bottom of the screen (under the top card in places), for a few seconds ----------
import { announce } from './announce.ts';
export const toast = document.getElementById('toast')!;
let toastTimer: number | undefined;
// Gone from view, gone for a screen reader too: its words go once it has faded out (not while another is shown)
const emptyWhenHidden = new MutationObserver(() => {
  if (toast.classList.contains('show')) return;
  setTimeout(() => { if (!toast.classList.contains('show')) toast.textContent = ''; }, 400);
});
emptyWhenHidden.observe(toast, { attributes: true, attributeFilter: ['class'] });
/** A button in the toast (as Android's snackbars have): "Settings" after something is off for the app. */
export interface ToastAction { label: string; run: () => void }
/** What the toast on show does once it goes unanswered (showToast() `onGone`). */
let gone: (() => void) | null = null;
const fireGone = () => { const g = gone; gone = null; g?.(); };
const hide = () => { toast.classList.remove('show'); fireGone(); };
let toastId = 0;
// (one with buttons stays while the pointer is over it, as while one of them has the focus)
const holds = () => toast.classList.contains('has-act') && toast.classList.contains('show');
let over = false;
toast.addEventListener?.('pointerenter', () => { over = true; if (holds()) clearTimeout(toastTimer); });
toast.addEventListener?.('pointerleave', () => {
  over = false;
  if (holds() && !toast.contains(document.activeElement)) { clearTimeout(toastTimer); toastTimer = setTimeout(hide, 3000); }
});
/** What a toast says: words, and `{ asIs }` parts (a place's name, what was typed or read) shown and said as they
 *  are, never sent to the page's translation (src/translate.ts): a part of its own, with a space between parts. */
export type ToastText = string | readonly (string | { asIs: string })[];
/** Shows `text` for `ms`; returns its id, for hideToast(). `action`: a button, or more (Yes, No). `onGone`: run once
 *  it goes with none of them pressed: faded out (not while the pointer is over it, or one has the focus), hidden
 *  (hideToast()), or another message in its place. */
export function showToast(text: ToastText, ms = 4000, action?: ToastAction | readonly ToastAction[] | null, onGone?: () => void): number {
  fireGone(); // (the one on show before goes)
  const acts: readonly ToastAction[] = !action ? [] : 'label' in action ? [action] : action;
  const parts = typeof text === 'string' ? [text] : text;
  toast.replaceChildren(...parts.flatMap((p, k) => {
    if (typeof p === 'string') return k ? [' ', p] : [p];
    const e = document.createElement('span');
    e.textContent = p.asIs;
    e.translate = false;
    return k ? [' ', e] : [e];
  }));
  toast.classList.toggle('has-act', acts.length > 0);
  for (const action of acts) {
    const b = document.createElement('button');
    b.type = 'button';
    b.className = 'toast-act';
    b.textContent = action.label;
    b.addEventListener('click', () => {
      if (!toast.classList.contains('show')) return; // (pressed again as it fades out)
      clearTimeout(toastTimer);
      gone = null;
      toast.classList.remove('show');
      action.run();
    });
    // (it stays while the button has the focus: a screen reader that has just found it is not left with nothing)
    b.addEventListener('focus', () => clearTimeout(toastTimer));
    b.addEventListener('blur', () => { clearTimeout(toastTimer); if (!over) toastTimer = setTimeout(hide, 3000); });
    toast.append(b);
  }
  toast.classList.add('show');
  gone = onGone ?? null;
  clearTimeout(toastTimer);
  toastTimer = setTimeout(hide, ms);
  // (the toast itself is no live region: the page's translation would have it read twice; its buttons are said too,
  // each as it is on screen, then where they are: words of the app's own, translated)
  announce(!acts.length ? parts : [...parts, ...acts.map((a) => a.label),
    acts.length > 1 ? 'Buttons in the message.' : 'A button in the message.']);
  return ++toastId;
}
/** Hides the message showToast() gave this id, unless another has been shown since (its text may be translated: an
 *  id, not the text, tells it apart). */
export function hideToast(id: number) {
  if (id === toastId) { clearTimeout(toastTimer); hide(); }
}

// ---- Android's page for this app (its permissions): the Android app's AppBridge plugin; null in a browser, or in an
//      app from before it had the call ----
type SettingsBridge = { openSettings?(): Promise<unknown> };
const bridge = () => (window as unknown as { Capacitor?: { Plugins?: { AppBridge?: SettingsBridge } } }).Capacitor?.Plugins?.AppBridge;
/** A toast's "Settings" that opens it, where the app can. */
export function appSettingsAction(onOpen?: () => void): ToastAction | null {
  const b = bridge();
  return b?.openSettings ? { label: 'Settings', run: () => { onOpen?.(); void b.openSettings!().catch(() => {}); } } : null;
}
