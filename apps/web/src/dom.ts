// Minimal, type-safe DOM creation and inline SVG icon helpers.

import { lineDisplayName, modeLabelKey, resolveLineColor } from './format.ts';
import { Mode, type Line } from './gen/kante/v1/engine_pb.js';
import { t } from './i18n.ts';

export type Child = Node | string | number | false | null | undefined;

export interface ElementProps {
  className?: string;
  id?: string;
  type?: string;
  value?: string;
  placeholder?: string;
  title?: string;
  name?: string;
  role?: string;
  tabIndex?: number;
  disabled?: boolean;
  checked?: boolean;
  selected?: boolean;
  hidden?: boolean;
  ariaLabel?: string;
  ariaExpanded?: string;
  ariaPressed?: string;
  ariaSelected?: string;
  ariaModal?: string;
  ariaLive?: string;
  ariaAutocomplete?: string;
  dataset?: Record<string, string | undefined>;
  style?: Record<string, string>;
  onClick?: (event: MouseEvent) => void;
  onInput?: (event: Event) => void;
  onChange?: (event: Event) => void;
  onKeyDown?: (event: KeyboardEvent) => void;
  onFocus?: (event: FocusEvent) => void;
}

export function el<K extends keyof HTMLElementTagNameMap>(
  tag: K,
  props?: ElementProps | null,
  ...children: Child[]
): HTMLElementTagNameMap[K] {
  const node = document.createElement(tag);
  if (props) applyProps(node, props);
  appendChildren(node, children);
  return node;
}

const ATTRS: Record<string, string> = {
  role: 'role',
  type: 'type',
  name: 'name',
  placeholder: 'placeholder',
  ariaLabel: 'aria-label',
  ariaExpanded: 'aria-expanded',
  ariaPressed: 'aria-pressed',
  ariaSelected: 'aria-selected',
  ariaModal: 'aria-modal',
  ariaLive: 'aria-live',
  ariaAutocomplete: 'aria-autocomplete',
};

const EVENTS: Record<string, string> = {
  onClick: 'click',
  onInput: 'input',
  onChange: 'change',
  onKeyDown: 'keydown',
  onFocus: 'focus',
};

function applyProps(node: HTMLElement, props: ElementProps): void {
  const anyNode = node as unknown as Record<string, unknown>;
  for (const [k, val] of Object.entries(props)) {
    if (val === undefined) continue;
    if (k in ATTRS && typeof val === 'string') node.setAttribute(ATTRS[k], val);
    else if (k in EVENTS && typeof val === 'function') node.addEventListener(EVENTS[k], val as EventListener);
    else if (k === 'dataset' && val) Object.assign(node.dataset, val);
    else if (k === 'style' && val) {
      for (const [sk, sv] of Object.entries(val as Record<string, string>)) node.style.setProperty(sk, sv);
    } else anyNode[k] = val;
  }
}

export function appendChildren(parent: Node, children: readonly Child[]): void {
  for (const child of children) {
    if (child === null || child === undefined || child === false) continue;
    if (typeof child === 'string' || typeof child === 'number') {
      parent.appendChild(document.createTextNode(String(child)));
    } else {
      parent.appendChild(child);
    }
  }
}

export function clear(node: Element): void {
  while (node.firstChild) node.removeChild(node.firstChild);
}

export type IconName =
  | 'swap'
  | 'locate'
  | 'plus'
  | 'close'
  | 'settings'
  | 'share'
  | 'bookmark'
  | 'bookmark-filled'
  | 'refresh'
  | 'clock'
  | 'walk'
  | 'train'
  | 'wheelchair'
  | 'alert';

const ICON_PATHS: Record<IconName, string> = {
  swap: 'M7 4v14m0 0-3-3m3 3 3-3M17 20V6m0 0-3 3m3-3 3 3',
  locate: 'M12 2v3m0 14v3M2 12h3m14 0h3M12 8a4 4 0 1 0 0 8 4 4 0 0 0 0-8Z',
  plus: 'M12 5v14M5 12h14',
  close: 'M6 6l12 12M18 6 6 18',
  settings:
    'M12 15a3 3 0 1 0 0-6 3 3 0 0 0 0 6Zm7.4-2.1 1.3-1-1.3-2.2-1.6.3a6 6 0 0 0-1.4-.8L16 7.6h-2.6l-.4 1.6a6 6 0 0 0-1.4.8L10 9.7l-1.3 2.2 1.3 1a6 6 0 0 0 0 1.6l-1.3 1 1.3 2.2 1.6-.3c.4.3.9.6 1.4.8l.4 1.6H16l.4-1.6c.5-.2 1-.5 1.4-.8l1.6.3 1.3-2.2-1.3-1c.1-.5.1-1.1 0-1.6Z',
  share:
    'M15 8a3 3 0 1 0-2.8-4H12a3 3 0 0 0 .2 1L8.9 7a3 3 0 1 0 0 10l3.3 2a3 3 0 1 0 1-1.7l-3.3-2a3 3 0 0 0 0-2.6l3.3-2A3 3 0 0 0 15 8Z',
  bookmark: 'M6 4h12v17l-6-4-6 4V4Z',
  'bookmark-filled': 'M6 4h12v17l-6-4-6 4V4Z',
  refresh: 'M20 11a8 8 0 1 0 2 5.3M20 4v7h-7',
  clock: 'M12 6v6l4 2M12 22a10 10 0 1 0 0-20 10 10 0 0 0 0 20Z',
  walk: 'M13 4a1.5 1.5 0 1 1-3 0 1.5 1.5 0 0 1 3 0ZM9 21l2-6 3 2v4M15 11l-3-3-3 3-2 1',
  train: 'M7 4h10a2 2 0 0 1 2 2v10a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2V6a2 2 0 0 1 2-2Zm0 8h10M8 18l-2 3m10-3 2 3',
  wheelchair: 'M11 4a1.5 1.5 0 1 1-3 0 1.5 1.5 0 0 1 3 0ZM9 8v5h5l2 5m-5-2a4 4 0 1 1-4-4',
  alert: 'M12 9v4m0 4h.01M10.3 3.9 2.6 17.5A2 2 0 0 0 4.3 20.5h15.4a2 2 0 0 0 1.7-3L13.7 3.9a2 2 0 0 0-3.4 0Z',
};

export function lineBadge(line: Line | undefined, headsign?: string, cancelled = false): HTMLElement {
  const color = resolveLineColor(line, headsign);
  const label = lineDisplayName(line) || t(modeLabelKey(line?.mode ?? Mode.UNSPECIFIED));
  return el(
    'span',
    {
      className: `line-badge${cancelled ? ' is-cancelled' : ''}`,
      style: {
        background: color.bg,
        color: color.fg,
        ...(color.border ? { border: `1px solid ${color.border}` } : {}),
      },
    },
    label,
  );
}

export function icon(name: IconName, size = 18): HTMLElement {
  const span = document.createElement('span');
  span.className = 'icon';
  span.setAttribute('aria-hidden', 'true');
  const filled = name === 'bookmark-filled';
  span.innerHTML = `<svg width="${size}" height="${size}" viewBox="0 0 24 24" fill="${filled ? 'currentColor' : 'none'}" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="${ICON_PATHS[name]}"/></svg>`;
  return span;
}
