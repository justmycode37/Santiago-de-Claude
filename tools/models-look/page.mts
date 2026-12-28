// Draws one formation or one landmark, lit as in the iPhone app (ModelShader.swift, LandmarkShader.swift), with the camera it is given. For looking at only: node tools/models-look/look.mts
import {
  LANDMARK_CORNER,
  VEHICLE_CORNER,
  type LandmarkFile,
  type LandmarkIndex,
  type Shape,
  type VehicleFile,
} from '../../apps/web/src/app/model-format.ts';

type Three = [number, number, number];
export interface Job {
  kind: 'vehicle' | 'landmark';
  id: string;
  eye: Three;
  at: Three;
  degrees: number;
  dark: boolean;
  level: number;
}
interface Made {
  head: VehicleFile & LandmarkFile;
  shapes: Shape[];
  pages: ImageBitmap[];
  ms: number;
}

const LIGHT = `
uniform vec4 sun; uniform bool dark; uniform vec3 eye;`;
const VEHICLE = [
  `${LIGHT}
uniform mat4 clip; uniform vec4 place; uniform float turn;
in vec3 at; in float material, open; in vec3 normal; in vec2 uv; in vec4 colour;
out vec3 p, n; out vec2 on; out float sky; flat out vec4 plain;
void main() {
  p = vec3(at.xy * turn, at.z) / 1000. + place.xyz; n = vec3(normal.xy * turn, normal.z); on = uv; sky = open;
  plain = material < .5 ? vec4(0, 0, 0, -1) : material < 1.5 ? vec4(colour.rgb, 0) : vec4(material < 2.5 == turn > 0. && place.w > 0. ? vec3(1, .98, .9) : vec3(.32, .33, .34), 1);
  gl_Position = clip * vec4(p, 1);
}`,
  `${LIGHT}
uniform sampler2D page; in vec3 p, n; in vec2 on; in float sky; flat in vec4 plain; out vec4 drawn;
void main() {
  vec4 t = texture(page, on); vec3 c = plain.w < 0. ? t.rgb : plain.rgb, m = normalize(n); float glass = plain.w < 0. ? clamp(2. - 2. * t.a, 0., 1.) : 0.;
  if (plain.w > .5) { drawn = vec4(c, 1); return; }
  c = mix(vec3(dot(c, vec3(.3, .59, .11))), c, .88); c = dark ? c * .86 + .02 : c * .96 + .03;
  float light = .5 + .5 * dot(m, sun.xyz), edge = 1. - clamp(dot(m, normalize(eye - p)), 0., 1.);
  vec3 lit = c * (1. - sun.w * (1. - light)) * (.45 + .55 * sky) + (dark ? .05 : .04) * clamp(m.z, 0., 1.);
  drawn = vec4(mix(lit, dark ? mix(c, vec3(.62, .53, .38), .42) : mix(c, vec3(.914, .937, .953), .1 + .5 * edge * edge * edge), glass), 1);
}`,
];
const LANDMARK = [
  `${LIGHT}
uniform mat4 clip; uniform vec4 middle; uniform vec4 tones[64]; uniform float foot;
in vec3 at; in float material, open; in vec3 normal; in float tone;
out vec3 p, n, colour; out float sky; flat out float plain;
void main() {
  p = middle.xyz + at * middle.w; n = normal; sky = open; vec4 m = tones[int(material)]; colour = m.rgb * (1. + (tone - 128.) / 250.); plain = m.a;
  gl_Position = clip * vec4(p, 1);
}`,
  `${LIGHT}
uniform float foot; in vec3 p, n, colour; in float sky; flat in float plain; out vec4 drawn;
void main() {
  vec3 m = normalize(n), wall = dark ? vec3(50, 52, 54) / 255. : vec3(229. / 255.), top = dark ? vec3(74, 76, 78) / 255. : vec3(1);
  float light = .5 + .5 * dot(m, sun.xyz), roof = smoothstep(.25, .4, m.z);
  vec3 c = mix(colour, colour * mix(wall, top, roof), plain);
  c = min(c * (1. - sun.w * (1. - light)), 1.) * (1. - (1. - sky) * mix(.5, .3, plain));
  drawn = vec4(c * (1. - plain * (dark ? .4 : .19) * (1. - roof) * exp(-max(0., p.z - foot) / 2.8)), 1);
}`,
];

const minus = (a: Three, b: Three): Three => [a[0] - b[0], a[1] - b[1], a[2] - b[2]];
const cross = (a: Three, b: Three): Three => [
  a[1] * b[2] - a[2] * b[1],
  a[2] * b[0] - a[0] * b[2],
  a[0] * b[1] - a[1] * b[0],
];
const dot = (a: Three, b: Three) => a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
const unit = (a: Three): Three => {
  const l = Math.hypot(...a);
  return [a[0] / l, a[1] / l, a[2] / l];
};

async function load(kind: Job['kind'], id: string, level: number): Promise<Made> {
  const worker = new Worker('worker.js', { type: 'module' });
  return new Promise((done, fail) => {
    worker.onmessage = (e) => {
      done(e.data as Made);
      worker.terminate();
    };
    worker.onerror = (e) => fail(new Error(e.message));
    worker.postMessage({ kind, id, level });
  });
}

async function draw(job: Job): Promise<number> {
  const canvas = document.querySelector('canvas')!,
    gl = canvas.getContext('webgl2', { antialias: true, preserveDrawingBuffer: true })!;
  const { width, height } = canvas,
    look = unit(minus(job.at, job.eye)),
    right = unit(cross(look, [0, 0, 1])),
    up = cross(right, look);
  const f = 1 / Math.tan((job.degrees * Math.PI) / 360),
    near = 1,
    far = 2000,
    z = (far + near) / (far - near),
    row = (v: Three, k: number) => [v[0] * k, v[1] * k, v[2] * k, -dot(v, job.eye) * k];
  const rows = [row(right, (f * height) / width), row(up, f), row(look, z), row(look, 1)];
  rows[2][3] -= (2 * far * near) / (far - near);
  // (the light from the left and behind the camera, as on a map that is turned to the north)
  const s = unit([-0.45, 0.54, 0.95]),
    side = unit([right[0], right[1], 0]),
    sun = unit([side[0] * s[0] + side[1] * 0.2, side[1] * s[0] - side[0] * 0.2, s[2]]);
  const program = gl.createProgram()!,
    texts = job.kind === 'vehicle' ? VEHICLE : LANDMARK;
  for (const [i, text] of texts.entries()) {
    const shader = gl.createShader(i ? gl.FRAGMENT_SHADER : gl.VERTEX_SHADER)!;
    gl.shaderSource(shader, `#version 300 es\nprecision highp float;${text}`);
    gl.compileShader(shader);
    gl.attachShader(program, shader);
    if (!gl.getShaderParameter(shader, gl.COMPILE_STATUS)) throw new Error(gl.getShaderInfoLog(shader)!);
  }
  gl.linkProgram(program);
  gl.useProgram(program);
  if (!gl.getProgramParameter(program, gl.LINK_STATUS)) throw new Error(gl.getProgramInfoLog(program)!);
  const at = (name: string) => gl.getUniformLocation(program, name);
  gl.uniformMatrix4fv(at('clip'), true, rows.flat());
  gl.uniform4f(at('sun'), ...sun, job.dark ? 0.44 : 0.29);
  gl.uniform1i(at('dark'), +job.dark);
  gl.uniform3f(at('eye'), ...job.eye);
  gl.viewport(0, 0, width, height);
  gl.clearColor(...((job.dark ? [0.145, 0.15, 0.155] : [0.925, 0.93, 0.935]) as Three), 1);
  gl.clear(gl.COLOR_BUFFER_BIT | gl.DEPTH_BUFFER_BIT);
  gl.enable(gl.DEPTH_TEST);
  gl.enable(gl.CULL_FACE);

  const show = (s: Shape, corner: typeof VEHICLE_CORNER) => {
    gl.bindBuffer(gl.ARRAY_BUFFER, gl.createBuffer());
    gl.bufferData(gl.ARRAY_BUFFER, s.corners, gl.STATIC_DRAW);
    gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, gl.createBuffer());
    gl.bufferData(gl.ELEMENT_ARRAY_BUFFER, s.numbers, gl.STATIC_DRAW);
    for (const a of corner.attributes) {
      const i = gl.getAttribLocation(program, a.name);
      if (i >= 0) {
        gl.enableVertexAttribArray(i);
        gl.vertexAttribPointer(i, a.size, gl[a.type], a.normalized, corner.stride, a.offset);
      }
    }
    gl.drawElements(gl.TRIANGLES, s.numbers.length, gl.UNSIGNED_SHORT, 0);
  };
  let ms = 0;
  if (job.kind === 'landmark') {
    const [index, m] = await Promise.all([
      fetch('/landmarks3d/index.json').then((r) => r.json() as Promise<LandmarkIndex>),
      load('landmark', job.id, job.level),
    ]);
    // Drawn, a landmark is built of what its neighbours are built of (LandmarkPart.swift).
    const grey = (tone: string) =>
      [0.3, 0.59, 0.11].reduce((sum, k, i) => sum + (k * parseInt(tone.slice(1 + 2 * i, 3 + 2 * i), 16)) / 255, 0);
    gl.uniform4fv(
      at('tones'),
      index.materials.flatMap((t) => {
        const g = grey(t.light),
          plain = g > 0.86,
          c = plain ? Math.min(1.03, 1 + (g - 0.935) * 0.6) : grey(job.dark ? t.dark : t.light);
        return [c, c, c, +plain];
      }),
    );
    gl.uniform4f(at('middle'), ...m.head.middle, m.head.step);
    gl.uniform1f(at('foot'), m.head.foot);
    show(m.shapes[0], LANDMARK_CORNER);
    ms = m.ms;
  } else {
    const [list, fleet] = await Promise.all(
      ['vehicles', 'fleet'].map((n) => fetch(`/vehicles3d/${n}.json`).then((r) => r.json())),
    );
    const formation = fleet.formations[job.id] as { cars: [number, number][]; gap: number },
      models = new Map<string, Promise<Made>>();
    let x = 0;
    for (const [i, [number, turned]] of formation.cars.entries()) {
      const [id, name] = (list.cars[number].id as string).split('/');
      if (!models.has(id))
        models.set(
          id,
          load('vehicle', id, job.level).then((m) => ({
            ...m,
            pages: m.pages.map((p) => {
              const t = gl.createTexture();
              gl.bindTexture(gl.TEXTURE_2D, t);
              gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, false);
              gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, gl.RGBA, gl.UNSIGNED_BYTE, p);
              gl.generateMipmap(gl.TEXTURE_2D);
              const fine = gl.getExtension('EXT_texture_filter_anisotropic');
              if (fine) gl.texParameteri(gl.TEXTURE_2D, fine.TEXTURE_MAX_ANISOTROPY_EXT, 4);
              return t as unknown as ImageBitmap;
            }),
          })),
        );
      const m = await models.get(id)!,
        n = m.head.cars.findIndex((c) => c.name === name),
        car = m.head.cars[n];
      ms = Math.max(ms, m.ms);
      gl.bindTexture(gl.TEXTURE_2D, m.pages[car.page] as unknown as WebGLTexture);
      gl.uniform4f(at('place'), x + car.length / 2, 0, 0, +(i === formation.cars.length - 1));
      gl.uniform1f(at('turn'), turned ? -1 : 1);
      show(m.shapes[n], VEHICLE_CORNER);
      x += car.length + formation.gap;
    }
  }
  if (gl.getError()) throw new Error('WebGL found something wrong');
  return ms;
}
Object.assign(window, { draw });
