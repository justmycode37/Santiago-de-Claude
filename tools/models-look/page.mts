// Draws one landmark, lit as in the iPhone app (LandmarkShader.swift), with the camera it is given. For looking at only: node tools/models-look/look.mts
import {
  LANDMARK_CORNER,
  type LandmarkFile,
  type LandmarkIndex,
  type Shape,
} from '../../apps/web/src/app/model-format.ts';

type Three = [number, number, number];
export interface Job {
  id: string;
  eye: Three;
  at: Three;
  degrees: number;
  dark: boolean;
  level: number;
}
interface Made {
  head: LandmarkFile;
  shape: Shape;
  ms: number;
}

const LIGHT = `
uniform vec4 sun; uniform bool dark; uniform vec3 eye;`;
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

async function load(id: string, level: number): Promise<Made> {
  const worker = new Worker('worker.js', { type: 'module' });
  return new Promise((done, fail) => {
    worker.onmessage = (e) => {
      done(e.data as Made);
      worker.terminate();
    };
    worker.onerror = (e) => fail(new Error(e.message));
    worker.postMessage({ id, level });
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
  const program = gl.createProgram()!;
  for (const [i, text] of LANDMARK.entries()) {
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

  const show = (s: Shape) => {
    gl.bindBuffer(gl.ARRAY_BUFFER, gl.createBuffer());
    gl.bufferData(gl.ARRAY_BUFFER, s.corners, gl.STATIC_DRAW);
    gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, gl.createBuffer());
    gl.bufferData(gl.ELEMENT_ARRAY_BUFFER, s.numbers, gl.STATIC_DRAW);
    for (const a of LANDMARK_CORNER.attributes) {
      const i = gl.getAttribLocation(program, a.name);
      if (i >= 0) {
        gl.enableVertexAttribArray(i);
        gl.vertexAttribPointer(i, a.size, gl[a.type], a.normalized, LANDMARK_CORNER.stride, a.offset);
      }
    }
    gl.drawElements(gl.TRIANGLES, s.numbers.length, gl.UNSIGNED_SHORT, 0);
  };
  const [index, m] = await Promise.all([
    fetch('/landmarks3d/index.json').then((r) => r.json() as Promise<LandmarkIndex>),
    load(job.id, job.level),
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
  show(m.shape);
  if (gl.getError()) throw new Error('WebGL found something wrong');
  return m.ms;
}
Object.assign(window, { draw });
