// What the landmarks are drawn with: the iPhone app's shader for WebGL 2 (LandmarkShader.swift).
// Places are metres round an origin near the camera: x to the east, y to the north, z above the sea.

const HEAD = `#version 300 es
precision highp float; precision highp int; uniform vec4 u_sun; uniform bool u_dark; uniform vec3 u_eye;`;
const DITHER = `
float bayer() { int[16] m = int[16](0,8,2,10,12,4,14,6,3,11,1,9,15,7,13,5); ivec2 p = ivec2(gl_FragCoord.xy) & 3; return (float(m[p.x + p.y * 4]) + 0.5) / 16.0; }
/** Above 0: this share of it is there; below 0: what another shape leaves, which has as much. */
bool gone(float share) { return share >= 0.0 ? bayer() > share : bayer() <= -share; }`;
export const MATERIALS = 64;
/** `u_tones`: a material's colour, and as the fourth 1: of the houses' walls and roofs, 0: its own, below 0: a way, as light as that on this map (its first number says how light). */
export const LANDMARK_VS = `${HEAD}
uniform mat4 u_matrix; uniform vec4 u_middle, u_tones[${MATERIALS}]; uniform vec3 u_stretch, u_lift;
layout(location = 0) in vec3 a_at; layout(location = 1) in float a_material; layout(location = 2) in float a_open; layout(location = 3) in vec3 a_normal; layout(location = 4) in float a_tone;
out vec3 v_p, v_n, v_colour; out float v_open, v_height; flat out float v_plain;
void main() {
  vec3 at = u_middle.xyz + a_at * u_middle.w; vec4 m = u_tones[min(int(a_material + 0.5), ${MATERIALS - 1})]; v_height = at.z - u_lift.x;
  v_p = vec3(at.xy * u_stretch.xy, u_lift.x + u_lift.z + v_height * u_lift.y); v_n = a_normal; v_open = a_open; v_colour = m.a < 0.0 ? m.rgb : m.rgb * (1.0 + (a_tone - 128.0) / 250.0); v_plain = m.a;
  gl_Position = u_matrix * vec4(v_p, 1.0); if (u_stretch.z > 0.0) gl_Position.z -= u_stretch.z * gl_Position.w; }`;
export const LANDMARK_FS = `${HEAD}${DITHER}
uniform vec3 u_wall, u_roof; uniform float u_shown; uniform bool u_bridge; in vec3 v_p, v_n, v_colour; in float v_open, v_height; flat in float v_plain; out vec4 fragColor;
void main() {
  if (u_shown != 1.0 && gone(u_shown)) discard;
  vec3 n = normalize(v_n); float light = 0.5 + 0.5 * dot(n, u_sun.xyz), roof = smoothstep(0.25, 0.4, n.z), plain = max(v_plain, 0.0);
  if (v_plain < 0.0 && roof > 0.0) { fragColor = vec4(v_colour * (1.0 - u_sun.w * (1.0 - light)) / (1.0 - u_sun.w * (0.5 - 0.5 * u_sun.z)) * (u_dark ? 1.0 : 0.978), 1.0); return; }
  vec3 wall = u_wall * (u_bridge && u_dark ? 1.45 : 1.0);
  vec3 c = mix(v_colour * mix(wall / u_wall, vec3(1.0), roof), v_colour * mix(wall, u_roof, roof), plain);
  c = min(c * (1.0 - u_sun.w * (1.0 - light)), 1.0) * (1.0 - (1.0 - v_open) * mix(0.5, 0.3, plain));
  fragColor = vec4(min(c * (1.0 - plain * (u_dark ? 0.4 : 0.19) * (1.0 - roof) * exp(-max(0.0, v_height) / 2.8)), 1.0), 1.0); }`;
