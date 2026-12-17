let timer: ReturnType<typeof setTimeout> | undefined;
let last = '', lastAt = 0, seq = 0;

export function announce(parts: string | readonly string[], quietMs = 0) {
  if (typeof document === 'undefined' || typeof document.getElementById !== 'function') return;
  const el = document.getElementById('srSay');
  const list = (typeof parts === 'string' ? [parts] : parts).filter(Boolean), text = list.join(' ');
  if (!el || !text) return;
  const now = Date.now();
  if (text === last && now - lastAt < quietMs) return;
  last = text;
  lastAt = now;
  const id = ++seq;
  el.textContent = '';
  clearTimeout(timer);
  let said = false;
  const put = (t: string) => {
    if (said || id !== seq) return;
    said = true;
    el.textContent = t;
    setTimeout(() => { if (id === seq) el.textContent = ''; }, 7000);
  };
  timer = setTimeout(() => {
    const say = typeof window !== 'undefined' ? window.APP_LANG?.say : undefined;
    if (!say) { put(text); return; }
    const got: string[] = [];
    let left = list.length;
    list.forEach((p, i) => say(p, (t) => {
      if (got[i] !== undefined) return;
      got[i] = t;
      if (!--left) put(got.join(' '));
    }));
    setTimeout(() => put(list.map((p, i) => got[i] ?? p).join(' ')), 2000);
  }, 120);
}

export function focusOn(el: HTMLElement | null | undefined, within?: Element | null | (Element | null)[]) {
  if (!el || typeof document === 'undefined' || !el.isConnected) return;
  const a = document.activeElement, parts = Array.isArray(within) ? within : [within];
  if (a && a !== document.body && !parts.some((w) => w?.contains(a))) return;
  if (el.tabIndex < 0 && !el.hasAttribute('tabindex')) {
    el.tabIndex = -1;
    el.classList.add('sr-focus');
  }
  el.focus({ preventScroll: true });
}
