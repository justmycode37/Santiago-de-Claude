// The corners the shared rules make of a station's levels, and the colours of what they are of.

/** A corner of the rules' has 16 bytes: x, y, z in steps of so many metres (int16), its tone, nothing, its normal (int8), nothing, and u, v (int16): of a track 1/32 m along and 1/512 of half the gauge
 *  across; of all else v is the height over the floor, 1/32 m. */
export const STEP = 1 / 32;
export const STRIDE = 16;
/** What a face is made of, in the order of the rules' (engine/rust/crates/station/src/architecture/levels/mesh.rs): light, dark. */
const COLOURS = {
  floor: [0xffffff, 0x55585a],
  platform: [0xfbfbfb, 0x505355],
  side: [0xc9ccce, 0x303234],
  wall: [0xe3e5e7, 0x494c4e],
  top: [0xb3b7ba, 0x7a7e80],
  room: [0xcfd0d1, 0x3c3f41],
  roof: [0xdcddde, 0x45484a],
  step: [0xf6f7f7, 0x5e6163],
  riser: [0xc1c3c4, 0x383b3d],
  belt: [0xb0b3b4, 0x2a2d2f],
  arrow: [0xffffff, 0xb9bdbf],
  rail: [0x8d9295, 0x8c9093],
  track: [0xbabcbc, 0x1d1e1e],
  line: [0xffffff, 0xb4b6b8],
  post: [0x9a9ea1, 0x8a8d90],
  pane: [0xd5dde1, 0x8a9ba3],
  pillar: [0xbcc0c3, 0x65686a],
  rim: [0xdadcdd, 0x2c2e2f],
  soil: [0xc8c9ca, 0x1c1d1e],
  earth: [0xd0d1d2, 0x2a2c2d],
  lip: [0xfafafa, 0x56595b],
};
export const TONES = Object.keys(COLOURS) as (keyof typeof COLOURS)[];
export const toneColours = (dark: boolean) =>
  new Float32Array(
    TONES.flatMap((t) => ((c) => [(c >> 16) / 255, ((c >> 8) & 255) / 255, (c & 255) / 255])(COLOURS[t][+dark])),
  );
