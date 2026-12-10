// ---------- Toast: a message at the bottom of the screen, for a few seconds ----------
export const toast = document.getElementById('toast')!;
let toastTimer: number | undefined;
let toastId = 0;
/** Shows `text` for `ms`; returns its id, for hideToast(). */
export function showToast(text: string, ms = 4000): number {
  toast.textContent = text;
  toast.classList.add('show');
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => toast.classList.remove('show'), ms);
  return ++toastId;
}
/** Hides the message showToast() gave this id, unless another has been shown since (its text may be translated: an
 *  id, not the text, tells it apart). */
export function hideToast(id: number) {
  if (id === toastId) toast.classList.remove('show');
}
