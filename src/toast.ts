import { announce } from './announce.ts';

export interface ToastAction { label: string; run: () => void }
export const toast = document.getElementById('toast')!;
let toastTimer: number | undefined, toastId = 0;

new MutationObserver(() => {
  if (!toast.classList.contains('show')) setTimeout(() => { if (!toast.classList.contains('show')) toast.textContent = ''; }, 400);
}).observe(toast, { attributes: true, attributeFilter: ['class'] });

const hide = () => toast.classList.remove('show');
const armHide = (ms: number) => {
  clearTimeout(toastTimer);
  toastTimer = setTimeout(hide, ms);
};

export function showToast(text: string, ms = 4000, action?: ToastAction | null): number {
  toast.textContent = text;
  toast.classList.toggle('has-act', !!action);
  if (action) {
    const b = Object.assign(document.createElement('button'), { type: 'button', className: 'toast-act', textContent: action.label });
    b.addEventListener('click', () => {
      if (!toast.classList.contains('show')) return;
      clearTimeout(toastTimer);
      hide();
      action.run();
    });
    b.addEventListener('focus', () => clearTimeout(toastTimer));
    b.addEventListener('blur', () => armHide(3000));
    toast.append(b);
  }
  toast.classList.add('show');
  armHide(ms);
  announce(action ? `${text} ${action.label}: a button in the message at the bottom.` : text);
  return ++toastId;
}
export const hideToast = (id: number) => { if (id === toastId) hide(); };

type SettingsBridge = { openSettings?(): Promise<unknown> };
export function appSettingsAction(onOpen?: () => void): ToastAction | null {
  const b = (window as unknown as { Capacitor?: { Plugins?: { AppBridge?: SettingsBridge } } }).Capacitor?.Plugins?.AppBridge;
  return b?.openSettings ? {
    label: 'Settings',
    run: () => {
      onOpen?.();
      void b.openSettings!().catch(() => {});
    },
  } : null;
}
