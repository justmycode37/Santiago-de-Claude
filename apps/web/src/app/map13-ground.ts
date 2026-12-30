// Tones and fonts used by custom overlays. Ground paint and names live in kante-map.
/** name: [light, dark] */
export const GROUND = {
  ground: ['#F8F8F8', '#151515'],
  clear: ['rgba(248,248,248,0)', 'rgba(21,21,21,0)'],
  green: ['#E9EFE6', '#1A201B'],
  pitch: ['#E3EBE0', '#1E251F'],
  greenEdge: ['#DCE5D8', '#222A23'],
  ice: ['#EAF2F5', '#1C2428'],
  bare: ['#EFEDE8', '#1D1C1A'],
  water: ['#D9E7ED', '#18262D'],
  waterEdge: ['#C4D7DF', '#22353E'],
  waterInk: ['#5C8596', '#6F97A8'],
  house: ['#EAEAEA', '#212121'],
  houseNear: ['#E2E2E2', '#262626'],
  houseEdge: ['#CDCDCD', '#3A3A3A'],
  road: ['#FFFFFF', '#383838'],
  main: ['#FFFFFF', '#444444'],
  roadEdge: ['#C6C6C6', '#101010'],
  mainEdge: ['#B0B0B0', '#0C0C0C'],
  path: ['#ABABAB', '#4C4C4C'],
  tunnel: ['#C4C4C4', '#3A3A3A'],
  rail: ['#7A7A7A', '#8E8E8E'],
  tram: ['#A8A8A8', '#606060'],
  border: ['#C2C2C2', '#4A4A4A'],
  contour: ['#DCDCDC', '#242424'],
  rock: ['#8A8A8A', '#3A3A3A'],
  ink: ['#444444', '#D0D0D0'],
  soft: ['#767676', '#9A9A9A'],
  halo: ['rgba(255,255,255,0.9)', 'rgba(21,21,21,0.9)'],
} as const satisfies Record<string, readonly [string, string]>;
/** The app's own names are in the system's typeface, drawn on the device (`ownNames` in map13.ts); the weight is read from the first name, which no device has. */
export const NAMES = {
  semibold: ['Santiago Semibold,-apple-system,BlinkMacSystemFont,system-ui'],
  medium: ['Santiago Medium,-apple-system,BlinkMacSystemFont,system-ui'],
};
