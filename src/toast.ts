// ---------- Toast: a message at the bottom of the screen, for a few seconds ----------
import { announce } from './announce.ts';
import { reloadNote } from './lazy.ts';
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
/** A toast's "Reload" for the messages that say the page must be reloaded (an installed app has no reload button). */
export const reloadAction = (): ToastAction => ({ label: 'Reload', run: () => location.reload() });
const hide = () => toast.classList.remove('show');
let toastId = 0;
/** Shows `text` for `ms`; returns its id, for hideToast(). */
export function showToast(text: string, ms = 4000, action?: ToastAction | null): number {
  toast.textContent = text;
  toast.classList.toggle('has-act', !!action);
  if (action) {
    const b = document.createElement('button');
    b.type = 'button';
    b.className = 'toast-act';
    b.textContent = action.label;
    b.addEventListener('click', () => {
      if (!toast.classList.contains('show')) return; // (pressed again as it fades out)
      clearTimeout(toastTimer);
      toast.classList.remove('show');
      action.run();
    });
    // (it stays while the button has the focus: a screen reader that has just found it is not left with nothing)
    b.addEventListener('focus', () => clearTimeout(toastTimer));
    b.addEventListener('blur', () => { clearTimeout(toastTimer); toastTimer = setTimeout(hide, 3000); });
    toast.append(b);
  }
  toast.classList.add('show');
  clearTimeout(toastTimer);
  toastTimer = setTimeout(hide, ms);
  // (the toast itself is no live region: the page's translation would have it read twice; its button is said too)
  announce(action ? `${text} ${action.label}: a button in the message at the bottom.` : text);
  return ++toastId;
}
/** Hides the message showToast() gave this id, unless another has been shown since (its text may be translated: an
 *  id, not the text, tells it apart). */
export function hideToast(id: number) {
  if (id === toastId) toast.classList.remove('show');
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

/** Says a part of the app could not be loaded: with Reload when only a reload helps (reloadNote()), else `retry`. */
export function showLoadFailed(e: unknown, action: string, retry: string) {
  const reload = reloadNote(e, action);
  showToast(reload || retry, reload ? 8000 : 4000, reload ? reloadAction() : null);
}
