// How the levels of a station are drawn, after the iPhone's LevelShader.swift: one even tone a face, as all of the drawn world, the light from where it comes for the houses.
import { BAYER, CUT_EDGE } from './cut.ts';
import { REACH } from './field.ts';

/** A corner of the rules' has 16 bytes: x, y, z in steps of so many metres (int16), its tone, nothing, its normal (int8), nothing, and u, v (int16): of a track 1/32 m along and 1/512 of half the gauge
 *  across; of all else v is the height over the floor, 1/32 m. */
const STEP = 1 / 32;
export const STRIDE = 16;
/** What a face is made of, in the order of the rules' (engine/rust/crates/rules/src/architecture/levels/mesh.rs): light, dark. */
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
const T = TONES.map((t, n) => `const int ${t.toUpperCase()} = ${n};`).join(' ');

const HEAD = `#version 300 es
precision highp float; precision highp int; precision highp sampler2DArray; ${T}
uniform vec3 u_tones[${TONES.length}]; uniform vec4 u_sun, u_haze; uniform float u_dark, u_shade, u_focal, u_back, u_share, u_now; uniform vec4 u_grid; uniform sampler2DArray u_masks;
${BAYER}
/** While one level goes over into another each pixel is of the one or of the other (cut.ts has the same pattern). */
bool other() { return (bayer4(ivec2(gl_FragCoord.xy)) < u_share) != (u_now > 0.5); }
float maskAt(vec2 p, float n) { return texture(u_masks, vec3((p - u_grid.xy) * u_grid.zw, n)).r; }
/** Far things take the colour of the air. */
vec3 aired(vec3 c, vec3 p) { float d = length(p) / u_haze.w; return mix(c, u_haze.rgb, 1.0 - exp(-d * d)); }
const float FIELD_REACH = ${((255 / 127) * REACH).toFixed(4)};`;
/** `u_rise`: how much of their height things have; `u_upto`: metres over which the height of a floor's things is counted down from. */
const CORNER = `#version 300 es
precision highp float; precision highp int; ${T}
uniform mat4 u_matrix; uniform vec3 u_eye; uniform float u_rise, u_upto, u_focal;
layout(location = 0) in vec3 a_at; layout(location = 1) in float a_tone; layout(location = 2) in vec3 a_normal; layout(location = 3) in vec2 a_uv;
out vec3 v_p, v_n; out vec2 v_uv, v_xy; out float v_deep; flat out int v_tone;
/** As if it stood so many metres nearer to the eye, but only for what hides what. */
vec4 forward(vec4 at, vec3 world, float by) {
  vec3 p = world - u_eye; float d = max(length(p), 0.01), nearer = min(by * d / max(-p.z, 0.02 * d), 4.0 * by); vec4 q = u_matrix * vec4(world - p / d * min(nearer, d * 0.5), 1.0);
  return vec4(at.xy, q.z / q.w * at.w, at.w); }`;
export const LEVEL_VS = `${CORNER}
void main() { vec3 at = a_at * ${STEP}; v_deep = u_upto - at.z; at.z *= u_rise; v_xy = at.xy; v_p = at - u_eye; v_n = a_normal / 127.0; v_uv = a_uv; v_tone = int(a_tone + 0.5); gl_Position = u_matrix * vec4(at, 1.0); }`;
/** The cut round the level and the edge on it: below the street as deep as all else, over it as high as the land is. */
export const RIM_VS = `${CORNER}
void main() { vec3 at = a_at * ${STEP}; if (at.z < 0.0) at.z *= u_rise; v_deep = 0.0; v_n = a_normal / 127.0; v_uv = a_uv; v_tone = int(a_tone + 0.5);
  if (v_tone == RIM || v_uv.x < 1000.0) at.xy += v_n.xy * max(0.0, 1.2 * length(at - u_eye) / u_focal - 0.15);
  v_xy = at.xy; v_p = at - u_eye; gl_Position = u_matrix * vec4(at, 1.0); if (v_tone == LIP) gl_Position = forward(gl_Position, at, 5.5); }`;
/** The side of the cut between the eye and the level: a little into the land, which hides it there. */
export const FRONT_VS = `${CORNER}
void main() { vec3 at = a_at * ${STEP}; if (at.z < 0.0) at.z *= u_rise; v_deep = 0.0; v_n = a_normal / 127.0; v_uv = a_uv; v_tone = int(a_tone + 0.5);
  at.xy -= v_n.xy * (0.5 + 2.0 * length(at - u_eye) / u_focal); v_xy = at.xy; v_p = at - u_eye; gl_Position = u_matrix * vec4(at, 1.0); }`;
const IN = `in vec3 v_p, v_n; in vec2 v_uv, v_xy; in float v_deep; flat in int v_tone; out vec4 fragColor;`;
const COLOUR = `uniform float u_near;
float stripe(float x, float a, float b, float d) { return clamp((min(x + d / 2.0, b) - max(x - d / 2.0, a)) / d, 0.0, 1.0); }
/** Sleepers and rails; at: metres along, and across in halves of the gauge. */
vec3 trackOf(vec2 at, vec2 d, vec3 bed) {
  float across = abs(at.y), period = 0.6, x = fract(at.x / period) * period, dx = max(d.x, 0.004), dy = max(d.y, 0.004);
  float s = dx > period ? 0.26 / period : stripe(x, 0.17, 0.43, dx) + stripe(x + period, 0.17, 0.43, dx) + stripe(x - period, 0.17, 0.43, dx);
  s *= stripe(across, -1.0, 1.68, dy) * (1.0 - smoothstep(0.12, 0.5, dx));
  return mix(mix(bed, vec3(u_dark > 0.5 ? 0.202 : 0.668), s), vec3(0.55), stripe(across, 0.952, 1.048, dy) * mix(1.0, 0.5, smoothstep(0.15, 1.2, dy))); }
vec3 levelColour() {
  vec3 c = u_tones[v_tone], n = v_n; float high = max(0.0, v_uv.y / 32.0), pixel = length(v_p) / u_focal;
  if (v_tone == RIM || v_tone == LIP) {
    // One tone all along it, whichever way it goes: darker the deeper down the cut, and where its edge is round.
    c *= 1.0 - u_shade * (v_tone == RIM ? 0.3 + 1.9 * (1.0 - exp(-max(0.0, v_uv.x - v_uv.y) / 32.0 / 7.0)) : 0.35 * (1.0 - clamp(sin(v_uv.x / 1000.0), 0.0, 1.0)));
    return aired(c, v_p); }
  // (steps and arrows that are finer than the picture: their mean, not a pattern of dots)
  float far = smoothstep(0.05, 0.16, pixel);
  if (v_tone == STEP || v_tone == RISER) { c = mix(c, mix(u_tones[STEP], u_tones[RISER], 0.4), far); n = mix(n, vec3(0.0, 0.0, 1.0), far); }
  if (v_tone == ARROW) c = mix(c, mix(u_tones[BELT], c, 0.25), smoothstep(0.08, 0.25, pixel));
  n = normalize(n); if (dot(n, v_p) > 0.0) n = -n;
  vec2 at = v_uv / vec2(32.0, 512.0), wide = fwidth(at);
  if (v_tone == TRACK) c = trackOf(at, wide, c);
  float light = 0.5 + 0.5 * dot(n, u_sun.xyz);
  c *= 1.0 - u_sun.w * (1.0 - light) * (n.z > 0.9 ? 0.6 : 1.0);
  c *= 1.0 - 0.22 * clamp(-n.z, 0.0, 1.0);
  // (darker where a wall meets its floor, and the floor along its walls, blocks and stairs: a room, not a sheet of paper)
  if (v_tone == WALL || v_tone == ROOM || v_tone == PILLAR) c *= 1.0 - u_shade * 0.8 * exp(-high / 0.7);
  if (u_near > 0.5 && (v_tone == FLOOR || v_tone == PLATFORM)) c *= 1.0 - u_shade * 0.75 * exp(-max(0.0, maskAt(v_xy, u_near) - ${CUT_EDGE}) * FIELD_REACH / 0.8);
  // (what leads down gets darker on its way)
  if (u_back == 0.0 && v_tone != TRACK) c *= 1.0 - 0.38 * (1.0 - exp(-max(0.0, v_deep - 0.5) / 3.5));
  return aired(mix(c, u_tones[SOIL] * (u_dark > 0.5 ? 0.8 : 0.86), u_back), v_p); }`;
export const LEVEL_FS = `${HEAD}
${IN} ${COLOUR}
void main() { if (other()) discard; fragColor = vec4(levelColour(), 1.0); }`;
export const RIM_FS = `${HEAD}
${IN} ${COLOUR} uniform float u_field, u_top;
void main() { if (other()) discard; float side = dot(v_n, v_p);
  // (the side of the cut before the floor is FRONT_FS's)
  if (v_tone == RIM && side > 0.0) discard;
  // (the edge's outer side goes down into the land: across the level it stands behind the wall, and before it there is no land it would go into)
  if (v_tone == LIP && v_uv.x > 2250.0) { if (side < 0.0) discard; vec3 p = v_p - vec3(v_n.xy * 0.6, 0.0); float top = u_top; if (top < -0.5 && p.z > top + 0.1 && p.z < -0.1 && maskAt(v_xy - v_p.xy + p.xy * (top / p.z), u_field) > ${CUT_EDGE}) discard; }
  fragColor = vec4(levelColour(), 1.0); }`;
/** The side of the cut before the level, over all that is behind it: the land goes on to the edge and hides what a pit's edge does, but the floor shines through a little. It has the land's own picture (`u_land`),
 * which is there where the eye has it. */
export const FRONT_FS = `${HEAD}
${IN} uniform sampler2D u_land; uniform vec4 u_from; uniform float u_dim;
void main() { if (other() || v_tone != RIM || dot(v_n, v_p) <= 0.0) discard; float up = clamp(v_uv.y / max(v_uv.x, 1.0), 0.0, 1.0);
  vec3 c = mix(texture(u_land, (gl_FragCoord.xy - u_from.xy) * u_from.zw).rgb, u_haze.rgb, u_dim);
  // (all of it at its foot: there it goes over into the land without a line)
  fragColor = vec4(c, 1.0) * mix(mix(0.66, 0.8, up), 1.0, 1.0 - smoothstep(0.0, 0.22, up)); }`;
export const GLASS_FS = `${HEAD}
${IN}
void main() { if (other()) discard; float a = mix(0.16, 0.5, pow(1.0 - abs(dot(normalize(v_n), normalize(v_p))), 3.0)); fragColor = vec4(aired(u_tones[PANE], v_p), 1.0) * a; }`;

/** The ground between the corridors: a plane, there where the outline is, and open where stairs lead down. `u_slices`: its outline, where it is not, its tone, and whether it is darker towards its edge.
 *  With `u_clear` it is what is left out of the map there: all that has been drawn makes room for the level. */
const GROUND = `uniform mat4 u_matrix; uniform vec3 u_eye; uniform float u_rise, u_clear; out vec3 v_p; out vec2 v_xy;
void put(vec3 at) { v_xy = at.xy; v_p = at - u_eye; gl_Position = u_matrix * vec4(at, 1.0); if (u_clear > 0.5) gl_Position.z = gl_Position.w * 0.999999; }`;
export const PLANE_VS = `#version 300 es
precision highp float; uniform vec4 u_grid; uniform float u_z; ${GROUND}
void main() { put(vec3(u_grid.xy + vec2(gl_VertexID & 1, gl_VertexID >> 1) / u_grid.zw, u_z * u_rise)); }`;
/** The same as the land lies. */
export const LAND_VS = `#version 300 es
precision highp float; ${GROUND} layout(location = 0) in vec3 a_at;
void main() { put(a_at); }`;
export const PLANE_FS = `${HEAD}
in vec3 v_p; in vec2 v_xy; uniform vec4 u_slices; uniform float u_clear; out vec4 fragColor;
void main() { if (other()) discard; float edge = maskAt(v_xy, u_slices.x); if (edge <= ${CUT_EDGE} - 0.02) discard;
  if (u_slices.y > 0.5 && maskAt(v_xy, u_slices.y) > ${CUT_EDGE}) discard;
  vec3 c = u_tones[int(u_slices.z)] * (1.0 - u_sun.w * (0.5 - 0.5 * u_sun.z) * 0.6);
  // (a little darker towards its edge: it lies lower than all round it)
  if (u_slices.w > 0.5) c *= 1.0 - u_shade * 0.5 * exp(-(edge - ${CUT_EDGE}) * FIELD_REACH / 1.6);
  fragColor = vec4(aired(mix(c, u_tones[SOIL] * (u_dark > 0.5 ? 0.8 : 0.86), u_back), v_p), 1.0); }`;
/** All round it steps back: a veil of the air's colour over all that is drawn by then. */
export const VEIL_VS = `#version 300 es
void main() { gl_Position = vec4(vec2(gl_VertexID & 1, gl_VertexID >> 1) * 2.0 - 1.0, 0.0, 1.0); }`;
export const VEIL_FS = `#version 300 es
precision mediump float; uniform vec4 u_veil; out vec4 fragColor; void main() { fragColor = vec4(u_veil.rgb, 1.0) * u_veil.a; }`;
export const UNIFORMS = [
  ...['u_matrix', 'u_eye', 'u_rise', 'u_upto', 'u_focal', 'u_tones', 'u_sun', 'u_haze', 'u_dark', 'u_shade', 'u_back'],
  ...['u_share', 'u_now', 'u_grid', 'u_masks', 'u_near', 'u_field', 'u_top', 'u_land', 'u_from', 'u_dim', 'u_z'],
  ...['u_slices', 'u_clear', 'u_veil'],
];
