import { announce } from './announce.ts';
import { reloadNote } from './lazy.ts';
export interface ToastAction {
  label: string;
  run: () => void;
}
export type ToastText = string | readonly (string | { asIs: string })[];
export const toast = document.getElementById('toast')!;
const cls = toast.classList,
  holds = () => cls.contains('has-act') && cls.contains('show');
let toastTimer: ReturnType<typeof setTimeout> | undefined,
  toastId = 0,
  gone: (() => void) | null = null,
  over = false;
new MutationObserver(
  () =>
    !cls.contains('show') &&
    setTimeout(() => {
      if (!cls.contains('show')) toast.textContent = '';
    }, 400),
).observe(toast, { attributes: true, attributeFilter: ['class'] });
const fireGone = () => ((g) => ((gone = null), g?.()))(gone);
const hide = () => (cls.remove('show'), fireGone());
const armHide = (ms: number) => (clearTimeout(toastTimer), (toastTimer = setTimeout(hide, ms)));
for (const [ev, on] of [
  ['pointerenter', true],
  ['pointerleave', false],
] as const)
  toast.addEventListener?.(ev, () => {
    over = on;
    if (holds()) on ? clearTimeout(toastTimer) : !toast.contains(document.activeElement) && armHide(3000);
  });
export function showToast(
  text: ToastText,
  ms = 4000,
  action?: ToastAction | readonly ToastAction[] | null,
  onGone?: () => void,
): number {
  fireGone();
  const acts: readonly ToastAction[] = !action ? [] : 'label' in action ? [action] : action,
    parts = typeof text === 'string' ? [text] : text;
  toast.replaceChildren(
    ...parts.flatMap((p, k) => [
      ...(k ? [' '] : []),
      typeof p === 'string'
        ? p
        : Object.assign(document.createElement('span'), { textContent: p.asIs, translate: false }),
    ]),
  );
  cls.toggle('has-act', acts.length > 0);
  for (const act of acts) {
    const b = Object.assign(document.createElement('button'), {
      type: 'button',
      className: 'toast-act',
      textContent: act.label,
    });
    b.addEventListener('click', () => cls.contains('show') && ((gone = null), hideToast(toastId), act.run()));
    b.addEventListener('focus', () => clearTimeout(toastTimer));
    b.addEventListener('blur', () => (over ? clearTimeout(toastTimer) : armHide(3000)));
    toast.append(b);
  }
  cls.add('show');
  gone = onGone ?? null;
  armHide(ms);
  announce(
    !acts.length
      ? parts
      : [
          ...parts,
          ...acts.map((a) => a.label),
          acts.length > 1 ? 'Buttons in the message.' : 'A button in the message.',
        ],
  );
  return ++toastId;
}
// (an installed app has no reload button of its own)
export const reloadAction = (): ToastAction => ({ label: 'Reload', run: () => location.reload() });
export function showLoadFailed(e: unknown, action: string, retry: string): void {
  const reload = reloadNote(e, action);
  if (reload) showToast(reload, 8000, reloadAction());
  else showToast(retry);
}
export const hideToast = (id: number) => {
  if (id === toastId) clearTimeout(toastTimer), hide();
};
export const appSettingsAction = (onOpen?: () => void): ToastAction | null =>
  ((b) =>
    b?.openSettings ? { label: 'Settings', run: () => (onOpen?.(), void b.openSettings!().catch(() => {})) } : null)(
    (window as unknown as { Capacitor?: { Plugins?: { AppBridge?: { openSettings?(): Promise<unknown> } } } }).Capacitor
      ?.Plugins?.AppBridge,
  );
