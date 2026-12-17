import { announce } from './announce.ts';

export const toast = document.getElementById('toast')!;
let toastTimer: number | undefined;
let toastId = 0;

new MutationObserver(() => {
  if (toast.classList.contains('show')) return;
  setTimeout(() => { if (!toast.classList.contains('show')) toast.textContent = ''; }, 400);
}).observe(toast, { attributes: true, attributeFilter: ['class'] });

export interface ToastAction { label: string; run: () => void }
const hide = () => toast.classList.remove('show');

export function showToast(text: string, ms = 4000, action?: ToastAction | null): number {
  toast.textContent = text;
  toast.classList.toggle('has-act', !!action);
  if (action) {
    const b = document.createElement('button');
    b.type = 'button';
    b.className = 'toast-act';
    b.textContent = action.label;
    b.addEventListener('click', () => {
      if (!toast.classList.contains('show')) return;
      clearTimeout(toastTimer);
      toast.classList.remove('show');
      action.run();
    });
    b.addEventListener('focus', () => clearTimeout(toastTimer));
    b.addEventListener('blur', () => { clearTimeout(toastTimer); toastTimer = setTimeout(hide, 3000); });
    toast.append(b);
  }
  toast.classList.add('show');
  clearTimeout(toastTimer);
  toastTimer = setTimeout(hide, ms);
  announce(action ? `${text} ${action.label}: a button in the message at the bottom.` : text);
  return ++toastId;
}

export function hideToast(id: number) {
  if (id === toastId) toast.classList.remove('show');
}

type SettingsBridge = { openSettings?(): Promise<unknown> };
const bridge = () => (window as unknown as { Capacitor?: { Plugins?: { AppBridge?: SettingsBridge } } }).Capacitor?.Plugins?.AppBridge;

export function appSettingsAction(onOpen?: () => void): ToastAction | null {
  const b = bridge();
  return b?.openSettings ? { label: 'Settings', run: () => { onOpen?.(); void b.openSettings!().catch(() => {}); } } : null;
}
