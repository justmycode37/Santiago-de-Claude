// Settings reflects the saved switch on the document so lazy-loaded views share it too.
export const developerMode = () => typeof document !== 'undefined' && document.documentElement.classList.contains('dev-mode');

export function serviceUnavailable(service: string, reason: 'off' | 'down'): string {
  if (!developerMode()) return service + ' unavailable right now.';
  return service + (reason === 'off' ? ' unavailable: the Kante engine is switched off.' : ' unavailable: the Kante engine is not responding.');
}
