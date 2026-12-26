// The symbols only the page Now needs, drawn as those of icons.ts.
const line = (d: string) => `<path d="${d}"/>`, PIN = 'M9 4H15M10 4V9.6L7.2 12.6Q6.6 13.4 7.6 13.4H16.4Q17.4 13.4 16.8 12.6L14 9.6V4M12 13.4V20';
const ICONS = {
  pinned: line(PIN), unpin: line(PIN) + line('M4.5 4.5 19.5 19.5'),
  bin: line('M4.5 6.5H19.5M9 6.5V5Q9 4 10 4H14Q15 4 15 5V6.5M6.3 6.5 7.1 18.6Q7.2 20 8.6 20H15.4Q16.8 20 16.9 18.6L17.7 6.5M10.2 10V16.3M13.8 10V16.3'),
  route: line('M7 7.5A2 2 0 1 0 7 3.5 2 2 0 1 0 7 7.5ZM17 20.5A2 2 0 1 0 17 16.5 2 2 0 1 0 17 20.5ZM7 7.5V14.2A3.2 3.2 0 0 0 12 16.6 3.2 3.2 0 0 0 12 16.6V7.8A2.5 2.5 0 0 1 17 7.8V16.5'),
  pencil: line('M5 19 5.8 15.2 15.9 5.1Q17 4 18.1 5.1L18.9 5.9Q20 7 18.9 8.1L8.8 18.2ZM14.2 6.8 17.2 9.8'),
  warning: line('M12 4.6Q12.9 4.6 13.4 5.5L20.2 17.5Q21 19.2 19.2 19.4H4.8Q3 19.2 3.8 17.5L10.6 5.5Q11.1 4.6 12 4.6ZM12 9.8V13.6M12 16.4V16.5'),
} as const;
export type NowIcon = keyof typeof ICONS;
const tpl = document.createElement('template');
export function nowIcon(name: NowIcon, size = 22, cls = ''): SVGSVGElement {
  tpl.innerHTML = `<svg class="look-icon ${cls}" width="${size}" height="${size}" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${ICONS[name]}</svg>`;
  return tpl.content.firstChild as SVGSVGElement;
}
