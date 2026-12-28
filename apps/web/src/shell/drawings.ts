// The symbols of the new look, drawn for it: 24 × 24, lines of 1.6 in the text's colour. A tab's symbol has a second, filled drawing for the page on show.
// (No DOM: the build draws the first picture with it, still.ts. The page: icons.ts)
const HOUSE =
  'M3.5 12.9Q3.5 11.43 4.6 10.45L10.7 5Q12 3.84 13.3 5L19.4 10.45Q20.5 11.43 20.5 12.9V18Q20.5 20 18.5 20H5.5Q3.5 20 3.5 18Z';
const DOOR = 'M9.7 20V16A2.3 2.3 0 0 1 14.3 16V20',
  BOARDS =
    'M6.5 4.6H16.3L19.4 7 16.3 9.4H6.5Q5.5 9.4 5.5 8.4V5.6Q5.5 4.6 6.5 4.6ZM17.5 12.2H7.7L4.6 14.6 7.7 17H17.5Q18.5 17 18.5 16V13.2Q18.5 12.2 17.5 12.2Z';
const line = (d: string) => `<path d="${d}"/>`,
  solid = (d: string) => `<path d="${d}" fill="currentColor" fill-rule="evenodd" stroke-width=".5"/>`;
export const ICONS = {
  now: line(HOUSE) + line(DOOR),
  'now-on': `<path d="${HOUSE}${DOOR}Z" fill="currentColor" fill-rule="evenodd" stroke-width="1"/>`,
  map:
    line(
      'M3.5 7.3Q3.5 6.4 4.3 6.1L8.9 4.3 15.1 6.9 19.2 5.2Q20.5 4.7 20.5 6V16.7Q20.5 17.6 19.7 17.9L15.1 19.7 8.9 17.1 4.8 18.8Q3.5 19.3 3.5 18Z',
    ) + line('M8.9 4.3V17.1M15.1 6.9V19.7'),
  'map-on': solid(
    'M3.2 7.3Q3.2 6.2 4.2 5.8L8 4.3V17.1L4.8 18.9Q3.2 19.6 3.2 18ZM9.7 4.2 14.3 6.2V19.7L9.7 17.7ZM16 6.9 19.2 5.1Q20.8 4.4 20.8 6V16.7Q20.8 17.8 19.8 18.2L16 19.7Z',
  ),
  explore: line(BOARDS) + line('M12 2.4V4.6M12 9.4V12.2M12 17V21.4M9 21.4H15'),
  'explore-on': solid(BOARDS) + line('M12 2.4V4.6M12 9.4V12.2M12 17V21.4M9 21.4H15'),
  menu: '<path d="M4 8H20M4 16H14" stroke-width="2"/>',
  locate: line('M20 4 4 11 11 13 13 20Z'),
  turn: line('M5 18.5V14Q5 10 9 10H19M15 5.8 19.2 10 15 14.2'),
  pin: '<path d="M12 22C10 17 4.8 14.6 4.8 9.2A7.2 7.2 0 0 1 19.2 9.2C19.2 14.6 14 17 12 22ZM12 6.6A2.7 2.7 0 1 0 12 12 2.7 2.7 0 1 0 12 6.6Z" fill="currentColor" fill-rule="evenodd" stroke="none"/>',
  search: line('M10.5 4A6.5 6.5 0 1 0 10.5 17 6.5 6.5 0 1 0 10.5 4ZM15.3 15.3 20 20'),
  plus: line('M12 5V19M5 12H19'),
  right: line('M9.5 6 15.5 12 9.5 18'),
  back: line('M14.5 5 7.5 12 14.5 19'),
  close: line('M6 6 18 18M18 6 6 18'),
  check: line('M5 12.5 10 17.5 19 7'),
  sun: line(
    'M12 8A4 4 0 1 0 12 16 4 4 0 1 0 12 8ZM12 2.8V4.6M12 19.4V21.2M2.8 12H4.6M19.4 12H21.2M5.5 5.5 6.8 6.8M17.2 17.2 18.5 18.5M18.5 5.5 17.2 6.8M6.8 17.2 5.5 18.5',
  ),
  moon: line('M19.8 14.6A8.2 8.2 0 0 1 9.4 4.2 8.2 8.2 0 1 0 19.8 14.6Z'),
  gear: line(
    'M12 8.8A3.2 3.2 0 1 0 12 15.2 3.2 3.2 0 1 0 12 8.8ZM10.4 3H13.6L14.2 5.5 16.4 6.8 18.9 6 20.5 8.8 18.6 10.7V13.3L20.5 15.2 18.9 18 16.4 17.2 14.2 18.5 13.6 21H10.4L9.8 18.5 7.6 17.2 5.1 18 3.5 15.2 5.4 13.3V10.7L3.5 8.8 5.1 6 7.6 6.8 9.8 5.5Z',
  ),
  cube: line('M12 3 19.8 7.5V16.5L12 21 4.2 16.5V7.5ZM4.2 7.5 12 12 19.8 7.5M12 12V21'),
  camera: line(
    'M3.5 7.5V5.5Q3.5 3.5 5.5 3.5H7.5M16.5 3.5H18.5Q20.5 3.5 20.5 5.5V7.5M20.5 16.5V18.5Q20.5 20.5 18.5 20.5H16.5M7.5 20.5H5.5Q3.5 20.5 3.5 18.5V16.5M7.5 9.5H9.5L10.5 8H13.5L14.5 9.5H16.5V15.5H7.5ZM12 11A1.5 1.5 0 1 0 12 14 1.5 1.5 0 1 0 12 11Z',
  ),
  train: line(
    'M8.5 3.5H15.5Q18.5 3.5 18.5 6.5V14.5Q18.5 17.5 15.5 17.5H8.5Q5.5 17.5 5.5 14.5V6.5Q5.5 3.5 8.5 3.5ZM5.5 11.5H18.5M8.8 14.5H8.9M15.1 14.5H15.2M8.5 17.5 6.5 20.5M15.5 17.5 17.5 20.5',
  ),
  star: line('M12 3.6 14.6 9 20.5 9.8 16.2 13.9 17.3 19.8 12 16.9 6.7 19.8 7.8 13.9 3.5 9.8 9.4 9Z'),
  calendar: line(
    'M6 5H18Q20.5 5 20.5 7.5V17.5Q20.5 20 18 20H6Q3.5 20 3.5 17.5V7.5Q3.5 5 6 5ZM3.5 9.5H20.5M8 13H8.1M12 13H12.1M16 13H16.1M8 16.3H8.1M12 16.3H12.1',
  ),
  puzzle: line(
    'M5.5 6.5H9.6A2.4 2.4 0 1 1 14.2 6.5H18.5V10.6A2.4 2.4 0 1 1 18.5 15.2V19.5H5.5Q3.5 19.5 3.5 17.5V8.5Q3.5 6.5 5.5 6.5Z',
  ),
  layers: line('M12 3.8 20.5 8.4 12 13 3.5 8.4ZM3.5 12.2 12 16.8 20.5 12.2M3.5 16 12 20.6 20.5 16'),
  work: line(
    'M5.5 7.5H18.5Q20.5 7.5 20.5 9.5V17.5Q20.5 19.5 18.5 19.5H5.5Q3.5 19.5 3.5 17.5V9.5Q3.5 7.5 5.5 7.5ZM8.5 7.5V6Q8.5 4.5 10 4.5H14Q15.5 4.5 15.5 6V7.5M3.5 12.5H20.5M12 11.5V13.8',
  ),
  night: line('M4 20V10.5L12 4 20 10.5V20M12 20V14'),
} as const;
export type IconName = keyof typeof ICONS;
export const drawn = (name: IconName, size = 24, cls = '') =>
  `<svg class="look-icon ${cls}" width="${size}" height="${size}" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${ICONS[name]}</svg>`;
