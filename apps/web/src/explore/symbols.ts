// What stands on a card without a photo: a large quiet symbol of its kind, drawn for this page like the frame's (src/shell/icons.ts: 24 × 24, lines in the text's colour), on a colour of the kind.
const WATER = 'M3 19Q5.2 17.4 7.5 19T12 19 16.5 19 21 19',
  MOUNTAIN = 'M2.5 19 9 7.5 12.6 13.6 14.8 10.4 21.5 19ZM7.2 10.7 9 12.2 10.8 10.6';
const KIND: Record<string, [tone: string, lines: string]> = {
  museum: ['#a87842', 'M3.5 9 12 4 20.5 9ZM5.5 9V17.5M9.8 9V17.5M14.2 9V17.5M18.5 9V17.5M4 17.5H20M3 20.3H21'],
  castle: [
    '#9c5a48',
    'M4 20.5V6H6V8H8V6H10V11H14V6H16V8H18V6H20V20.5ZM10 20.5V17A2 2 0 0 1 14 17V20.5M6.9 12V13.6M17.1 12V13.6',
  ],
  zoo: [
    '#6f8441',
    'M12 12.6C9.6 12.6 7 15.6 7 17.9 7 19.6 8.4 20.3 9.8 20 11.4 19.6 12.6 19.6 14.2 20 15.6 20.3 17 19.6 17 17.9 17 15.6 14.4 12.6 12 12.6ZM9.3 4.6A1.7 2.4 0 1 0 9.3 9.4 1.7 2.4 0 1 0 9.3 4.6ZM14.7 4.6A1.7 2.4 0 1 0 14.7 9.4 1.7 2.4 0 1 0 14.7 4.6ZM5 9.4A1.6 2.1 0 1 0 5 13.6 1.6 2.1 0 1 0 5 9.4ZM19 9.4A1.6 2.1 0 1 0 19 13.6 1.6 2.1 0 1 0 19 9.4Z',
  ],
  aquarium: [
    '#3b8292',
    'M3.5 12Q8 6.2 14 8.4 16 9.2 17.4 10.8L21 7.8V16.2L17.4 13.2Q16 14.8 14 15.6 8 17.8 3.5 12ZM8.2 11V11.1M11.6 9.6Q13 12 11.6 14.4',
  ],
  theme_park: [
    '#a85a70',
    'M12 3.2A6.8 6.8 0 1 0 12 16.8 6.8 6.8 0 1 0 12 3.2ZM12 3.2V16.8M5.2 10H18.8M7.2 5.2 16.8 14.8M16.8 5.2 7.2 14.8M12 10 7.5 21M12 10 16.5 21M5.5 21H18.5',
  ],
  viewpoint: ['#4a7f9e', MOUNTAIN],
  mountain: ['#4a7f9e', MOUNTAIN],
  tower: ['#8d6c58', 'M9 20.5 10 9H14L15 20.5M8 9V5.5H16V9ZM10 5.5 12 2.8 14 5.5M6.5 20.5H17.5M10 13.5H14'],
  town: [
    '#b86f45',
    'M3 20.5V12L6.5 8.5 10 12V20.5M10 20.5V7.5L13 3.5 16 7.5V20.5M16 11.5H18L21 14.5V20.5M2.5 20.5H21.5M6.5 14V15.5M13 9.5V11M13 14V15.5M18.5 16.5V17.6',
  ],
  park: [
    '#5a8a50',
    'M12 21V11.5M12 16 15.2 13M8 16.5A4.6 4.6 0 0 1 6 8.2 6 6 0 0 1 18 8.2 4.6 4.6 0 0 1 16 16.5ZM7 21H17',
  ],
  bridge: [
    '#7a7396',
    `M2.5 9H21.5M4.5 9V15.5M19.5 9V15.5M4.5 15.5A7.5 5.6 0 0 1 19.5 15.5M8.5 9V11.2M12 9V9.9M15.5 9V11.2${WATER}`,
  ],
  fountain: [
    '#3b8292',
    'M12 20.5V6M12 6Q12 3.5 9.6 3.8 7 4.2 7 7.5M12 6Q12 3.5 14.4 3.8 17 4.2 17 7.5M7.5 11.5H16.5Q16 14.5 12 14.5T7.5 11.5M4 17H20Q19.4 20.5 16 20.5H8Q4.6 20.5 4 17Z',
  ],
  other: ['#95628a', 'M12 3.6 14.6 9 20.5 9.8 16.2 13.9 17.3 19.8 12 16.9 6.7 19.8 7.8 13.9 3.5 9.8 9.4 9Z'],
};
const NS = 'http://www.w3.org/2000/svg';
export const toneOf = (kind: string) => (KIND[kind] ?? KIND.other)[0];
export function symbolOf(kind: string): SVGSVGElement {
  const svg = document.createElementNS(NS, 'svg'),
    path = document.createElementNS(NS, 'path');
  for (const [k, v] of Object.entries({
    class: 'ex-symbol',
    viewBox: '0 0 24 24',
    fill: 'none',
    stroke: 'currentColor',
    'stroke-width': '.8',
    'stroke-linecap': 'round',
    'stroke-linejoin': 'round',
    'aria-hidden': 'true',
  }))
    svg.setAttribute(k, v);
  path.setAttribute('d', (KIND[kind] ?? KIND.other)[1]);
  svg.append(path);
  return svg;
}
