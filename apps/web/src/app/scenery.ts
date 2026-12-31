// The houses and trees are the engine's (docs/map-engine.md, "What stands on the land"). It is told here what this page wants of them; and what MapLibre still
// draws in 3D learns which of its pixels lie behind a house, from the engine's picture of distances. That half goes with the last of those layers.
import type * as maplibregl from 'maplibre-gl';
import { CHECK_STYLES, map as engine } from './map.ts';
import { overlay as map } from './overlay.ts';
import { MODEL_LAYERS, overDraped } from './terrain.ts';
import { ensureLayer, program, type Program } from './gl-layer.ts';
import { followCamOn } from './follow-cam.ts';
import { tripHere } from './tracking.ts';
import { SETTINGS } from '../settings.ts';
import { onCut } from './levels/cut.ts';
import { HOUSES, is3dWanted, level, onLevel, when3dWanted } from './map13-pace.ts';
import type { LngLat } from '../geo.ts';

export const LAYER = 'buildings';

const gone = new Set<string>();
let open: LngLat[][] = [],
  isLean = false,
  said = '';
function tell() {
  const all = JSON.stringify({
    houses: SETTINGS.prefs().buildings3d && is3dWanted(),
    much: HOUSES[level()],
    lean: isLean,
    gone: [...gone],
    open,
  });
  if (said !== all) engine.update('scenery', (said = all));
}
/** The houses in whose place something else stands (the landmarks: src/app/model-layer.ts), from the next picture on. */
export function replaceHouses(ids: Iterable<string>, are: boolean) {
  for (const id of ids) are ? gone.add(id) : gone.delete(id);
  tell();
}
/** Whether data or the battery have to last: a slow or paid connection, or one looks at the map for a whole ride. */
function lean(): boolean {
  const c = (navigator as { connection?: { saveData?: boolean; effectiveType?: string } }).connection;
  return !!c?.saveData || /^(slow-2g|2g|3g)$/.test(c?.effectiveType ?? '') || (followCamOn() && !!tripHere()?.onRide);
}

const S = {
  gl: null as WebGL2RenderingContext | null,
  program: null as Program | null,
  picture: null as WebGLTexture | null,
  /** Something of the houses is in sight. */
  any: false,
  layers: 0,
  range: 1,
};
const VS = `#version 300 es
void main() { gl_Position = vec4(vec2(gl_VertexID & 1, gl_VertexID >> 1) * 4.0 - 1.0, 0.0, 1.0); }`;
/** MapLibre's depth of what is so far away: its matrix turns \`far\` into \`(u_depth.x * far + u_depth.y) / far\`, -1…1, and that lies in \`u_range\`. */
const FS = `#version 300 es
precision highp float; precision highp int; uniform highp sampler2D u_far; uniform vec2 u_depth, u_screen; uniform float u_near, u_range;
void main() { vec2 at = gl_FragCoord.xy / u_screen; ivec2 size = textureSize(u_far, 0);
  vec3 c = texelFetch(u_far, ivec2(vec2(at.x, 1.0 - at.y) * vec2(size)), 0).rgb * 255.0; float share = dot(c, vec3(65536.0, 256.0, 1.0)) / 16777215.0;
  if (share <= 0.0) discard;
  gl_FragDepth = clamp((u_depth.x + u_depth.y * share / u_near) * 0.5 + 0.5, 0.0, 1.0) * u_range; }`;
const layer: maplibregl.CustomLayerInterface = {
  id: LAYER,
  type: 'custom',
  renderingMode: '3d',
  onAdd(_map, g) {
    const gl = g as WebGL2RenderingContext;
    Object.assign(S, { gl, any: false, layers: 0, picture: gl.createTexture() });
    S.program = program(gl, VS, FS, ['u_far', 'u_depth', 'u_screen', 'u_near', 'u_range']);
    // (after a frame without it, it is all told anew)
    let isNew = true;
    engine.distances = () => {
      if (!isNew) return hides() ? take : undefined;
      isNew = false;
      engine.wake();
      return undefined;
    };
    engine.wake();
  },
  onRemove() {
    engine.distances = undefined;
    if (S.gl && !S.gl.isContextLost()) S.gl.deleteTexture(S.picture), S.gl.deleteProgram(S.program?.p ?? null);
    Object.assign(S, { gl: null, program: null, picture: null });
  },
  render(g, { nearZ: n, farZ: f }) {
    if (!S.program || !S.any || !(g instanceof WebGL2RenderingContext)) return;
    // (how much of the depth is that of things in 3D: it goes by the number of layers, and to ask WebGL takes a while)
    const layers = map.getLayersOrder().length;
    if (S.layers !== layers) [S.layers, S.range] = [layers, (g.getParameter(g.DEPTH_RANGE) as Float32Array)[1]];
    const { p, u } = S.program;
    g.useProgram(p);
    g.activeTexture(g.TEXTURE0);
    g.bindTexture(g.TEXTURE_2D, S.picture);
    g.uniform1i(u.u_far, 0);
    g.uniform2f(u.u_depth, (f + n) / (f - n), (-2 * f * n) / (f - n));
    g.uniform2f(u.u_screen, g.drawingBufferWidth, g.drawingBufferHeight);
    g.uniform1f(u.u_near, map.getCanvas().clientHeight / 50);
    g.uniform1f(u.u_range, S.range);
    g.enable(g.DEPTH_TEST);
    g.depthFunc(g.LEQUAL);
    g.depthMask(true);
    g.disable(g.STENCIL_TEST);
    g.colorMask(false, false, false, false);
    g.bindVertexArray(null);
    g.drawArrays(g.TRIANGLES, 0, 3);
    g.colorMask(true, true, true, true);
  },
};
/** Whether MapLibre draws anything now that a house could hide. */
const hides = () =>
  ['bridges', 'dug', ...MODEL_LAYERS].some((id) => map.getLayer(id)?.isHidden(map.getZoom()) === false);
/** While the engine's canvas shows how far away the houses are. */
function take(any: boolean) {
  S.any = any;
  const g = S.gl,
    from = engine.ground;
  if (g && any && from && !g.isContextLost()) {
    g.activeTexture(g.TEXTURE0);
    g.bindTexture(g.TEXTURE_2D, S.picture);
    g.pixelStorei(g.UNPACK_FLIP_Y_WEBGL, false);
    g.pixelStorei(g.UNPACK_PREMULTIPLY_ALPHA_WEBGL, false);
    g.pixelStorei(g.UNPACK_COLORSPACE_CONVERSION_WEBGL, g.NONE);
    g.texImage2D(g.TEXTURE_2D, 0, g.RGBA8, g.RGBA, g.UNSIGNED_BYTE, from);
    g.pixelStorei(g.UNPACK_COLORSPACE_CONVERSION_WEBGL, g.BROWSER_DEFAULT_WEBGL);
    for (const k of [g.TEXTURE_MIN_FILTER, g.TEXTURE_MAG_FILTER]) g.texParameteri(g.TEXTURE_2D, k, g.NEAREST);
    for (const k of [g.TEXTURE_WRAP_S, g.TEXTURE_WRAP_T]) g.texParameteri(g.TEXTURE_2D, k, g.CLAMP_TO_EDGE);
    (map as unknown as { painter: { context: { setDirty(): void } } }).painter.context.setDirty();
  }
  map.triggerRepaint();
}

export function start() {
  let hid = false;
  const add = () => {
    ensureLayer(LAYER, layer, overDraped(LAYER, 'bridges'));
    if (hid !== (hid = hides())) engine.wake();
  };
  map.on('styledata', add);
  map.on('move', () => isLean !== (isLean = lean()) && tell());
  SETTINGS.onChange((patch) => 'buildings3d' in patch && tell());
  onLevel(tell);
  onCut((rings) => ((open = rings), tell()));
  when3dWanted(tell);
  if (CHECK_STYLES)
    for (const [name, part] of Object.entries({ scenery: 'state', trees3d: 'trees' }))
      (window as unknown as Record<string, () => unknown>)[name] = () =>
        JSON.parse(engine.hit(`scenery.${part}`, 0, 0) ?? 'null') as unknown;
  isLean = lean();
  tell();
  add();
}
