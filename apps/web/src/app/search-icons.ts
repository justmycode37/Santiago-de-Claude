// The signs of what the search finds.
import { MAP_LAYERS } from '../map-layers.ts';
import { KIND, type SearchIcon, type SearchKind } from './search-dom.ts';

const ICON_PATH: Record<string, string> = {
  plane: 'M10.5 4.5a1.5 1.5 0 0 1 3 0V9l7.5 4.5v2L13.5 13v4.5l2 1.5v1.5L12 19.5l-3.5 1V19l2-1.5V13L3 15.5v-2L10.5 9z',
  castle: 'M4 21V8h3v2.5h2V8h2v2.5h2V8h2v2.5h2V8h3v13zM10 21v-3.5a2 2 0 0 1 4 0V21',
  scissors:
    'M3.5 6a2.5 2.5 0 1 0 5 0a2.5 2.5 0 1 0-5 0M3.5 18a2.5 2.5 0 1 0 5 0a2.5 2.5 0 1 0-5 0M8 7.5L20 18M8 16.5L20 6',
  tent: 'M2.5 20h19M12 4L3.5 20M12 4l8.5 16M12 13l-3 7M12 13l3 7',
  mask: 'M4 5h16v7a8 8 0 0 1-16 0zM8.5 10h.01M15.5 10h.01M9 14.5a4 4 0 0 0 6 0',
  bread: 'M5 11a7 4.5 0 0 1 14 0v8H5zM9 9.5v3M12 9v3M15 9.5v3',
  eye: 'M2.5 12S6 5.5 12 5.5 21.5 12 21.5 12 18 18.5 12 18.5 2.5 12 2.5 12zM9.5 12a2.5 2.5 0 1 0 5 0a2.5 2.5 0 1 0-5 0',
};
const ENGINE_ICON: Record<string, [string, 'navy' | 'rose' | 'sun' | 'tang']> = {
  restaurant: ['fork', 'tang'],
  fast_food: ['fork', 'tang'],
  cafe: ['cup', 'tang'],
  bar: ['glass', 'rose'],
  ice_cream: ['icecream', 'tang'],
  bakery: ['bread', 'tang'],
  grocery: ['cart', 'rose'],
  mall: ['bag', 'rose'],
  shop: ['bag', 'rose'],
  hairdresser: ['scissors', 'rose'],
  pharmacy: ['cross', 'tang'],
  hospital: ['hospital', 'tang'],
  doctor: ['cross', 'tang'],
  dentist: ['tooth', 'tang'],
  hotel: ['bed', 'rose'],
  hut: ['shelter', 'rose'],
  camping: ['tent', 'rose'],
  museum: ['building', 'rose'],
  theatre: ['mask', 'rose'],
  zoo: ['tree', 'sun'],
  castle: ['castle', 'rose'],
  sight: ['star', 'rose'],
  viewpoint: ['eye', 'sun'],
  worship: ['worship', 'navy'],
  school: ['school', 'navy'],
  library: ['book', 'navy'],
  civic: ['building', 'navy'],
  police: ['shield', 'navy'],
  post: ['mail', 'navy'],
  bank: ['cash', 'sun'],
  parking: ['parking', 'navy'],
  car: ['car', 'rose'],
  bike: ['bike', 'rose'],
  taxi: ['car', 'rose'],
  airport: ['plane', 'navy'],
  info: ['info', 'navy'],
  sport: ['ball', 'sun'],
  swim: ['swim', 'sun'],
  park: ['tree', 'sun'],
  office: ['briefcase', 'navy'],
};
/** The engine's name for it (places of the land have that of their kind). */
export function engineIcon(icon: string | undefined, kind: SearchKind): SearchIcon | undefined {
  if (!icon) return;
  if (['city', 'mountain', 'water', 'nature'].includes(kind)) return KIND[kind];
  const e = ENGINE_ICON[icon],
    color = e && MAP_LAYERS.COLORS[e[1]];
  if (e && color)
    return {
      color: color.css,
      fg: e[1] === 'sun' ? color.ink : '',
      svg: `<path d="${ICON_PATH[e[0]] || MAP_LAYERS.GLYPHS[e[0]]}"/>`,
    };
}
/** A place of the map has the sign it has there. */
export function groupIcon(group: string, glyph: string): SearchIcon {
  const { color } = MAP_LAYERS.GROUPS.find((g) => g.key === group)!;
  return {
    color: `var(--${color})`,
    fg: color === 'sun' ? '#344D77' : '',
    svg: `<path d="${MAP_LAYERS.GLYPHS[glyph]}"/>`,
  };
}
const CATEGORY: Record<string, SearchKind> = {
  offices: 'building',
  restaurants: 'food',
  cafes: 'cafe',
  supermarkets: 'shop',
  hotels: 'bed',
  bars: 'bar',
  bakeries: 'cafe',
  pharmacies: 'health',
  museums: 'building',
  parks: 'nature',
  atms: 'money',
  gyms: 'sport',
};
export const categoryIcon = (key: string): SearchIcon => KIND[CATEGORY[key]] ?? KIND.other;
