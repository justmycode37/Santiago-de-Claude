// The symbols only the page Now needs, drawn as those of icons.ts.
const line = (d: string) => `<path d="${d}"/>`,
  PIN = 'M9 4H15M10 4V9.6L7.2 12.6Q6.6 13.4 7.6 13.4H16.4Q17.4 13.4 16.8 12.6L14 9.6V4M12 13.4V20';
const ICONS = {
  pinned: line(PIN),
  unpin: line(PIN) + line('M4.5 4.5 19.5 19.5'),
  bin: line(
    'M4.5 6.5H19.5M9 6.5V5Q9 4 10 4H14Q15 4 15 5V6.5M6.3 6.5 7.1 18.6Q7.2 20 8.6 20H15.4Q16.8 20 16.9 18.6L17.7 6.5M10.2 10V16.3M13.8 10V16.3',
  ),
  /* (these four at the size and weight they have in the app, for 30 × 30) */
  route: line(
    'M9.3 4.6A2.6 2.6 0 1 0 9.3 9.8 2.6 2.6 0 1 0 9.3 4.6ZM20.7 20.2A2.6 2.6 0 1 0 20.7 25.4 2.6 2.6 0 1 0 20.7 20.2ZM9.3 9.8C9.3 16.8 20.7 13.2 20.7 20.2',
  ),
  work:
    line(
      'M6.6 9.35H23.4Q26.25 9.35 26.25 12.2V21.3Q26.25 24.15 23.4 24.15H6.6Q3.75 24.15 3.75 21.3V12.2Q3.75 9.35 6.6 9.35ZM10.45 9.35V8Q10.45 5.85 12.6 5.85H17.4Q19.55 5.85 19.55 8V9.35M3.75 13.2Q9.4 15.5 15 15.5T26.25 13.2',
    ) +
    '<path d="M12.3 15.5H17.7V16.9Q17.7 17.9 16.7 17.9H13.3Q12.3 17.9 12.3 16.9Z" fill="currentColor" stroke="none"/>',
  house: line(
    'M4.85 15.9Q4.85 14.1 6.2 12.9L13.4 6.45Q15 5.05 16.6 6.45L23.8 12.9Q25.15 14.1 25.15 15.9V21.95Q25.15 24.35 22.75 24.35H7.25Q4.85 24.35 4.85 21.95ZM12.25 24.35V19.6A2.75 2.75 0 0 1 17.75 19.6V24.35',
  ),
  saved: line(
    'M9.6 4.9H20.4Q22.6 4.9 22.6 7.1V24.1Q22.6 25.7 21.3 24.8L15 20.4 8.7 24.8Q7.4 25.7 7.4 24.1V7.1Q7.4 4.9 9.6 4.9Z',
  ),
  pencil: line('M5 19 5.8 15.2 15.9 5.1Q17 4 18.1 5.1L18.9 5.9Q20 7 18.9 8.1L8.8 18.2ZM14.2 6.8 17.2 9.8'),
  warning: line(
    'M12 4.6Q12.9 4.6 13.4 5.5L20.2 17.5Q21 19.2 19.2 19.4H4.8Q3 19.2 3.8 17.5L10.6 5.5Q11.1 4.6 12 4.6ZM12 9.8V13.6M12 16.4V16.5',
  ),
} as const;
export type NowIcon = keyof typeof ICONS;
const tpl = document.createElement('template');
export function nowIcon(name: NowIcon, size = 22, cls = ''): SVGSVGElement {
  const own = name === 'route' || name === 'work' || name === 'house' || name === 'saved';
  tpl.innerHTML = `<svg class="look-icon ${cls}" width="${size}" height="${size}" viewBox="${own ? '0 0 30 30' : '0 0 24 24'}" fill="none" stroke="currentColor" stroke-width="${own ? 1.5 : 1.6}" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${ICONS[name]}</svg>`;
  return tpl.content.firstChild as SVGSVGElement;
}
