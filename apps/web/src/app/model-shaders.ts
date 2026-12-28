// What the vehicles and landmarks are drawn with: the iPhone app's shaders for WebGL 2 (ModelShader, TrafficShader, LandmarkShader.swift).
// Places are metres round an origin near the camera: x to the east, y to the north, z above the sea.

/** Corners of the outline of a plain shape seen from above, from near and from further away; the triangles of one. */
export const ROUND = 16,
  ROUGH = 8,
  boxTriangles = (round: number) => 4 * round + round - 2;
/** Of a coach (`flags`). */
export const CAB_FRONT = 1,
  CAB_REAR = 2,
  DISC = 4,
  ASIDE = 8,
  TURNED = 32,
  JOINT = 64,
  TAIL = 128,
  MODEL = 256,
  HANGS = 512;
export const CORNERS = ['a_rear', 'a_front', 'a_colour', 'a_flags', 'a_more'] as const;

const HEAD = `#version 300 es
precision highp float; precision highp int; uniform vec4 u_sun; uniform bool u_dark; uniform vec3 u_eye;`;
const DITHER = `
float bayer() { int[16] m = int[16](0,8,2,10,12,4,14,6,3,11,1,9,15,7,13,5); ivec2 p = ivec2(gl_FragCoord.xy) & 3; return (float(m[p.x + p.y * 4]) + 0.5) / 16.0; }
/** Above 0: this share of it is there; below 0: what another shape leaves, which has as much. */
bool gone(float share) { return share >= 0.0 ? bayer() > share : bayer() <= -share; }`;
/** For what stands on a map that is only roughly as high as the land: it counts as nearer to the eye by so many metres, more where one looks along the ground. */
const COACH = `
uniform mat4 u_matrix; uniform vec4 u_depth; uniform float u_rise, u_before;
layout(location = 0) in vec4 a_rear; layout(location = 1) in vec4 a_front; layout(location = 2) in vec4 a_colour; layout(location = 3) in uint a_flags; layout(location = 4) in vec2 a_more;
const uint CAB_FRONT = 1u, CAB_REAR = 2u, DISC = 4u, ASIDE = 8u, TURNED = 32u, JOINT = 64u, TAIL = 128u, MODEL = 256u, HANGS = 512u;
vec4 clipOf(vec3 p) {
  vec4 at = u_matrix * vec4(p, 1.0); vec3 to = p - u_eye; float d = max(length(to), 0.01), by = (a_flags & HANGS) > 0u ? 0.0 : u_before;
  float nearer = min(min(by * d / max(-to.z, 0.02 * d), 4.0 * by), d * 0.5), w = at.w - nearer * u_depth.z;
  if (at.w > 0.0 && w > 0.0) at.z = at.w * (u_depth.x + u_depth.y / w);
  return at;
}`;
const PAINT = `
vec3 unpainted() { return u_dark ? vec3(0.44, 0.45, 0.46) : vec3(0.80, 0.81, 0.82); }
/** Paint in the map's light: colours a little calmer than they are, matte like clay, and panes with some of the sky in them (in the dark of the light behind them). */
vec3 painted(vec3 c, float glass, vec3 n, vec3 p, float open) {
  c = mix(vec3(dot(c, vec3(0.3, 0.59, 0.11))), c, 0.88); c = u_dark ? c * 0.86 + 0.02 : c * 0.96 + 0.03;
  float light = 0.5 + 0.5 * dot(n, u_sun.xyz), edge = 1.0 - clamp(dot(n, normalize(u_eye - p)), 0.0, 1.0);
  vec3 lit = c * (1.0 - u_sun.w * (1.0 - light)) * (0.45 + 0.55 * open) + (u_dark ? 0.05 : 0.04) * clamp(n.z, 0.0, 1.0);
  vec3 pane = u_dark ? mix(c, vec3(0.62, 0.53, 0.38), 0.42) : mix(c, vec3(0.914, 0.937, 0.953), 0.10 + 0.5 * edge * edge * edge);
  return mix(lit, pane, glass);
}
float paneOf(float a) { return clamp(2.0 - 2.0 * a, 0.0, 1.0); }`;

/** A car's own shape. `u_size`: its length, width, height; `u_turns`: its axles, `u_axle` how high they are; `u_fresh`: how far its picture has come. */
export const MODEL_VS = `${HEAD}${COACH}
uniform vec3 u_size; uniform vec4 u_turns; uniform float u_axle;
layout(location = 5) in vec3 a_at; layout(location = 6) in float a_material; layout(location = 7) in float a_open; layout(location = 8) in vec3 a_normal; layout(location = 9) in float a_level;
layout(location = 10) in vec2 a_uv; layout(location = 11) in vec4 a_paint;
out vec3 v_p, v_n; out vec2 v_uv; out float v_open; flat out vec4 v_plain; flat out float v_share;
void main() {
  vec3 way = a_front.xyz - a_rear.xyz; float len = max(length(way), 0.01), turn = (a_flags & TURNED) > 0u ? -1.0 : 1.0, k = a_rear.w / u_size.y;
  vec3 u = way / len, l = normalize(vec3(-u.y, u.x, 0.0) + vec3(1e-6, 0.0, 0.0)), up = cross(u, l);
  vec3 at = a_at / 1000.0 * vec3(turn * len / u_size.x, turn * k, a_front.w / u_size.z), n = vec3(a_normal.xy * turn, a_normal.z);
  v_p = (a_rear.xyz + a_front.xyz) * 0.5;
  if (a_level > 0.5) {
    vec2 axle = vec2(u_turns[(int(a_level + 0.5) - 1) & 3] * turn * len / u_size.x, u_axle * a_front.w / u_size.z);
    v_p += u * axle.x + up * axle.y * u_rise; at -= vec3(axle.x, 0.0, axle.y); up = vec3(0.0, 0.0, 1.0); u = cross(l, up);
  }
  v_p += u * at.x + l * at.y + up * at.z * u_rise; v_n = u * n.x + l * n.y + up * n.z; v_uv = a_uv; v_open = a_open; v_share = a_more.y;
  bool ahead = (a_material < 2.5) == (turn > 0.0), lit = (a_flags & (ahead ? CAB_FRONT : TAIL)) > 0u;
  v_plain = a_material < 0.5 ? vec4(0.0, 0.0, 0.0, -1.0) : a_material < 1.5 ? vec4(a_paint.rgb, 0.0) : vec4(!lit ? vec3(0.32, 0.33, 0.34) : ahead ? vec3(1.0, 0.98, 0.90) : vec3(0.86, 0.09, 0.07), 1.0);
  gl_Position = clipOf(v_p); }`;
export const MODEL_FS = `${HEAD}${DITHER}${PAINT}
uniform sampler2D u_page; uniform float u_fresh; in vec3 v_p, v_n; in vec2 v_uv; in float v_open; flat in vec4 v_plain; flat in float v_share; out vec4 fragColor;
void main() {
  if (gone(v_share)) discard;
  vec4 t = texture(u_page, v_uv);
  if (v_plain.w > 0.5) { fragColor = vec4(v_plain.rgb, 1.0); return; }
  bool page = v_plain.w < 0.0;
  fragColor = vec4(painted(page ? mix(unpainted(), t.rgb, u_fresh) : v_plain.rgb, page ? paneOf(t.a) : 0.0, normalize(v_n), v_p, v_open), 1.0); }`;

/** A box whose upright edges are round, more so where a cab is, and whose roof goes over into its sides, worked out from the number of the corner; with a model's pictures on it, or plain.
 *  `u_hidden`: this draw is of what something stands before, and how much of that is seen; 0: of what is in the open. */
export const BOX_VS = `${HEAD}${COACH}
uniform float u_hidden, u_lean; uniform int u_round;
out vec3 v_p, v_n; out float v_along, v_right, v_high, v_ahead; flat out vec2 v_size; flat out vec4 v_colour; flat out uint v_flags; flat out float v_share;
void main() {
  bool model = u_hidden == 0.0 && (a_flags & MODEL) > 0u; vec3 way = a_front.xyz - a_rear.xyz; float len = max(length(way), 0.01);
  vec3 u = way / len, r = normalize(vec3(u.y, -u.x, 0.0) + vec3(1e-6, 0.0, 0.0)), up = cross(r, u); float width = a_rear.w, height = a_front.w;
  float link = a_more.x, whole = len + (link > 0.0 ? link + 0.3 : 0.0), across = width / 2.0, bevel = min(0.17 * width, 0.3 * height);
  int tri = gl_VertexID / 3, k = gl_VertexID % 3, point, ring;
  if (tri < 4 * u_round) {
    int band = tri / (2 * u_round), q = tri % (2 * u_round), side = q / 2, n = (q & 1) == 1 ? (k == 0 ? 0 : k + 1) : k;
    point = (side + (n == 1 || n == 2 ? 1 : 0)) % u_round; ring = band * 2 + (n >= 2 ? 1 : 0);
  } else { point = k == 0 ? 0 : tri - 4 * u_round + k; ring = 4; }
  int each = u_round / 4, corner = point / each; bool front = corner < 2, cab = (a_flags & (front ? CAB_FRONT : CAB_REAR)) > 0u;
  float edge = (a_flags & DISC) > 0u ? across : min(cab ? 0.4 * width : 0.07 * width, min(across, whole / 2.0));
  float turn = (float(corner) + float(point % each) / float(each - 1)) * 1.5707963; vec2 o = vec2(cos(turn), sin(turn));
  bool roof = ring >= 3; float drawn = roof ? bevel : 0.0, rest = max(drawn - edge, 0.0), sx = corner == 0 || corner == 3 ? 1.0 : -1.0, sy = front ? 1.0 : -1.0;
  vec2 at = vec2(sx * (across - edge), front ? whole - edge : edge) + o * (edge - min(drawn, edge)) - vec2(sx, sy) * rest;
  float lean = model ? min(u_lean, 0.3 * len) : 0.14 * height;
  if (cab && ring > 0) at.y -= sy * lean * smoothstep(0.0, 1.0, abs(o.y));
  float high = ring == 0 ? 0.0 : roof ? height : height - bevel;
  v_p = a_rear.xyz + u * at.y + r * at.x + up * high * u_rise; v_n = roof ? up : r * o.x + u * o.y;
  v_along = at.y; v_right = at.x; v_high = high / height; v_ahead = roof ? 0.0 : o.y; v_size = vec2(len, width); v_colour = a_colour; v_flags = a_flags; v_share = a_more.y;
  gl_Position = clipOf(v_p); }`;
export const BOX_FS = `${HEAD}${DITHER}${PAINT}
uniform float u_hidden, u_fresh; uniform vec3 u_size; uniform float u_floor; uniform sampler2D u_page; uniform vec4 u_side, u_left, u_ahead, u_behind, u_roofs;
in vec3 v_p, v_n; in float v_along, v_right, v_high, v_ahead; flat in vec2 v_size; flat in vec4 v_colour; flat in uint v_flags; flat in float v_share; out vec4 fragColor;
const uint CAB_FRONT = 1u, CAB_REAR = 2u, DISC = 4u, ASIDE = 8u, TURNED = 32u, JOINT = 64u, MODEL = 256u;
vec3 rubber(vec3 n) { return (u_dark ? vec3(0.15, 0.155, 0.16) : vec3(0.30, 0.31, 0.32)) * (1.0 - u_sun.w * (0.5 - 0.5 * dot(n, u_sun.xyz))); }
vec3 pictured(vec3 n, vec3 plain, float dots) {
  if (v_along > v_size.x) return rubber(n);
  float turn = (v_flags & TURNED) > 0u ? -1.0 : 1.0, ahead = v_ahead * turn;
  vec3 at = vec3(turn * (v_along / v_size.x - 0.5) + 0.5, 0.5 - turn * v_right / v_size.y, (1.0 - v_high) * u_size.z / (u_size.z - u_floor)); vec2 q; vec4 r;
  if (n.z > 0.72) { r = u_roofs; q = vec2(at.x, 1.0 - at.y); }
  else if (abs(ahead) > 0.7 && (ahead > 0.0 ? u_ahead : u_behind).z > 0.0) { r = ahead > 0.0 ? u_ahead : u_behind; q = vec2(ahead > 0.0 ? at.y : 1.0 - at.y, at.z); }
  else { r = v_right * turn > 0.0 ? u_side : u_left; q = at.xz; }
  vec2 rim = min(vec2(1.0 / 1024.0), (r.zw - r.xy) / 2.0); float points = dots * (u_side.z - u_side.x) * float(textureSize(u_page, 0).x) / u_size.x;
  vec4 t = textureLod(u_page, clamp(mix(r.xy, r.zw, q), r.xy + rim, r.zw - rim), log2(max(points, 1e-3)));
  return mix(plain, painted(t.rgb, paneOf(t.a), n, v_p, 1.0), u_fresh);
}
void main() {
  if (u_hidden == 0.0 && gone(v_share)) discard;
  float dots = sqrt(length(dFdx(v_p)) * length(dFdy(v_p))), up = fwidth(v_high) + 1e-4, on = fwidth(v_along) + 1e-3;
  bool model = u_hidden == 0.0 && (v_flags & MODEL) > 0u; vec3 n = normalize(v_n), c = model ? unpainted() : v_colour.rgb;
  float roof = smoothstep(0.5, 0.9, n.z), light = 0.5 + 0.5 * dot(n, u_sun.xyz); c = mix(c, vec3(1.0), 0.12 * roof) * (1.0 - u_sun.w * (1.0 - light));
  // A band of windows all round, but not where two parts meet.
  float band = smoothstep(0.44 - up, 0.44 + up, v_high) * (1.0 - smoothstep(0.76 - up, 0.76 + up, v_high)) * (1.0 - roof);
  if ((v_flags & CAB_REAR) == 0u) band *= smoothstep(0.7 - on, 0.7 + on, v_along);
  if ((v_flags & CAB_FRONT) == 0u) band *= 1.0 - smoothstep(v_size.x - 0.7 - on, v_size.x - 0.7 + on, v_along);
  if ((v_flags & (DISC | JOINT)) > 0u) band = 0.0;
  c = mix(c, vec3(0.08), 0.5 * band);
  if ((v_flags & (CAB_FRONT | DISC)) == 0u) c *= mix(1.0, 0.55, smoothstep(v_size.x - on, v_size.x + on, v_along));
  if (u_hidden == 0.0 && (v_flags & JOINT) > 0u) c = rubber(n); else if (model) c = pictured(n, c, dots);
  if (u_hidden > 0.0) {
    // Much paler: near one of the map's greys, that of no roof and no street, with a fifth of the line's colour.
    float grey = mix(dot(c, vec3(0.3, 0.59, 0.11)), u_dark ? 0.54 : 0.55, 0.75), a = u_hidden * v_colour.a; c = mix(vec3(grey), c, 0.2);
    fragColor = vec4(c * a, a); return;
  }
  fragColor = vec4(c, 1.0); }`;

/** The soft shade a vehicle has under it: it is what makes it stand on the ground. */
export const SHADE_VS = `${HEAD}${COACH}
out vec2 v_along; flat out vec3 v_half; flat out float v_there;
void main() {
  vec3 way = a_front.xyz - a_rear.xyz; float len = max(length(way), 0.01), link = max(a_more.x, 0.0); vec3 u = way / len, l = normalize(vec3(-u.y, u.x, 0.0) + vec3(1e-6, 0.0, 0.0));
  vec2 s = vec2((gl_VertexID & 1) == 1 ? 1.0 : -1.0, (gl_VertexID & 2) == 2 ? 1.0 : -1.0), h = vec2((len + link) / 2.0, a_rear.w / 2.0);
  v_half = vec3(h, a_rear.w > 4.5 ? 1.0 : 0.0); v_along = s * (h + 0.7); v_there = (a_flags & (DISC | JOINT | HANGS)) > 0u ? 0.0 : a_colour.a;
  gl_Position = clipOf((a_rear.xyz + a_front.xyz) * 0.5 + u * (v_along.x + link / 2.0) + l * v_along.y + vec3(0.0, 0.0, 0.06)); }`;
export const SHADE_FS = `${HEAD}
in vec2 v_along; flat in vec3 v_half; flat in float v_there; out vec4 fragColor;
void main() {
  vec2 at = abs(v_along), h = v_half.xy; if (v_half.z > 0.0) h.y *= 1.0 - 0.85 * pow(clamp(at.x / h.x * 1.6 - 0.6, 0.0, 1.0), 2.0);
  fragColor = vec4(0.0, 0.0, 0.0, (1.0 - smoothstep(0.0, 0.95, length(max(at - h + 0.25, vec2(0.0))))) * (u_dark ? 0.5 : 0.3) * v_there); }`;

/** The most materials the landmarks may have. */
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
