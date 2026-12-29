// The colours of the 3D station view (station3d-solid.ts), light and dark: the old look's, and the new look's, which are the iPhone app's
// (apps/ios/Santiago/Station3D/Model/View/StationLook.swift): neutrals for all that stands there, petrol for your way, your platform and your coach.
const PINS = { shop: 0x5b6cff, food: 0xe0533d, service: 0x1f8a4c, toilets: 0x7a5cc4 };
/** Escalators; your way, its rim and arrowheads, the step shown, its two ends; the walker, you and how exact that is (its opacity); the trains' outlines, yours and the one you get off. */
const OLD = {
  up: 0x0f9d8a, down: 0xe07b00, both: 0x8a929c, route: 0xffc928, routeCase: 0x14161a, onRoute: 0x14161a, rim: 0xffffff, start: 0x1f8a4c, end: 0xd7263d,
  walkerRing: 0x14161a, you: 0x0a84ff, youArea: 0.13, pins: PINS, hemi: 0x8a8f99, zoneOff: 0x3ddc84,
};
const grey = (n: number) => ({ shop: n, food: n, service: n, toilets: n });
export const STATION_COLOURS = {
  old: {
    dark: {
      bg: 0x101317, top: 0x5a554c, deep: 0x2d3a4d, edge: 0x0a0c0f, wall: 0x6d7480, kerb: 0x1b2027, glass: 0x9fc2e6, track: 0x1a1d22, rail: 0x6b717a,
      step: 0xb9b2a5, riser: 0x55524c, room: 0x6b6f86, outline: 0x8a94a3, truss: 0x3d434c, handrail: 0x0d0f12, glassEdge: 0x7f9fc4,
      povWall: 0x4a4f58, povCeil: 0x3a3d42, povFloor: 0x55524d, under: 0x1d1c1a, bed: 0x23221f, steel: 0x8d939b,
      ...OLD, hemiPov: 0x6a665f, holo: 0x52d6ff, holoOn: 0xffc928, holoOff: 0x3ddc84,
    },
    light: {
      bg: 0xeef1f4, top: 0xe9e2d4, deep: 0x8e9cb0, edge: 0x3a4250, wall: 0xf7f5f0, kerb: 0x6a7180, glass: 0x7fb2e5, track: 0x50545b, rail: 0x9aa0a8,
      step: 0xf2ece0, riser: 0x9c9384, room: 0xd9dcef, outline: 0x56606e, truss: 0xaeb5bf, handrail: 0x2a2f37, glassEdge: 0x5d8fc4,
      povWall: 0xe4e1da, povCeil: 0xe2e2df, povFloor: 0xd9d5cd, under: 0x3b3934, bed: 0x4a4843, steel: 0x9aa1aa,
      ...OLD, hemiPov: 0xd6d0c6, holo: 0x0a7fb5, holoOn: 0xc98a00, holoOff: 0x1f8a4c,
    },
  },
  new: {
    dark: {
      bg: 0x151515, top: 0x484848, deep: 0x2a2a2a, edge: 0x080808, wall: 0x606060, kerb: 0x151515, glass: 0xb5b5b5, track: 0x151515, rail: 0x6e6e6e,
      step: 0x7e7e7e, riser: 0x444444, room: 0x595959, outline: 0x8a8a8a, truss: 0x383838, handrail: 0x0e0e0e, glassEdge: 0x8c8c8c,
      povWall: 0x787878, povCeil: 0x6e6e6e, povFloor: 0x6a6a6a, under: 0x212121, bed: 0x2b2b2b, steel: 0x8e8e8e,
      up: 0x7a7a7a, down: 0x7a7a7a, both: 0x7a7a7a, route: 0x65b5ce, routeCase: 0x1d4553, onRoute: 0x151515, rim: 0xffffff, start: 0x1d4553, end: 0x65b5ce,
      walkerRing: 0xffffff, you: 0x65b5ce, youArea: 0.06, pins: grey(0x949494), hemi: 0x8f8f8f, zoneOff: 0x65b5ce,
      hemiPov: 0x747474, holo: 0xa3a3a3, holoOn: 0x65b5ce, holoOff: 0x65b5ce,
    },
    light: {
      bg: 0xf6f6f6, top: 0xffffff, deep: 0xcfcfcf, edge: 0x555555, wall: 0xffffff, kerb: 0x8c8c8c, glass: 0xa8a8a8, track: 0x9c9c9c, rail: 0xd2d2d2,
      step: 0xffffff, riser: 0xa8a8a8, room: 0xe5e5e5, outline: 0x6a6a6a, truss: 0xb4b4b4, handrail: 0x444444, glassEdge: 0x8c8c8c,
      povWall: 0xf4f4f4, povCeil: 0xf0f0f0, povFloor: 0xe5e5e5, under: 0x444444, bed: 0x545454, steel: 0x9d9d9d,
      up: 0x8a8a8a, down: 0x8a8a8a, both: 0x8a8a8a, route: 0x176b87, routeCase: 0x0c4254, onRoute: 0xffffff, rim: 0x93c3d3, start: 0x0c4254, end: 0x176b87,
      walkerRing: 0xffffff, you: 0x176b87, youArea: 0.09, pins: grey(0x7a7a7a), hemi: 0x8f8f8f, zoneOff: 0x176b87,
      hemiPov: 0xdedede, holo: 0x6c6c6c, holoOn: 0x176b87, holoOff: 0x176b87,
    },
  },
};
export type StationColours = (typeof STATION_COLOURS)['old']['dark'];
/** A colour of the drawn surfaces (`#rrggbb`, `#rgb`, `rgb()`, `rgba()`) as the grey of its brightness. */
export function neutral(css: string): string {
  const hex = /^#([\da-f]{3}|[\da-f]{6})$/i.exec(css)?.[1], full = hex?.length === 3 ? hex.replace(/./g, '$&$&') : hex;
  const [r, g, b, a] = full ? [0, 2, 4].map((i) => parseInt(full.slice(i, i + 2), 16)) : (css.match(/[\d.]+/g) ?? []).map(Number), v = Math.round(0.2126 * r + 0.7152 * g + 0.0722 * b);
  return Number.isNaN(v) ? css : a === undefined ? `rgb(${v},${v},${v})` : `rgba(${v},${v},${v},${a})`;
}
